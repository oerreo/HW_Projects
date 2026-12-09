// chan_emu_core: IP5 PL channel emulator, stream core (L2), docs/spec/ip5_arch.md; numeric.md 2, 3.2;
// channel.md 7 (xoshiro128** + discrete inverse CDF). Golden: g_frame (gd_frame), cell part chan_sample.
// No CSR / AXI: the FER loop top (N4-13) connects the configuration, the table write port and the state channel.
//
// Function, per codeword (frame) of N = NB * Z cells, cell i = codeword bit c_i (numeric.md 3.2):
//   r1 = next(); u = next();  s = state_of[c_i][ob ? r1 >> (32 - ob) : 0];  q_i = #{ j < npt : u >= T[s][j] }
// with one xoshiro128** stream per frame whose state at the first cell is given on the state channel (the C frame
// g_frame: rng_seed(seed, stream), ceil(K / 32) message words, then the cells; the caller supplies the state after the
// message words). Words are consumed strictly in the C order: cell i uses words 2 i and 2 i + 1 of the frame stream.
//
// Streams (valid/ready):
//   st   st_i[128] = {s[3], s[2], s[1], s[0]} (rng_t.s) of the next frame. One per frame; taken whenever the one-entry
//        state buffer is empty (st_ready_o = buffer empty, registered).
//   in   codeword beats as ldpc_enc_core emits them: NOB = ceil(N / 64) beats per codeword, cell i = bit i % 64 of
//        beat i / 64; bits beyond N in the last beat are ignored. No framing signal: the core counts NOB beats.
//   out  grid region beats in llr_gen format 2 (ip2_arch.md 2): NQB = ceil(N / 10) beats per codeword, cell i =
//        out_data_o[6 (i % 10) +: 6] of beat i / 10; [63:60] = 0 and the cells beyond N of the last beat are 0.
//        out_last_o marks the last beat of a codeword. A codeword starts on a new beat.
//
// Structure (ip5_arch.md 3.5):
//   bit buffer  bb_q (64 + G - 1 bits) holds nb_q valid bits of the current frame. A group of G cells is issued from
//               its low bits (the last group of a frame has gv = N - G (NGR - 1) cells); a beat is inserted at bit
//               nb_a (the count after this cycle's group) when nb_a < G, and the first beat of the next frame only
//               when nb_a = 0 (the buffer never holds two frames).
//   issue       a group is issued when the buffer has its cells, the frame's state is in the buffer (first group)
//               and the output FIFO has room for every beat already on its way (credit, below). Issue = one advance of
//               xo_gen (NW = 2 G words; the first group of a frame loads the state). G cells per cycle.
//   lanes       G ce_lane (state select + 6-step search over its own copy of the table). Lane l gets the bit of cell
//               l of the group, r1 = word 2 l, u = word 2 l + 1, XL = xo_gen LATENCY cycles after the issue.
//   pack        R = 10 / G groups per output beat; a beat is pushed into the output FIFO (sync_fifo, OFD entries) with
//               the R-th group or the last group of the frame. Lanes beyond gv and slots after the last group are 0.
//   credit      the pipeline (issue -> FIFO push, PL = XL + LL cycles) does not stall. A group that will push a beat
//               is issued only when FIFO level + beats in flight + 1 <= OFD, so the FIFO cannot overflow. Full rate
//               needs OFD >= PL + 2 for R = 1 (ip5_arch.md 4).
// Cycles per codeword with the input, the state and the output always ready: NGR = ceil(N / G) (m128 G 10: 922).
// Table and configuration (cfg_*, tw_*): change only while idle_o = 1 (no frame in progress, no group in flight).
// Reset: control (counters, valid bits, FIFO pointers). Bit buffer, state buffer, pipeline data are datapath.
// Simulation-only checks (tag first): CE_X X on a valid / ready / write enable after reset; CE_CFG cfg_* changed
// while not idle; CE_TWBUSY table write while not idle; CE_OVF FIFO push while full (credit error).
module chan_emu_core
  import ldpc_code_pkg::*;
