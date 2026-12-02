// dec_ctrl: schedule controller of the IP1 decoder core (docs/spec/hierarchy.md 3.3, ip1_arch.md 6).
// Drives every stage of the core at fixed offsets from a read or a write; no datapath inside. Rule-based
// (decision O12), the same rules R1..R6 as the schedule reference model model/tools/ldsched.py (Sim), and
// cycle-identical to its event lists (model/build/rom/ev_*.txt) when nothing stalls (N4-4 TB).
//
// Units and order. A unit is (layer r, check set g), g = 0 .. D-1, D = Z / P (P = Z: one unit per layer).
// Program order: codeword, iteration 1.., layer 0..MB-1, g, and inside a unit the ROM order: reads in the
// read ROM order (split, ip1_arch.md 6.1), writes in the write ROM order. ROM entry = LAYER_BASE[r] + slot
// (dec_rom inside). Storage: P = Z relative shift (APP column kept in the lane order of its last writer,
// read shift RD_SHR, iteration-1 first read from the LLR buffer with RD_SHF); P < Z natural order in D
// strided words, word b = (g + S) mod D, read rotate / write inverse rotate ((g + S) div D) mod P.
//
// Pipeline (A = SH_PIPE + 2, B = 2, L = A + 1 + B; ip1_arch.md 6.2). Read at cycle t:
//   t        llr_re_o or app_re_o (+ raddr), r_re_o (+ raddr)          RAM address
//   t+1      src_o (1 = LLR buffer), sh_o                               shifter input (source select)
//   t+A-1    cnu_valid_o, cnu_first_o, cnu_last_o, mask_o (it 1: R_old = 0), slot_o   lane / CNU input
//   t+A      q_we_o, q_waddr_o                                          Q ring write {ha, d}
//   t+A+1    et_unit_it_o, et_par_first_o of the unit whose last read was at t (with its CNU res_valid)
// Write at cycle w (the APP, R and hard RAM write of one block word):
//   w-B      q_re_o, q_raddr_o (Q slot of the edge); vnu_load_o on the first write of a unit (P2 <- F)
//   w-1      vnu_valid_o, rpos_o
//   w        app_we_o, r_we_o, hd_we_o (+ waddr), wsh_o (P < Z inverse rotation), ET outputs (et_set_o,
//            et_w_it_o, ...)
// A write is planned A cycles before its Q ring read (plan cycle y = w - (L - 1)); the plan is what lets
// the Q ring rule R3 see a slot as free A cycles before its phase-2 read, as the reference model does.
//
// Rules (what the logic below implements):
//   R1 scoreboard: a 2-bit count per APP word (NB x D), +1 when a unit reads the word (it will write it),
//      -1 when it writes it. An APP read waits while the count is not 0 (the read sees the write of the
//      previous cycle: read-first RAM). Reads from the LLR buffer do not wait. Abort clears all counts.
//   R2 one read per cycle, one write per cycle; a unit's writes are consecutive and units write in order.
//   R3 Q ring of QD slots, filled in read order (qptr, also by speculative reads). A read waits while its
//      slot is live; a slot is freed when the write that consumes it is planned (A cycles before the Q
//      ring read, so the new Q write never precedes the old read). Plans made while the write gate of the
//      unit is still predicted (below) free their slots only when the decision has arrived.
//   R4 one CNU result register F and one P2 register: the last read of a unit waits until the previous
//      unit's result has been moved F -> P2 (vnu_load_o of the previous unit, in an earlier cycle).
//   R5 write gate: the first write of iteration i+1 (ET on) and the first write of a new codeword (any ET
//      mode, ET_LAT > 0) wait for the ET decision of the previous iteration, which et_unit gives ET_LAT
//      cycles after that iteration's last write. The controller plans such a unit predictively so that
//      its first write lands right after the expected decision; if the decision has not arrived when the
//      first write is due, the unit's writes are cancelled (nothing written, the Q slots stay live, P2
//      keeps the unit) and planned again after the decision. Reads of iteration i+1 start speculatively.
//      On a 'stop' decision (ET on, iteration < limit) the speculative reads are dropped: the read pointer
//      goes to the next codeword, scoreboard / Q ring / F state are cleared, planned writes cancelled.
//      The reads already issued finish their phase-1 pipeline (CNU, Q write); their results are not used.
//   R6 at the iteration limit there is no speculation: the next codeword is read right after the last read.
// External credits (no AXI here): llr_rdy_i pulse = one LLR buffer half loaded (halves used alternately,
// codeword k reads half k mod 2); a codeword starts only with run_i = 1 and a loaded half, llr_rel_o
// pulses the cycle after its last iteration-1 read (half released). Hard RAM halves: codeword k writes
// half k mod 2; its first write waits for a free half (hd_free_i pulse = a half released by the output),
// cw_done_o (cycle after the final decision) hands the half (cw_half_o) to the output.
// ET interface: et_iter_end_o with the last write of every iteration; et_unit answers one et_dec_i pulse
// per iteration end, in order, with et_stop_i (used only in ET modes 1, 2). The final decision of a
// codeword is the one of its last iteration (limit) or the first 'stop' (ET on). Iteration tag (et_unit
// contract 1, N4-6): one global bit that toggles whenever the read pointer moves to a new iteration (next
// iteration, next codeword at the limit, next codeword after a 'stop'); it goes with the unit to its CNU
// result (et_unit_it_o, et_par_first_o = layer 0 and check set 0) and to its writes (et_w_it_o). et_mode_o is
// the ET mode of the codeword whose decision is the oldest pending one (et_unit mode_i: stop_o refers to the
// codeword being decided even when the next codeword has another mode); cw_iters_o (with cw_done_o) is the
// iteration of the final decision.
// Configuration iter_max_i (1..63, 0 is taken as 1) and et_mode_i (0 none, 1 ET-A, 2 ET-B) are sampled at
// each codeword's first read.
// Reset: rst_n clears every FSM, counter, credit, scoreboard and valid bit; the field registers of the
// pipelines and of the unit records are datapath (loaded with their valid, not reset).
module dec_ctrl
  import ldpc_code_pkg::*;
