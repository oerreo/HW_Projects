// et_unit: early termination unit of the layered decoder (docs/spec/hierarchy.md 3.3, ip1_arch.md 6.4).
// Incremental syndrome S (ET-A), ET-B flags, hard change count hchg, unsatisfied check count nunsat.
// Golden: g_syndrome_vec (S = H * hard at the end of every iteration), g_tr_etb (etb_sat, etb_chg, cumulative
// hard changes), g_tr_par (par of every check).
//
// S register: MB x Z bits, check (r, i) of layer r. With P lanes (P divides Z, D = Z / P) the check set g
// (g = 0 .. D-1) of a layer is {i : i mod D = g}, lane u <-> check g + D*u (ip1_arch.md 5.3), and S is stored
// as MB*D words of P bits: bit u of word (r*D + g) = S(r, g + D*u) (s_q[(r*D + g)*P + u]); row r is the
// contiguous Z bits s_q[r*Z +: Z]. P = Z: D = 1, word r = row r, bit i = check i.
//
// Write port (one column write of phase 2, from the VNU outputs, lane order of the written layer):
//   w_valid_i, w_layer_i = r, w_set_i = g (ignored for D = 1), h_i[P] new hard, ha_i[P] previous hard (a < 0),
//   w_first_i: first write of the column in the codeword (iteration 1, layer FIRST_L[c]): S takes h instead of
//              the change (S starts at 0 with cw_clr_i, ip1_arch.md 6.4)
//   noth_i, ol_i[k], osh_i[k] (k < noth_i): the other layers r2 of the column and the ROM relative shift
//              osh = (S[r2][c] - S[r][c]) mod Z (WR_NOTH, WR_OL, WR_OSH of the write ROM entry)
//   iter_end_i: this write is the last write of an iteration; w_it_i its iteration tag (ET-B bank)
// Per write: ds = w_first ? h : h ^ ha, dc = h ^ ha.
//   own row:  S word (r, g) ^= ds
//   layer r2: lane u of (r, g) is variable v = (g + D*u + S[r][c]) mod Z; check i' = (v - S[r2][c]) mod Z
//             = x + D*u (mod Z) with x = (g - osh) mod Z, so the target is word (r2, x mod D) rotated by
//             k = x div D lanes: target lane u' = source lane (u' - k) mod P, i.e. cyc_shift with sh = (-k) mod P
//             (P = Z: target row r2 rotated by sh = osh, ip1_arch.md 6.4).
//   hchg += popcount(dc) (saturating), chg |= (dc != 0) (hard change in the iteration, ET-B)
// ET-B par flags: two banks indexed by the iteration tag. A unit result (par_valid_i, the CNU res_valid of a
// unit) sets bank unit_it_i |= par_bad_i (par_any of the unit); par_first_i (first unit of an iteration)
// loads the bank instead (bank = par_bad_i), so a bank needs no clear. Contract: two iterations whose units
// or writes are in flight at the same time have different tags (for example a tag that toggles with every
// iteration started, across codewords, including speculative iterations that are discarded).
//
// Pipeline (t = cycle of the iter_end_i write):
//   t     rotation (3 x cyc_shift N = P, W = 1, PIPE 1) and popcount of dc (popcnt N = P, PIPE 1)
//   t+1   S, hchg, chg update (registered at the end of t+1)
//   t+2   S final for the iteration: per-row OR, S snapshot, hchg snapshot, chg and par bank captured
//   t+3   decision (internal latency 3), outputs delayed by ET_LAT - 3 registers: dec_valid_o at t + ET_LAT
//   t+3 .. t+3+MB-1   snapshot rows into popcnt (N = Z, PIPE 1); nunsat_valid_o at t + NUNSAT_LAT
// Decision outputs (valid with dec_valid_o, held until the next decision while mode_i is unchanged):
//   synd_zero_o = (S == 0), etb_ok_o = (par bank of w_it == 0) & no hard change in the iteration,
//   stop_o = ET_A: synd_zero, ET_B: etb_ok, ET_NONE: 0; hchg_o = hard changes of the codeword up to and
//   including the iter_end write. nunsat_o = popcount(S snapshot), held until the next nunsat_valid_o.
// Writes of the next iteration may follow the iter_end write in the next cycle: the decision, snapshot and
// hchg_o refer exactly to the writes up to the iter_end write.
// cw_clr_i: S = 0, hchg = 0, chg = 0 (start of a codeword). Allowed from the cycle of the previous codeword's
// dec_valid_o (no write in flight); a write in the same cycle as cw_clr_i belongs to the new codeword. A write
// in the cycle before cw_clr_i is dropped (contract violation). Decisions must be at least MB + 2 cycles apart
// (a new decision restarts the nunsat count).
// No backpressure. Reset: S, statistics, flags, banks and the valid pipeline; snapshots and the pipeline data
// registers load with their enable (meaningful only with their valid).
module et_unit
#(
  parameter int Z      = 128,
  parameter int MB     = 8,
  parameter int P      = Z,
  parameter int OTH    = 3,                      // other layers per column (DV_MAX - 1)
  parameter int ET_LAT = ldpc_pkg::ET_LAT,
  parameter int NUNSAT_W = ldpc_pkg::NUNSAT_W,
  parameter int HCHG_W   = ldpc_pkg::HCHG_W
) (
  input  logic                              clk,
  input  logic                              rst_n,
  input  logic                              cw_clr_i,
  input  logic [1:0]                        mode_i,     // ldpc_pkg::ET_NONE / ET_A / ET_B
  // column write (phase 2)
  input  logic                              w_valid_i,
  input  logic [((MB > 1) ? $clog2(MB) : 1)-1:0]   w_layer_i,
  input  logic [((Z / P > 1) ? $clog2(Z / P) : 1)-1:0] w_set_i,
  input  logic                              w_first_i,
  input  logic [P-1:0]                      h_i,
  input  logic [P-1:0]                      ha_i,
  input  logic [$clog2(OTH+1)-1:0]          noth_i,
  input  logic [OTH*((MB > 1) ? $clog2(MB) : 1)-1:0] ol_i,     // layer of other k: [k*LW +: LW]
  input  logic [OTH*$clog2(Z)-1:0]          osh_i,      // relative shift of other k: [k*LZ +: LZ]
  input  logic                              iter_end_i,
  input  logic                              w_it_i,
  // CNU unit results (ET-B)
  input  logic                              par_valid_i,
  input  logic                              par_bad_i,
  input  logic                              par_first_i,
  input  logic                              unit_it_i,
  // decision
  output logic                              dec_valid_o,
  output logic                              stop_o,
  output logic                              synd_zero_o,
  output logic                              etb_ok_o,
  output logic [HCHG_W-1:0]                 hchg_o,
  output logic                              nunsat_valid_o,
  output logic [NUNSAT_W-1:0]               nunsat_o
);
  localparam int D      = Z / P;
  localparam int LZ     = $clog2(Z);
  localparam int LD     = (D > 1) ? $clog2(D) : 0;
  localparam int LP     = LZ - LD;                       // log2 P
  localparam int LW     = (MB > 1) ? $clog2(MB) : 1;
  localparam int DW     = (D > 1) ? LD : 1;
  localparam int NW     = MB * D;                         // S words
  localparam int NS     = MB * Z;                         // S bits
  localparam int INT_LAT = 3;
  localparam int LATENCY = ET_LAT;                        // iter_end write -> dec_valid_o
  localparam int NUNSAT_LAT = INT_LAT + MB + 1;           // iter_end write -> nunsat_valid_o
  localparam int PCW    = $clog2(P + 1);
  localparam int ZCW    = $clog2(Z + 1);
  localparam logic [HCHG_W-1:0] HCHG_MAX = '1;

  if (Z < 2 || (1 << LZ) != Z) $error("et_unit: Z=%0d must be a power of two >= 2", Z);
  if (P < 2 || P > Z || (Z % P) != 0 || (1 << LP) != P)
    $error("et_unit: P=%0d must be a power of two, 2 <= P <= Z, dividing Z=%0d", P, Z);
  if (MB < 2) $error("et_unit: MB=%0d must be >= 2", MB);
  if (OTH < 1) $error("et_unit: OTH=%0d must be >= 1", OTH);
  if (ET_LAT < INT_LAT || ET_LAT > 8) $error("et_unit: ET_LAT=%0d must be 3..8", ET_LAT);
  if (NS >= (1 << NUNSAT_W)) $error("et_unit: NUNSAT_W=%0d too small for MB*Z=%0d", NUNSAT_W, NS);
  if (HCHG_W < PCW) $error("et_unit: HCHG_W=%0d too small", HCHG_W);

  // ------------------------------------------------------------------ stage 0: rotation, popcount
  logic [P-1:0] dc, ds;
  assign dc = h_i ^ ha_i;
  assign ds = w_first_i ? h_i : dc;

  logic [DW-1:0] set0;          // effective check set of the write
  if (D > 1) begin : g_set
    assign set0 = w_set_i;
  end else begin : g_noset
    assign set0 = '0;
    logic unused_set;
    assign unused_set = ^w_set_i;
  end

  logic [OTH-1:0]      rv;                // rotated delta valid (stage A)
  logic [P-1:0]        rq    [OTH];       // rotated delta (stage A)
  logic [LW-1:0]       trow0 [OTH];       // target row / set (stage 0)
  logic [DW-1:0]       tset0 [OTH];
  for (genvar k = 0; k < OTH; k++) begin : g_oth
    logic [LZ-1:0] x;                     // (g - osh) mod Z
    logic [LP-1:0] kk, sh;
    assign x  = LZ'(set0) - osh_i[k*LZ +: LZ];
    assign kk = LP'(x >> LD);
    assign sh = LP'(0) - kk;              // (-k) mod P
    assign trow0[k] = ol_i[k*LW +: LW];
    if (D > 1) begin : g_ts
      assign tset0[k] = x[LD-1:0];
    end else begin : g_ts0
      assign tset0[k] = '0;
    end
    cyc_shift #(.N(P), .W(1), .SRC2(1'b0), .PIPE(1)) u_rot (
      .clk, .rst_n,
      .valid_i (w_valid_i && (32'(noth_i) > k)),
      .d_i     (ds),
      .d2_i    ('0),
      .sel2_i  (1'b0),
      .sh_i    (sh),
      .valid_o (rv[k]),
      .q_o     (rq[k]));
  end

  logic           pc_v;
  logic [PCW-1:0] pc_cnt;
  popcnt #(.N(P), .PIPE(1)) u_pc (
    .clk, .rst_n, .valid_i(w_valid_i), .x_i(dc), .valid_o(pc_v), .cnt_o(pc_cnt));

  // stage A registers
  logic           a_v, a_end;             // control
  logic [LW-1:0]  a_row;                  // datapath (enable w_valid_i)
  logic [DW-1:0]  a_set;
  logic [P-1:0]   a_ds;
  logic           a_it;
  logic [LW-1:0]  a_trow [OTH];
  logic [DW-1:0]  a_tset [OTH];
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      a_v   <= 1'b0;
      a_end <= 1'b0;
    end else begin
      a_v   <= w_valid_i;
      a_end <= w_valid_i & iter_end_i;
    end
  always_ff @(posedge clk)
    if (w_valid_i) begin
      a_row <= w_layer_i;
      a_set <= set0;
      a_ds  <= ds;
      a_it  <= w_it_i;
      for (int k = 0; k < OTH; k++) begin
        a_trow[k] <= trow0[k];
        a_tset[k] <= tset0[k];
      end
    end

  // ------------------------------------------------------------------ stage A: S, hchg, chg update
  logic [NS-1:0] s_q, s_mask;
  always_comb begin
    logic [P-1:0] w;
    s_mask = '0;
    for (int r = 0; r < MB; r++)
      for (int g = 0; g < D; g++) begin
        w = (a_row == LW'(r) && a_set == DW'(g)) ? a_ds : '0;
        for (int k = 0; k < OTH; k++)
          if (rv[k] && a_trow[k] == LW'(r) && a_tset[k] == DW'(g)) w = w ^ rq[k];
        s_mask[(r*D + g)*P +: P] = w;
      end
  end

  logic [HCHG_W-1:0] hchg_acc;
  logic [HCHG_W:0]   hchg_sum;
  logic              chg_acc, chg_fin, pc_nz;
  assign hchg_sum = (HCHG_W + 1)'(hchg_acc) + (HCHG_W + 1)'(pc_cnt);
  assign pc_nz    = pc_cnt != '0;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      s_q      <= '0;
      hchg_acc <= '0;
      chg_acc  <= 1'b0;
      chg_fin  <= 1'b0;
    end else if (cw_clr_i) begin
      s_q      <= '0;
      hchg_acc <= '0;
      chg_acc  <= 1'b0;
    end else if (a_v) begin
      s_q      <= s_q ^ s_mask;
      hchg_acc <= hchg_sum[HCHG_W] ? HCHG_MAX : hchg_sum[HCHG_W-1:0];
      if (a_end) begin
        chg_fin <= chg_acc | pc_nz;
        chg_acc <= 1'b0;
      end else begin
        chg_acc <= chg_acc | pc_nz;
      end
    end

  // pc_v is a_v (same write delayed by one register)
  logic unused_pcv;
  assign unused_pcv = pc_v;

  // ET-B par banks
  logic [1:0] pb;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) pb <= '0;
    else if (par_valid_i) pb[unit_it_i] <= par_bad_i | (pb[unit_it_i] & ~par_first_i);

  // ------------------------------------------------------------------ stage B: snapshot
  logic b_end, b_it;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) b_end <= 1'b0;
    else        b_end <= a_v & a_end & ~cw_clr_i;
  always_ff @(posedge clk)
    if (a_v) b_it <= a_it;

  logic              c_v;
  logic [MB-1:0]     c_por;
  logic [NS-1:0]     snap_q;
  logic [HCHG_W-1:0] c_hchg;
  logic              c_chg, c_pbad;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) c_v <= 1'b0;
    else        c_v <= b_end;
  always_ff @(posedge clk)
    if (b_end) begin
      for (int r = 0; r < MB; r++) c_por[r] <= |s_q[r*Z +: Z];
      snap_q <= s_q;
      c_hchg <= hchg_acc;
      c_chg  <= chg_fin;
      c_pbad <= pb[b_it];
    end

  // ------------------------------------------------------------------ stage C: decision
  logic c_sz, c_etb;
  assign c_sz  = ~|c_por;
  assign c_etb = ~c_pbad & ~c_chg;

  logic              o_v, o_sz, o_etb;
  logic [HCHG_W-1:0] o_hchg;
  if (ET_LAT == INT_LAT) begin : g_nodly
    assign o_v    = c_v;
    assign o_sz   = c_sz;
    assign o_etb  = c_etb;
    assign o_hchg = c_hchg;
  end else begin : g_dly
    // ET_LAT - 3 output registers; stage j takes stage j-1 (stage 0 = the decision of stage C)
    localparam int ND = ET_LAT - INT_LAT;
    for (genvar j = 0; j < ND; j++) begin : g_st
      logic              pv, psz, petb;
      logic [HCHG_W-1:0] ph;
      logic              v_q, sz_q, etb_q;
      logic [HCHG_W-1:0] h_q;
      if (j == 0) begin : g_first
        assign pv = c_v;  assign psz = c_sz;  assign petb = c_etb;  assign ph = c_hchg;
      end else begin : g_next
        assign pv = g_st[j-1].v_q;  assign psz = g_st[j-1].sz_q;
        assign petb = g_st[j-1].etb_q;  assign ph = g_st[j-1].h_q;
      end
      always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) v_q <= 1'b0;
        else        v_q <= pv;
      always_ff @(posedge clk)
        if (pv) begin
          sz_q  <= psz;
          etb_q <= petb;
          h_q   <= ph;
        end
    end
    assign o_v    = g_st[ND-1].v_q;
    assign o_sz   = g_st[ND-1].sz_q;
    assign o_etb  = g_st[ND-1].etb_q;
    assign o_hchg = g_st[ND-1].h_q;
  end

  assign dec_valid_o = o_v;
  assign synd_zero_o = o_sz;
  assign etb_ok_o    = o_etb;
  assign hchg_o      = o_hchg;
  assign stop_o      = (mode_i == ldpc_pkg::ET_A) ? o_sz : (mode_i == ldpc_pkg::ET_B) ? o_etb : 1'b0;

  // ------------------------------------------------------------------ nunsat: snapshot rows -> popcount
  logic          ns_busy;
  logic [LW-1:0] ns_row;
  logic          ns_feed, ns_first, ns_last;
  logic [LW-1:0] ns_sel;
  assign ns_feed  = c_v | ns_busy;
  assign ns_sel   = c_v ? '0 : ns_row;
  assign ns_first = c_v;
  assign ns_last  = ns_sel == LW'(MB - 1);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      ns_busy <= 1'b0;
      ns_row  <= '0;
    end else if (ns_feed) begin
      ns_busy <= ~ns_last;
      ns_row  <= ns_sel + LW'(1);
    end

  logic           nc_v, nc_first, nc_last;
  logic [ZCW-1:0] nc_cnt;
  popcnt #(.N(Z), .PIPE(1)) u_ns (
    .clk, .rst_n, .valid_i(ns_feed), .x_i(snap_q[ns_sel*Z +: Z]), .valid_o(nc_v), .cnt_o(nc_cnt));
  always_ff @(posedge clk)
    if (ns_feed) begin
      nc_first <= ns_first;
      nc_last  <= ns_last;
    end

  logic [NUNSAT_W-1:0] ns_acc, ns_sum;
  logic                ns_v;
  assign ns_sum = (nc_first ? '0 : ns_acc) + NUNSAT_W'(nc_cnt);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) ns_v <= 1'b0;
    else        ns_v <= nc_v & nc_last;
  always_ff @(posedge clk)
    if (nc_v) ns_acc <= ns_sum;
  assign nunsat_valid_o = ns_v;
  assign nunsat_o       = ns_acc;

endmodule