#(
  parameter int G   = 10,                                   // cells (lanes) per cycle: 1, 2, 5 or 10
  parameter int WPS = ((2 * G) % 4 == 0) ? 4 : (((2 * G) % 5 == 0) ? 5 : 2 * G),   // xo_gen steps per stage
  parameter int OFD = 16                                    // output FIFO entries (>= 2)
) (
  input  logic         clk,
  input  logic         rst_n,
  // configuration (static while not idle)
  input  logic [5:0]   cfg_npt_i,      // grid points npt 0 .. 63
  input  logic [1:0]   cfg_ob_i,       // other-page bits 0 .. 2
  input  logic [23:0]  cfg_sof_i,      // state_of[b][i] = [3 (4 b + i) +: 3]
  // table write T[s][j] (while idle)
  input  logic         tw_en_i,
  input  logic [2:0]   tw_s_i,
  input  logic [5:0]   tw_j_i,
  input  logic [31:0]  tw_d_i,
  // frame state
  input  logic         st_valid_i,
  output logic         st_ready_o,
  input  logic [127:0] st_i,
  // codeword beats
  input  logic         in_valid_i,
  output logic         in_ready_o,
  input  logic [63:0]  in_data_i,
  // grid region beats
  output logic         out_valid_o,
  input  logic         out_ready_i,
  output logic [63:0]  out_data_o,
  output logic         out_last_o,
  output logic         idle_o
);
  localparam int NW  = 2 * G;
  localparam int NOB = (N + 63) / 64;                 // input beats per codeword
  localparam int LVB = N - 64 * (NOB - 1);            // valid bits of the last input beat
  localparam int NGR = (N + G - 1) / G;               // groups per codeword
  localparam int R   = (G >= 1 && G <= 10) ? 10 / G : 1;   // groups per output beat
  localparam int NQB = (N + 9) / 10;                  // output beats per codeword
  localparam int XL  = NW / ((WPS >= 1) ? WPS : 1) + 1;    // xo_gen LATENCY
  localparam int LL  = 7;                             // ce_lane LATENCY
  localparam int PL  = XL + LL;                       // issue -> lane output (FIFO push)
  localparam int BW  = 64 + G - 1;                    // bit buffer
  localparam int NBW = $clog2(BW + 1);
  localparam int RMW = $clog2(N + 1);
  localparam int OBW = (NOB > 1) ? $clog2(NOB) : 1;
  localparam int PCW = (R > 1) ? $clog2(R) : 1;
  localparam int LW  = $clog2(OFD + 1);
  localparam int CYC_PER_CW = NGR;

  if (G != 1 && G != 2 && G != 5 && G != 10) $error("chan_emu_core: G=%0d must be 1, 2, 5 or 10", G);
  if (OFD < 2) $error("chan_emu_core: OFD=%0d must be >= 2", OFD);
  if (N < 1) $error("chan_emu_core: N=%0d must be >= 1", N);

  // ---------------- control state ----------------
  logic [BW-1:0]  bb_q;
  logic [NBW-1:0] nb_q, nb_a;
  logic [OBW-1:0] ibc_q;
  logic [RMW-1:0] rem_q;
  logic [PCW-1:0] ipc_q, opc_q;
  logic [LW-1:0]  ifl_q, f_level;
  logic           nst_v_q;
  logic [127:0]   nst_q;
  logic           first, have, push_i, cred, iss, in_hs, st_hs, f_push, f_in_ready;
  logic [NBW-1:0] gv;
  logic [6:0]     vb;

  assign first  = rem_q == RMW'(N);
  assign gv     = (rem_q < RMW'(G)) ? NBW'(rem_q) : NBW'(G);
  assign have   = nb_q != '0 && (nb_q >= NBW'(G) || RMW'(nb_q) == rem_q);
  assign push_i = (int'(ipc_q) == R - 1) || rem_q <= RMW'(G);
  assign cred   = int'(f_level) + int'(ifl_q) + int'(push_i) <= OFD;
  assign iss    = have && (!first || nst_v_q) && cred;
  assign nb_a   = nb_q - (iss ? gv : '0);

  assign in_ready_o = nb_a < NBW'(G) && (ibc_q != '0 || nb_a == '0);
  assign in_hs      = in_valid_i && in_ready_o;
  assign vb         = (int'(ibc_q) == NOB - 1) ? 7'(LVB) : 7'd64;
  assign st_ready_o = !nst_v_q;
  assign st_hs      = st_valid_i && st_ready_o;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      nb_q    <= '0;
      ibc_q   <= '0;
      rem_q   <= RMW'(N);
      ipc_q   <= '0;
      nst_v_q <= 1'b0;
      ifl_q   <= '0;
    end else begin
      nb_q <= nb_a + (in_hs ? NBW'(vb) : '0);
      if (in_hs) ibc_q <= (int'(ibc_q) == NOB - 1) ? '0 : ibc_q + 1'b1;
      if (iss) begin
        rem_q <= (rem_q <= RMW'(G)) ? RMW'(N) : rem_q - RMW'(G);
        ipc_q <= push_i ? '0 : ipc_q + 1'b1;
      end
      if (st_hs) nst_v_q <= 1'b1;
      else if (iss && first) nst_v_q <= 1'b0;
      ifl_q <= ifl_q + LW'(iss && push_i) - LW'(f_push);
    end

  // bit buffer: drop the issued group, keep nb_a bits, insert the beat at nb_a
  always_ff @(posedge clk)
    if (iss || in_hs) begin
      logic [BW-1:0] sh;
      sh = iss ? (bb_q >> G) : bb_q;
      if (in_hs) bb_q <= (sh & ((BW'(1) << nb_a) - BW'(1))) | (BW'(in_data_i) << nb_a);
      else       bb_q <= sh;
    end
  always_ff @(posedge clk)
    if (st_hs) nst_q <= st_i;

  // ---------------- generator ----------------
  logic             wv;
  logic [NW*32-1:0] w;
  xo_gen #(.NW(NW), .WPS(WPS)) u_xo (
    .clk, .rst_n, .ld_i (iss && first), .ld_st_i (nst_q), .adv_i (iss), .wv_o (wv), .w_o (w));

  // ---------------- group sideband pipeline (issue -> lane output) ----------------
  // stage k (k = 0 .. PL) = the group issued k cycles ago: {bits, lane mask, push, last}; stage 0 is combinational
  localparam int DW = 2 * G + 2;
  logic [PL:1]   dv_q;
  logic [DW-1:0] dd [PL + 1];
  logic [G-1:0]  msk0;
  always_comb
    for (int l = 0; l < G; l++) msk0[l] = NBW'(l) < gv;
  assign dd[0] = {rem_q <= RMW'(G), push_i, msk0, bb_q[G-1:0]};
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) dv_q <= '0;
    else        dv_q <= {dv_q[PL-1:1], iss};
  for (genvar k = 1; k <= PL; k++) begin : g_dl
    always_ff @(posedge clk)
      if ((k == 1) ? iss : dv_q[(k > 1) ? k - 1 : 1]) dd[k] <= dd[k - 1];
  end
  logic [G-1:0] dbit_x, dmsk_p;
  logic         dpush_p, dlast_p;
  assign dbit_x = dd[XL][G-1:0];
  assign {dlast_p, dpush_p, dmsk_p} = dd[PL][DW-1:G];

  // ---------------- lanes ----------------
  logic [G-1:0]   qv;
  logic [G*6-1:0] qg;
  for (genvar l = 0; l < G; l++) begin : g_lane
    logic [5:0] q;
    ce_lane u_ln (
      .clk, .rst_n, .cfg_npt_i, .cfg_ob_i, .cfg_sof_i,
      .tw_en_i, .tw_s_i, .tw_j_i, .tw_d_i,
      .in_v_i (wv), .bit_i (dbit_x[l]), .r1_i (w[64 * l +: 32]), .u_i (w[64 * l + 32 +: 32]),
      .q_v_o (qv[l]), .q_o (q));
    assign qg[6 * l +: 6] = dmsk_p[l] ? q : 6'd0;
  end

  // ---------------- pack and output FIFO ----------------
  logic [59:0] beat;
  logic        pv;
  assign pv     = dv_q[PL];
  assign f_push = pv && dpush_p;
  if (R > 1) begin : g_pack
    logic [G*6-1:0] pk_q [R - 1];
    always_comb
      for (int r = 0; r < R; r++)
        beat[G * 6 * r +: G * 6] = (r < int'(opc_q)) ? pk_q[(r < R - 1) ? r : 0] :
                                   (r == int'(opc_q)) ? qg : '0;
    always_ff @(posedge clk or negedge rst_n)
      if (!rst_n) opc_q <= '0;
      else if (pv) opc_q <= dpush_p ? '0 : opc_q + 1'b1;
    always_ff @(posedge clk)
      if (pv && !dpush_p) pk_q[int'(opc_q)] <= qg;
  end else begin : g_nopack
    assign beat  = qg;
    assign opc_q = '0;
  end

  logic [60:0] f_out;
  sync_fifo #(.W(61), .DEPTH(OFD)) u_of (
    .clk, .rst_n,
    .in_valid_i (f_push), .in_ready_o (f_in_ready), .in_data_i ({dlast_p, beat}),
    .out_valid_o (out_valid_o), .out_ready_i (out_ready_i), .out_data_o (f_out), .level_o (f_level));
  assign out_data_o = {4'b0000, f_out[59:0]};
  assign out_last_o = f_out[60];

  assign idle_o = first && nb_q == '0 && ibc_q == '0 && dv_q == '0;

`ifndef SYNTHESIS
  logic [31:0] cfg_prev;
  bit          cfg_seen = 1'b0;
  always @(posedge clk) begin
    if (rst_n === 1'b1) begin
      if ($isunknown({st_valid_i, in_valid_i, out_ready_i, tw_en_i}))
        $error("CE_X chan_emu_core %m: st_valid_i=%b in_valid_i=%b out_ready_i=%b tw_en_i=%b", st_valid_i, in_valid_i,
               out_ready_i, tw_en_i);
      if (cfg_seen && {cfg_npt_i, cfg_ob_i, cfg_sof_i} !== cfg_prev && !idle_o)
        $error("CE_CFG chan_emu_core %m: configuration changed while not idle");
      if (tw_en_i === 1'b1 && !idle_o) $error("CE_TWBUSY chan_emu_core %m: table write while not idle");
      if (f_push && !f_in_ready) $error("CE_OVF chan_emu_core %m: output FIFO push while full");
      if (pv !== qv[0]) $error("CE_ALIGN chan_emu_core %m: group sideband and lane output not aligned");
    end
    cfg_prev <= {cfg_npt_i, cfg_ob_i, cfg_sof_i};
    cfg_seen <= rst_n === 1'b1;
  end
`endif

endmodule