#(
  parameter  int P       = ldpc_code_pkg::Z,   // lanes (divides Z, power of two)
  parameter  int QD      = ldpc_pkg::QD,       // Q ring depth (>= DC_MAX, any value)
  parameter  int SH_PIPE = ldpc_pkg::SH_PIPE,  // read shifter registers 1..2
  parameter  int ET_LAT  = ldpc_pkg::ET_LAT,   // last write of an iteration -> ET decision, 1..14
  parameter  int ITER_W  = ldpc_pkg::ITER_W,
  parameter  int IDX_W   = ldpc_pkg::IDX_W,
  localparam int D       = (P > 0 && Z % P == 0) ? Z / P : 1,
  localparam int PW      = (P > 1) ? $clog2(P) : 1,
  localparam int CW      = (NB > 1) ? $clog2(NB) : 1,
  localparam int LW      = (MB > 1) ? $clog2(MB) : 1,
  localparam int NOW     = $clog2(OTH + 1),
  localparam int EW      = (E > 1) ? $clog2(E) : 1,
  localparam int LLR_AW  = $clog2(2 * NB * D),
  localparam int APP_AW  = (NB * D > 1) ? $clog2(NB * D) : 1,
  localparam int R_AW    = (E * D > 1) ? $clog2(E * D) : 1,
  localparam int QAW     = (QD > 1) ? $clog2(QD) : 1,
  localparam int LD_O    = (D > 1) ? $clog2(D) : 1
) (
  input  logic                  clk,
  input  logic                  rst_n,
  // configuration (sampled at each codeword's first read)
  input  logic                  run_i,
  input  logic [ITER_W-1:0]     iter_max_i,
  input  logic [1:0]            et_mode_i,
  // LLR buffer credit
  input  logic                  llr_rdy_i,      // pulse: next half loaded
  output logic                  llr_rel_o,      // pulse: half of the codeword read in iteration 1 released
  // hard RAM credit
  input  logic                  hd_free_i,      // pulse: output released a half
  // read stage, cycle t
  output logic                  llr_re_o,
  output logic [LLR_AW-1:0]     llr_raddr_o,
  output logic                  app_re_o,
  output logic [APP_AW-1:0]     app_raddr_o,
  output logic                  r_re_o,
  output logic [R_AW-1:0]       r_raddr_o,
  // t+1
  output logic                  src_o,          // 1: LLR buffer
  output logic [PW-1:0]         sh_o,
  // t+A-1
  output logic                  cnu_valid_o,
  output logic                  cnu_first_o,
  output logic                  cnu_last_o,
  output logic                  mask_o,
  output logic [IDX_W-1:0]      slot_o,
  // t+A
  output logic                  q_we_o,
  output logic [QAW-1:0]        q_waddr_o,
  // write w-B
  output logic                  q_re_o,
  output logic [QAW-1:0]        q_raddr_o,
  output logic                  vnu_load_o,
  // w-1
  output logic                  vnu_valid_o,
  output logic [IDX_W-1:0]      rpos_o,
  // w
  output logic                  app_we_o,
  output logic [APP_AW-1:0]     app_waddr_o,
  output logic                  r_we_o,
  output logic [R_AW-1:0]       r_waddr_o,
  output logic                  hd_we_o,
  output logic [LLR_AW-1:0]     hd_waddr_o,
  output logic [PW-1:0]         wsh_o,          // P < Z: inverse rotation of the written word (0 if P = Z)
  // ET unit (aligned with the write w)
  output logic                  et_w_valid_o,
  output logic [LW-1:0]         et_layer_o,
  output logic                  et_first_o,     // iteration 1 and first layer of the column: insert new hard
  output logic [NOW-1:0]        et_noth_o,
  output logic [OTH*LW-1:0]     et_ol_o,
  output logic [OTH*LZ-1:0]     et_osh_o,
  output logic                  et_iter_end_o,  // last write of an iteration
  output logic                  et_cw_clr_o,    // first write of a codeword (S <- 0 before this update)
  output logic [LD_O-1:0]       et_set_o,       // check set g of the write (0 if P = Z)
  output logic                  et_w_it_o,      // iteration tag of the write (ET-B bank)
  output logic                  et_unit_it_o,   // iteration tag of the unit whose CNU result enters F (t+A+1)
  output logic                  et_par_first_o, // that unit is the first unit (layer 0, set 0) of its iteration
  output logic [1:0]            et_mode_o,      // ET mode of the codeword of the oldest pending decision
  input  logic                  et_dec_i,       // ET decision (one per et_iter_end_o, in order)
  input  logic                  et_stop_i,
  // unload shift (dec_rom pass-through for out_pack, LATENCY 1)
  input  logic [CW-1:0]         un_a_i,
  output logic [LZ-1:0]         un_sh_o,
  // status
  output logic                  cw_start_o,     // first read of a codeword (cycle t)
  output logic                  cw_done_o,      // cycle after the final decision of a codeword
  output logic                  cw_half_o,      // half (codeword parity) of the codeword done
  output logic [ITER_W-1:0]     cw_iters_o,     // iterations used by the codeword done (with cw_done_o)
  output logic                  busy_o,         // a codeword started and not done
  output logic                  in_wait_o,      // a codeword could start but no LLR half is loaded
  output logic                  hd_wait_o       // a codeword's first write waits for a free hard half
);
  localparam int A       = SH_PIPE + 2;
  localparam int B       = 2;
  localparam int L       = A + 1 + B;
  localparam int KW      = A + B;          // plan -> write stage index
  localparam int LD      = (D > 1) ? $clog2(D) : 1;
  localparam int GW      = 5;              // ET gate counter (ET_LAT + 1 <= 15)

  function automatic int min_dc();
    int m = LAYER_DC[0];
    for (int r = 1; r < MB; r++) if (LAYER_DC[r] < m) m = LAYER_DC[r];
    return m;
  endfunction

  // ---- elaboration checks
  if (P < 1 || (P & (P - 1)) != 0 || P > Z || Z % P != 0)
    $error("dec_ctrl: P=%0d must be a power of two dividing Z=%0d", P, Z);
  if (QD < DC_MAX || QD < 2) $error("dec_ctrl: QD=%0d must be >= DC_MAX=%0d and >= 2", QD, DC_MAX);
  if (SH_PIPE < 1 || SH_PIPE > 2) $error("dec_ctrl: SH_PIPE=%0d must be 1..2", SH_PIPE);
  if (ET_LAT < 1 || ET_LAT > 14) $error("dec_ctrl: ET_LAT=%0d must be 1..14", ET_LAT);
  if (IDX_W < 1 || (1 << IDX_W) < DC_MAX)
    $error("dec_ctrl: IDX_W=%0d must hold a read slot 0..DC_MAX-1 (DC_MAX=%0d)", IDX_W, DC_MAX);
  if (ITER_W < 1 || ITER_W > 8) $error("dec_ctrl: ITER_W=%0d must be 1..8", ITER_W);
  if (MB * D < 3) $error("dec_ctrl: MB x D = %0d units per iteration must be >= 3", MB * D);
  if (min_dc() < B + 1) $error("dec_ctrl: every layer needs at least %0d block columns", B + 1);

  // ---- code tables (package constants; small LUT ROMs where indexed by a register)
  function automatic logic [EW-1:0] base_of(input logic [LW-1:0] r);
    return EW'(LAYER_BASE[r]);
  endfunction
  function automatic logic [IDX_W-1:0] dcm1_of(input logic [LW-1:0] r);
    return IDX_W'(LAYER_DC[r] - 1);
  endfunction
  function automatic logic first_of(input logic [CW-1:0] c, input logic [LW-1:0] r);
    return 32'(FIRST_L[c]) == 32'(r);
  endfunction
  localparam logic [LW-1:0] R_LAST = LW'(MB - 1);
  localparam logic [LD-1:0] G_LAST = LD'(D - 1);

  // word and rotation of block column c of layer r in check set g (P < Z), from s = S[r][c]
  function automatic logic [LD-1:0] word_of(input logic [LZ-1:0] s, input logic [LD-1:0] g);
    logic [LZ:0] v;
    v = (LZ + 1)'(s) + (LZ + 1)'(g);
    return (D > 1) ? LD'(v) : '0;
  endfunction
  function automatic logic [PW-1:0] rot_of(input logic [LZ-1:0] s, input logic [LD-1:0] g);
    logic [LZ:0] v;
    v = (LZ + 1)'(s) + (LZ + 1)'(g);
    return PW'(v >> ((D > 1) ? LD : 0));
  endfunction

  // ================================================================================================
  // ROM
  // ================================================================================================
  logic [EW-1:0]       rd_a, wr_a;
  logic [CW-1:0]       rom_rcol, rom_wcol;
  logic [LZ-1:0]       rom_shf, rom_shr;
  logic                rom_fst;
  logic [IDX_W-1:0]    rom_rpos;
  logic [NOW-1:0]      rom_noth;
  logic [OTH*LW-1:0]   rom_ol;
  logic [OTH*LZ-1:0]   rom_osh;
  dec_rom #(.IDX_W(IDX_W)) u_rom (
    .clk      (clk),
    .rd_a_i   (rd_a),     .rd_col_o (rom_rcol), .rd_shf_o (rom_shf), .rd_shr_o (rom_shr), .rd_fst_o (rom_fst),
    .wr_a_i   (wr_a),     .wr_col_o (rom_wcol), .wr_rpos_o (rom_rpos), .wr_noth_o (rom_noth),
    .wr_ol_o  (rom_ol),   .wr_osh_o (rom_osh),
    .un_a_i   (un_a_i),   .un_sh_o  (un_sh_o)
  );

  // ================================================================================================
  // shared state declarations
  // ================================================================================================
  logic                 abort;                    // 'stop' decision this cycle (effective next cycle)
  logic                 dec_pop, dec_last, dec_et, dec_cw;
  logic [1:0]           dec_cnt_q;                // planned iteration ends without a decision yet
  logic [1:0]           sb_q [NB*D];              // R1 scoreboard
  logic [QD-1:0]        qlive_q, qdef_q;          // R3 live slots, deferred frees
  logic                 fbusy_q;                  // R4: F holds a result not yet moved to P2
  // unit record handed from the read side to the plan side (F)
  typedef struct packed {
    logic              cw;        // codeword parity (LLR / hard half)
    logic [ITER_W-1:0] it;
    logic [LW-1:0]     r;
    logic [LD-1:0]     g;
    logic [QAW-1:0]    qbase;     // Q slot of read slot 0
    logic              et;        // ET mode on for the codeword
    logic [1:0]        mode;      // ET mode of the codeword (et_unit mode_i at its decisions)
    logic              itmax;     // it is the codeword's last allowed iteration
    logic              tag;       // iteration tag (toggles with every iteration the reads start)
  } unit_t;
  logic                 f_valid_q;
  unit_t                f_q;

  // plan -> write
  logic                 plan;                     // an op is planned this cycle
  logic                 plan_free_v;              // ... and frees its slot now (not deferred)
  logic [QAW-1:0]       plan_slot;
  logic                 cancel;                   // gated first write without a decision: cancel
  logic                 release_def;              // the awaited decision arrived: deferred frees now

  // ================================================================================================
  // READ SIDE
  // ================================================================================================
  logic                 rd_new_q;                 // pointer at the first read of a new codeword
  logic                 rd_cw_q;
  logic [ITER_W-1:0]    rd_it_q, rd_itmax_q;
  logic                 rd_et_q;
  logic [1:0]           rd_mode_q;
  logic                 rd_tag_q;                 // tag of the iteration at the read pointer
  logic [LW-1:0]        rd_r_q;
  logic [LD-1:0]        rd_g_q;
  logic [IDX_W-1:0]     rd_j_q;
  logic [EW-1:0]        rd_e_q;
  logic [QAW-1:0]       qptr_q, qbase_q;
  logic [1:0]           llr_av_q;

  logic                 src_llr, last_slot, unit_end, it_end, rd_go;
  logic                 ok_new, ok_sb, ok_q, ok_f;
  logic [LD-1:0]        rd_word;
  logic [PW-1:0]        rd_sh;
  logic [APP_AW-1:0]    rd_ai;
  logic [ITER_W-1:0]    itmax_now;
  logic                 et_now;
  logic [1:0]           mode_now;

  assign src_llr   = (rd_it_q == ITER_W'(1)) && rom_fst;
  assign rd_word   = word_of(rom_shf, rd_g_q);
  assign rd_sh     = (D > 1) ? rot_of(rom_shf, rd_g_q) : PW'(src_llr ? rom_shf : rom_shr);
  assign rd_ai     = APP_AW'(32'(rom_rcol) * D + 32'(rd_word));
  assign last_slot = (rd_j_q == dcm1_of(rd_r_q));
  assign unit_end  = last_slot && (rd_g_q == G_LAST);
  assign it_end    = unit_end && (rd_r_q == R_LAST);
  // configuration of the codeword being read (latched at its first read)
  assign itmax_now = rd_new_q ? ((iter_max_i == '0) ? ITER_W'(1) : iter_max_i) : rd_itmax_q;
  assign et_now    = rd_new_q ? (et_mode_i != 2'd0) : rd_et_q;
  assign mode_now  = rd_new_q ? et_mode_i : rd_mode_q;

  assign ok_new = !rd_new_q || (run_i && llr_av_q != 2'd0);
  assign ok_sb  = src_llr || (sb_q[rd_ai] == 2'd0);
  assign ok_q   = !qlive_q[qptr_q] || (plan_free_v && plan_slot == qptr_q);
  assign ok_f   = !last_slot || !fbusy_q;
  assign rd_go  = ok_new && ok_sb && ok_q && ok_f;

  // next read pointer
  logic                 nx_new, nx_cw;
  logic [ITER_W-1:0]    nx_it;
  logic [LW-1:0]        nx_r;
  logic [LD-1:0]        nx_g;
  logic [IDX_W-1:0]     nx_j;
  logic [EW-1:0]        nx_e;
  always_comb begin
    nx_new = rd_new_q;
    nx_cw  = rd_cw_q;
    nx_it  = rd_it_q;
    nx_r   = rd_r_q;
    nx_g   = rd_g_q;
    nx_j   = rd_j_q;
    nx_e   = rd_e_q;
    if (rd_go) begin
      nx_new = 1'b0;
      if (!last_slot) begin
        nx_j = rd_j_q + 1'b1;
        nx_e = rd_e_q + 1'b1;
      end else begin
        nx_j = '0;
        if (rd_g_q != G_LAST) begin
          nx_g = rd_g_q + 1'b1;
          nx_e = base_of(rd_r_q);
        end else begin
          nx_g = '0;
          if (rd_r_q != R_LAST) begin
            nx_r = rd_r_q + 1'b1;
            nx_e = base_of(rd_r_q + 1'b1);
          end else begin
            nx_r = '0;
            nx_e = '0;
            if (rd_it_q < itmax_now) begin
              nx_it = rd_it_q + 1'b1;                // next iteration (speculative while ET waits)
            end else begin
              nx_it  = ITER_W'(1);                   // R6: limit, next codeword right away
              nx_new = 1'b1;
              nx_cw  = ~rd_cw_q;
            end
          end
        end
      end
    end
    if (abort) begin                                 // drop the speculative iteration
      nx_new = 1'b1;
      nx_cw  = ~rd_cw_q;
      nx_it  = ITER_W'(1);
      nx_r   = '0;
      nx_g   = '0;
      nx_j   = '0;
      nx_e   = '0;
    end
  end
  assign rd_a = nx_e;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rd_new_q   <= 1'b1;
      rd_cw_q    <= 1'b0;
      rd_it_q    <= ITER_W'(1);
      rd_r_q     <= '0;
      rd_g_q     <= '0;
      rd_j_q     <= '0;
      rd_e_q     <= '0;
      rd_itmax_q <= ITER_W'(1);
      rd_et_q    <= 1'b0;
      rd_mode_q  <= 2'd0;
      rd_tag_q   <= 1'b0;
      qptr_q     <= '0;
      qbase_q    <= '0;
    end else begin
      rd_new_q <= nx_new;
      rd_cw_q  <= nx_cw;
      rd_it_q  <= nx_it;
      rd_r_q   <= nx_r;
      rd_g_q   <= nx_g;
      rd_j_q   <= nx_j;
      rd_e_q   <= nx_e;
      // the tag changes whenever the pointer moves to a new iteration (next iteration, next codeword at the
      // limit, or next codeword after a 'stop'), so two iterations in flight never share it (et_unit rule 1)
      if (abort || (rd_go && it_end)) rd_tag_q <= ~rd_tag_q;
      if (rd_go) begin
        qptr_q     <= (32'(qptr_q) == QD - 1) ? '0 : qptr_q + 1'b1;
        rd_itmax_q <= itmax_now;
        rd_et_q    <= et_now;
        rd_mode_q  <= mode_now;
        if (rd_j_q == '0) qbase_q <= qptr_q;
      end
    end

  // LLR credit: +1 per loaded half, -1 when a codeword starts
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) llr_av_q <= 2'd0;
    else        llr_av_q <= llr_av_q + (llr_rdy_i ? 2'd1 : 2'd0) - ((rd_go && rd_new_q) ? 2'd1 : 2'd0);

  // read stage outputs (cycle t)
  assign llr_re_o    = rd_go && src_llr;
  assign app_re_o    = rd_go && !src_llr;
  assign llr_raddr_o = LLR_AW'((rd_cw_q ? NB * D : 0) + 32'(rom_rcol) * D + 32'(rd_word));
  assign app_raddr_o = rd_ai;
  assign r_re_o      = rd_go;
  assign r_raddr_o   = R_AW'(32'(rd_e_q) * D + 32'(rd_g_q));
  assign cw_start_o  = rd_go && rd_new_q;
  assign in_wait_o   = rd_new_q && run_i && (llr_av_q == 2'd0);

  // read pipeline (stage k = cycle t + k), k = 1 .. A
  logic              rp_v    [1:A];
  logic              rp_src  [1:A];
  logic [PW-1:0]     rp_sh   [1:A];
  logic              rp_first[1:A];
  logic              rp_last [1:A];
  logic              rp_mask [1:A];
  logic [IDX_W-1:0]  rp_slot [1:A];
  logic [QAW-1:0]    rp_q    [1:A];
  logic              rp_tag  [1:A];
  logic              rp_uf   [1:A];
  logic              rp_rel1;                     // llr_rel_o register
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      for (int k = 1; k <= A; k++) rp_v[k] <= 1'b0;
      rp_rel1 <= 1'b0;
    end else begin
      rp_v[1] <= rd_go;
      for (int k = 2; k <= A; k++) rp_v[k] <= rp_v[k-1];
      rp_rel1 <= rd_go && it_end && (rd_it_q == ITER_W'(1));
    end
  always_ff @(posedge clk) begin
    if (rd_go) begin
      rp_src[1]   <= src_llr;
      rp_sh[1]    <= rd_sh;
      rp_first[1] <= (rd_j_q == '0);
      rp_last[1]  <= last_slot;
      rp_mask[1]  <= (rd_it_q == ITER_W'(1));
      rp_slot[1]  <= rd_j_q;
      rp_q[1]     <= qptr_q;
      rp_tag[1]   <= rd_tag_q;
      rp_uf[1]    <= (rd_r_q == '0) && (rd_g_q == '0);
    end
    for (int k = 2; k <= A; k++)
      if (rp_v[k-1]) begin
        rp_src[k]   <= rp_src[k-1];
        rp_sh[k]    <= rp_sh[k-1];
        rp_first[k] <= rp_first[k-1];
        rp_last[k]  <= rp_last[k-1];
        rp_mask[k]  <= rp_mask[k-1];
        rp_slot[k]  <= rp_slot[k-1];
        rp_q[k]     <= rp_q[k-1];
        rp_tag[k]   <= rp_tag[k-1];
        rp_uf[k]    <= rp_uf[k-1];
      end
  end
  assign llr_rel_o   = rp_rel1;
  assign src_o       = rp_src[1];
  assign sh_o        = rp_sh[1];
  assign cnu_valid_o = rp_v[A-1];
  assign cnu_first_o = rp_first[A-1];
  assign cnu_last_o  = rp_last[A-1];
  assign mask_o      = rp_mask[A-1];
  assign slot_o      = rp_slot[A-1];
  assign q_we_o      = rp_v[A];
  assign q_waddr_o   = rp_q[A];

  // tag and 'first unit of the iteration' of the unit whose CNU result enters F (t + A + 1 after its last
  // read, aligned with the CNU res_valid of that unit; held until the next unit's)
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      et_unit_it_o   <= 1'b0;
      et_par_first_o <= 1'b0;
    end else if (rp_v[A] && rp_last[A]) begin
      et_unit_it_o   <= rp_tag[A];
      et_par_first_o <= rp_uf[A];
    end

  // F record (R4): set by the last read of a unit, taken by the plan side
  logic plan_start;                                // the plan side takes the F unit this cycle
  logic p2_load;                                   // vnu_load_o this cycle
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      fbusy_q   <= 1'b0;
      f_valid_q <= 1'b0;
    end else if (abort) begin
      fbusy_q   <= 1'b0;
      f_valid_q <= 1'b0;
    end else begin
      if (rd_go && last_slot)  fbusy_q <= 1'b1;
      else if (p2_load)        fbusy_q <= 1'b0;
      if (rd_go && last_slot)  f_valid_q <= 1'b1;
      else if (plan_start)     f_valid_q <= 1'b0;
    end
  always_ff @(posedge clk)
    if (rd_go && last_slot) begin
      f_q.cw    <= rd_cw_q;
      f_q.it    <= rd_it_q;
      f_q.r     <= rd_r_q;
      f_q.g     <= rd_g_q;
      f_q.qbase <= (rd_j_q == '0) ? qptr_q : qbase_q;
      f_q.et    <= et_now;
      f_q.mode  <= mode_now;
      f_q.tag   <= rd_tag_q;
      f_q.itmax <= (rd_it_q >= itmax_now);
    end

  // ================================================================================================
  // PLAN / WRITE SIDE
  // ================================================================================================
  logic                 p_act_q, p_wait_q, p_skip_q, p_gfirst_q;
  unit_t                p_q;
  logic [IDX_W-1:0]     p_i_q;
  logic [EW-1:0]        p_e_q;
  logic                 gate_pend_q, late_q, any_prev_q;
  logic [GW-1:0]        gcnt_q;
  logic [1:0]           hd_av_q;

  logic                 dec_ok;                    // every planned iteration end has its decision
  logic                 f_unit0, f_gated, f_hdneed, gate_ok, hd_ok;
  logic                 replan, plan_op0, op_last, op_itlast, gated_now;
  logic [IDX_W-1:0]     op_i;
  unit_t                op_u;
  logic                 op_skip, op_gfirst;

  assign dec_ok   = (dec_cnt_q == 2'd0);
  assign f_unit0  = (f_q.r == '0) && (f_q.g == '0);
  assign f_gated  = f_unit0 && ((f_q.et && f_q.it != ITER_W'(1)) || (f_q.it == ITER_W'(1) && any_prev_q));
  assign f_hdneed = f_unit0 && (f_q.it == ITER_W'(1));
  assign gate_ok  = !f_gated || dec_ok || ((32'(gcnt_q) >= ET_LAT + 1) && !late_q);
  assign hd_ok    = !f_hdneed || (hd_av_q != 2'd0);
  assign plan_start = !abort && !cancel && !p_act_q && !p_wait_q && !gate_pend_q && f_valid_q && gate_ok && hd_ok;
  assign replan     = !abort && !cancel && p_wait_q && dec_ok;
  assign hd_wait_o  = !p_act_q && !p_wait_q && !gate_pend_q && f_valid_q && gate_ok && !hd_ok;

  // the op planned this cycle
  assign plan_op0  = plan_start || replan;
  assign plan      = plan_op0 || (p_act_q && !abort && !cancel);
  assign op_u      = plan_start ? f_q : p_q;
  assign op_i      = plan_op0 ? '0 : p_i_q;
  assign op_skip   = replan ? 1'b1 : (plan_start ? 1'b0 : p_skip_q);
  assign op_gfirst = plan_start ? f_gated : (replan ? 1'b1 : p_gfirst_q);
  assign op_last   = (op_i == dcm1_of(op_u.r));
  assign op_itlast = op_last && (op_u.r == R_LAST) && (op_u.g == G_LAST);
  // frees of this plan wait for the decision while the gate is only predicted
  assign gated_now = plan_start ? (f_gated && !dec_ok) : gate_pend_q;
  // (qbase + rpos) mod QD; rpos < DC_MAX <= QD, so one conditional subtraction
  logic [QAW:0] slot_sum;
  assign slot_sum    = (QAW + 1)'(op_u.qbase) + (QAW + 1)'(rom_rpos);
  assign plan_slot   = QAW'((32'(slot_sum) >= QD) ? 32'(slot_sum) - QD : 32'(slot_sum));
  assign plan_free_v = plan && !(gated_now && !replan && !release_def);

  // write ROM address: entry of the op planned next cycle
  always_comb begin
    if (plan && !op_last)            wr_a = base_of(op_u.r) + EW'(op_i) + 1'b1;
    else if (p_wait_q || cancel)     wr_a = base_of(p_q.r);
    else if (f_valid_q && !plan_start) wr_a = base_of(f_q.r);
    else                             wr_a = base_of(rd_r_q);
  end

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      p_act_q     <= 1'b0;
      p_wait_q    <= 1'b0;
      p_i_q       <= '0;
      gate_pend_q <= 1'b0;
      late_q      <= 1'b0;
      any_prev_q  <= 1'b0;
      gcnt_q      <= '0;
    end else begin
      if (gcnt_q != '1) gcnt_q <= gcnt_q + 1'b1;
      if (abort) begin
        p_act_q     <= 1'b0;
        p_wait_q    <= 1'b0;
        p_i_q       <= '0;
        gate_pend_q <= 1'b0;
        late_q      <= 1'b0;
      end else if (cancel) begin                     // late decision: plan the unit again afterwards
        p_act_q     <= 1'b0;
        p_wait_q    <= 1'b1;
        p_i_q       <= '0;
        late_q      <= 1'b1;
      end else begin
        if (plan) begin
          p_act_q <= !op_last;
          p_i_q   <= op_i + 1'b1;
          if (replan) begin
            p_wait_q    <= 1'b0;
            gate_pend_q <= 1'b0;
            late_q      <= 1'b0;
          end
          if (plan_start) gate_pend_q <= f_gated && !dec_ok;
          if (op_itlast) begin
            gcnt_q     <= GW'(1);
            any_prev_q <= 1'b1;
          end
        end
        if (release_def) begin                       // the awaited decision arrived
          gate_pend_q <= 1'b0;
          late_q      <= 1'b0;
        end
      end
    end
  always_ff @(posedge clk)
    if (plan_start) begin
      p_q        <= f_q;
      p_skip_q   <= 1'b0;
      p_gfirst_q <= f_gated;
    end else if (cancel) begin
      p_skip_q   <= 1'b1;
    end

  // ---- write pipeline: stage k = plan cycle + k; Q ring read at A, VNU at A+1, write at A+2 = KW
  typedef struct packed {
    logic              cw;
    logic [ITER_W-1:0] it;
    logic              tag;
    logic [LW-1:0]     r;
    logic [LD-1:0]     g;
    logic [CW-1:0]     col;
    logic [LD-1:0]     word;
    logic [PW-1:0]     wsh;
    logic [IDX_W-1:0]  rpos;
    logic [QAW-1:0]    qslot;
    logic [NOW-1:0]    noth;
    logic [OTH*LW-1:0] ol;
    logic [OTH*LZ-1:0] osh;
    logic              first;     // first write of the unit (P2 load)
    logic              skip;      // P2 already holds the unit (re-planned after a cancel)
    logic              gfirst;    // gated first write: needs the decision at the write
    logic              itlast;    // last write of the iteration
    logic              cwfirst;   // first write of the codeword
    logic              etfirst;   // iteration 1, first layer of the column
  } wop_t;
  logic  wv_q [1:KW];
  wop_t  wo_q [1:KW];
  wop_t  op_new;
  logic [LZ-1:0] op_s;
  assign op_s = (D > 1) ? LZ'(SHIFT[op_u.r][rom_wcol]) : '0;
  always_comb begin
    op_new.cw      = op_u.cw;
    op_new.it      = op_u.it;
    op_new.tag     = op_u.tag;
    op_new.r       = op_u.r;
    op_new.g       = op_u.g;
    op_new.col     = rom_wcol;
    op_new.word    = word_of(op_s, op_u.g);
    op_new.wsh     = (D > 1) ? rot_of(op_s, op_u.g) : '0;
    op_new.rpos    = rom_rpos;
    op_new.qslot   = plan_slot;
    op_new.noth    = rom_noth;
    op_new.ol      = rom_ol;
    op_new.osh     = rom_osh;
    op_new.first   = (op_i == '0);
    op_new.skip    = op_skip;
    op_new.gfirst  = (op_i == '0) && op_gfirst;
    op_new.itlast  = op_itlast;
    op_new.cwfirst = (op_i == '0) && (op_u.it == ITER_W'(1)) && (op_u.r == '0) && (op_u.g == '0);
    op_new.etfirst = (op_u.it == ITER_W'(1)) && first_of(rom_wcol, op_u.r);
  end
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      for (int k = 1; k <= KW; k++) wv_q[k] <= 1'b0;
    end else if (abort || cancel) begin
      for (int k = 1; k <= KW; k++) wv_q[k] <= 1'b0;
    end else begin
      wv_q[1] <= plan;
      for (int k = 2; k <= KW; k++) wv_q[k] <= wv_q[k-1];
    end
  always_ff @(posedge clk) begin
    if (plan) wo_q[1] <= op_new;
    for (int k = 2; k <= KW; k++) if (wv_q[k-1]) wo_q[k] <= wo_q[k-1];
  end

  // Q ring read stage
  assign p2_load    = wv_q[A] && wo_q[A].first && !wo_q[A].skip;
  assign q_re_o     = wv_q[A];
  assign q_raddr_o  = wo_q[A].qslot;
  assign vnu_load_o = p2_load;
  // VNU stage
  assign vnu_valid_o = wv_q[A+1];
  assign rpos_o      = wo_q[A+1].rpos;
  // write stage
  logic wr;
  wop_t w;
  assign w      = wo_q[KW];
  assign cancel = wv_q[KW] && w.gfirst && !dec_ok;
  assign wr     = wv_q[KW] && !cancel;
  assign app_we_o    = wr;
  assign r_we_o      = wr;
  assign hd_we_o     = wr;
  assign app_waddr_o = APP_AW'(32'(w.col) * D + 32'(w.word));
  assign r_waddr_o   = R_AW'((32'(base_of(w.r)) + 32'(w.rpos)) * D + 32'(w.g));
  assign hd_waddr_o  = LLR_AW'((w.cw ? NB * D : 0) + 32'(w.col) * D + 32'(w.word));
  assign wsh_o       = w.wsh;
  assign et_w_valid_o  = wr;
  assign et_layer_o    = w.r;
  assign et_first_o    = w.etfirst;
  assign et_noth_o     = w.noth;
  assign et_ol_o       = w.ol;
  assign et_osh_o      = w.osh;
  assign et_iter_end_o = wr && w.itlast;
  assign et_cw_clr_o   = wr && w.cwfirst;
  assign et_set_o      = LD_O'(w.g);
  assign et_w_it_o     = w.tag;

  // hard RAM credit: claimed by a codeword's first write, returned by hd_free_i
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) hd_av_q <= 2'd2;
    else        hd_av_q <= hd_av_q + (hd_free_i ? 2'd1 : 2'd0) - ((wr && w.cwfirst) ? 2'd1 : 2'd0);

  // ================================================================================================
  // ET decisions: one entry per planned iteration end {iteration, mode, last allowed iteration, ET on, codeword}
  // ================================================================================================
  localparam int DQW = ITER_W + 5;
  logic [DQW-1:0] dq_q [2], dq_new;
  logic           dpush;
  assign dpush    = plan && op_itlast;
  assign dq_new   = {op_u.it, op_u.mode, op_u.itmax, op_u.et, op_u.cw};
  assign dec_pop  = et_dec_i;
  assign dec_last = dq_q[0][2];
  assign dec_et   = dq_q[0][1];
  assign dec_cw   = dq_q[0][0];
  assign abort    = dec_pop && !dec_last && dec_et && et_stop_i;
  assign et_mode_o = dq_q[0][4:3];
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      dec_cnt_q <= 2'd0;
      dq_q[0]   <= '0;
      dq_q[1]   <= '0;
    end else begin
      dec_cnt_q <= dec_cnt_q + (dpush ? 2'd1 : 2'd0) - (dec_pop ? 2'd1 : 2'd0);
      case ({dpush, dec_pop})
        2'b10: dq_q[dec_cnt_q[0]] <= dq_new;
        2'b01: dq_q[0] <= dq_q[1];
        2'b11: if (dec_cnt_q == 2'd1) dq_q[0] <= dq_new;
               else begin dq_q[0] <= dq_q[1]; dq_q[1] <= dq_new; end
        default: ;
      endcase
    end

  // codeword done (registered), in-flight count
  logic [1:0] ncw_q;
  logic       done_q, half_q;
  logic [ITER_W-1:0] iters_q;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      done_q  <= 1'b0;
      half_q  <= 1'b0;
      iters_q <= '0;
      ncw_q   <= 2'd0;
    end else begin
      done_q <= dec_pop && (dec_last || (dec_et && et_stop_i));
      if (dec_pop) begin
        half_q  <= dec_cw;
        iters_q <= dq_q[0][DQW-1 -: ITER_W];
      end
      ncw_q  <= ncw_q + (cw_start_o ? 2'd1 : 2'd0) - (done_q ? 2'd1 : 2'd0);
    end
  assign cw_done_o  = done_q;
  assign cw_half_o  = half_q;
  assign cw_iters_o = iters_q;
  assign busy_o    = (ncw_q != 2'd0);

  // ================================================================================================
  // scoreboard (R1) and Q ring (R3)
  // ================================================================================================
  logic [APP_AW-1:0] w_ai;
  assign w_ai = app_waddr_o;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      for (int i = 0; i < NB * D; i++) sb_q[i] <= 2'd0;
    end else if (abort) begin
      for (int i = 0; i < NB * D; i++) sb_q[i] <= 2'd0;
    end else begin
      for (int i = 0; i < NB * D; i++)
        sb_q[i] <= sb_q[i] + ((rd_go && rd_ai == APP_AW'(i)) ? 2'd1 : 2'd0)
                           - ((wr && w_ai == APP_AW'(i)) ? 2'd1 : 2'd0);
    end

  assign release_def = dec_pop && (dec_cnt_q == 2'd1) && !(plan && op_itlast);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      qlive_q <= '0;
      qdef_q  <= '0;
    end else if (abort) begin
      qlive_q <= '0;
      qdef_q  <= '0;
    end else begin
      logic [QD-1:0] lv, df;
      lv = qlive_q;
      df = qdef_q;
      if (cancel) df = '0;                           // cancelled plans: slots stay live
      if (release_def && !cancel) begin
        lv = lv & ~df;
        df = '0;
      end
      if (plan_free_v)            lv[plan_slot] = 1'b0;
      else if (plan && !cancel)   df[plan_slot] = 1'b1;
      if (rd_go)                  lv[qptr_q] = 1'b1;
      qlive_q <= lv;
      qdef_q  <= df;
    end

endmodule
