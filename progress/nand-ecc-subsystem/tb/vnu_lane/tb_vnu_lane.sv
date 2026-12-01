// tb_vnu_lane: vnu_lane (rtl/l0/vnu_lane.sv) against the golden g_rsel and g_app_upd (tb/dpi gd_rsel,
// gd_app_upd), N4-2. The golden context (code table +QC, default t8; the table is not used by these kernels) is
// configured with (wc, wm, wa) = (min(W_M - 1, 8), W_M, W_A), NMS NMS_NUM/16 and aupd = AUPD. For an edge with
// d = a - R_old the golden is called with (a, R_old) = (d, 0) and Q = golden sat(d, MMAX) (gd_cnu of the single
// edge, cached per d): R = gd_rsel(f1, f2, idx, sgn, Q < 0, rpos), APP = gd_app_upd(d, 0, Q, R), h = APP < 0,
// dlt = h ^ ha.
// Modes (+MODE, bit mask, default 1|2):
//   1 EX   exhaustive: every d in [-(2^W_A - 1), 2^W_A - 1] (the whole W_A+1 bit range except the most negative
//          value) x f1 in [0, FMAX] x f2 in [0, FMAX] x (rpos == idx) x sgn x ha. Per (f1, f2, sgn) one P2 load
//          (random idx) in the same cycle as the last edge of the previous group (that edge still uses the old P2);
//          rpos = idx or a random different value; d, ha, rpos order shuffled inside the group
//   2 RND  +NRAND random edges in random groups: P2 loads at random times (with or without an edge in the same
//          cycle, repeated loads), valid_i gaps (+GPCT), random f outside [0, FMAX] up to the port width, f1 > f2,
//          d in the decoder range [-(AMAX + FMAX), AMAX + FMAX] or the whole port range, saturation boundaries
//          (d + R = +-AMAX, +-(AMAX + 1); d = +-MMAX, +-(MMAX + 1))
// While load_i (valid_i) is 0 the P2 (edge) inputs are random and must be ignored.
// Checks (negedge): valid_o exactly LATENCY = 1 cycle after valid_i and never otherwise; rnew_o, app_o, h_o, dlt_o
// = golden (no X); LATENCY localparam = 1.
// Plusargs: +SEED, +MODE, +NRAND (default 1000000), +GPCT (default 10), +QC (default ../../model/code/qc_t8.txt).
`timescale 1ns / 1ps
module tb_vnu_lane #(
  parameter int W_A     = 8,
  parameter int W_M     = 7,
  parameter int IDX_W   = 6,
  parameter bit AUPD    = 1'b1,
  parameter int NMS_NUM = 12
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;

  localparam int AMAX = 2 ** (W_A - 1) - 1;
  localparam int MMAX = 2 ** (W_M - 1) - 1;
  localparam int FMAX = (MMAX * NMS_NUM) / 16;
  localparam int DMAX = 2 ** W_A - 1;         // |d| range of the W_A+1 bit port
  localparam int SPEC_LAT = 1;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic                  load_i = 1'b0, sgn_i = 1'b0, valid_i = 1'b0, ha_i = 1'b0;
  logic [W_M-2:0]        f1_i = '0, f2_i = '0;
  logic [IDX_W-1:0]      idx_i = '0, rpos_i = '0;
  logic signed [W_A:0]   d_i = '0;
  logic                  valid_o, h_o, dlt_o;
  logic signed [W_M-1:0] rnew_o;
  logic signed [W_A-1:0] app_o;

  vnu_lane #(.W_A(W_A), .W_M(W_M), .IDX_W(IDX_W), .AUPD(AUPD)) dut (
    .clk, .rst_n, .load_i, .f1_i, .f2_i, .idx_i, .sgn_i, .valid_i, .d_i, .ha_i, .rpos_i,
    .valid_o, .rnew_o, .app_o, .h_o, .dlt_o);

  tb_checker c_v = new("valid"), c_r = new("rnew"), c_a = new("app"), c_h = new("h_dlt"), c_lat = new("latency");

  typedef struct { int r; int a; int h; int dl; } exp_t;
  typedef struct { int f1; int f2; int idx; int sgn; } p2_t;
  longint unsigned cyc = 0;
  exp_t exp_v [longint unsigned];
  p2_t  p2;              // contents of the DUT's P2 register as loaded so far (register semantics)
  bit   p2_set = 1'b0;

  chandle g;
  int qtab [int];        // golden Q = sat(d, MMAX) per d
  int gpct = 10;
  longint n_vec = 0, n_load = 0, n_eq = 0, n_appsat = 0, n_dlt = 0, n_qsat = 0;

  task automatic step();
    @(posedge clk);
    cyc++;
  endtask

  function automatic int rnd(int lo, int hi);
    return lo + int'($urandom_range(hi - lo));
  endfunction

  function automatic int golden_q(int d);
    if (!qtab.exists(d)) begin
      shortint a[] = new[1], r[] = new[1], q[] = new[1];
      int st[] = new[5];
      a[0] = shortint'(d); r[0] = 0;
      if (gd_cnu(g, 1, a, r, q, st) != 0) $fatal(1, "DPI gd_cnu failed");
      qtab[d] = q[0];
    end
    return qtab[d];
  endfunction

  // one cycle: optional P2 load and optional edge; inputs of a disabled side are random
  task automatic cycle(bit ld, p2_t np, bit v, int d, bit ha, int rpos);
    load_i <= ld;
    f1_i   <= ld ? (W_M - 1)'(np.f1) : (W_M - 1)'($urandom);
    f2_i   <= ld ? (W_M - 1)'(np.f2) : (W_M - 1)'($urandom);
    idx_i  <= ld ? IDX_W'(np.idx) : IDX_W'($urandom);
    sgn_i  <= ld ? 1'(np.sgn) : 1'($urandom);
    valid_i <= v;
    d_i    <= v ? (W_A + 1)'(d) : (W_A + 1)'($urandom);
    ha_i   <= v ? ha : 1'($urandom);
    rpos_i <= v ? IDX_W'(rpos) : IDX_W'($urandom);
    if (v) begin
      int q, r, a;
      if (!p2_set) $fatal(1, "TB edge before the first P2 load");
      q = golden_q(d);
      r = gd_rsel(p2.f1, p2.f2, p2.idx, p2.sgn, q < 0, rpos);
      a = gd_app_upd(g, d, 0, q, r);
      exp_v[cyc + SPEC_LAT] = '{r: r, a: a, h: a < 0, dl: (a < 0) ^ ha};
      n_vec++; n_eq += rpos == p2.idx; n_appsat += (a == AMAX || a == -AMAX); n_dlt += (a < 0) ^ ha;
      n_qsat += (q == MMAX || q == -MMAX);
    end
    if (ld) begin p2 = np; p2_set = 1'b1; n_load++; end   // after the edge: same-cycle edge used the old P2
    step();
  endtask

  task automatic idle();
    p2_t z;
    cycle(1'b0, z, 1'b0, 0, 1'b0, 0);
  endtask

  // ---- checker
  always @(negedge clk) begin
    if (rst_n) begin
      if (exp_v.exists(cyc)) begin
        automatic exp_t e = exp_v[cyc];
        if (valid_o !== 1'b1) c_v.fail($sformatf("cycle %0d: valid_o=%b, expected 1", cyc, valid_o));
        else begin
          c_v.pass();
          if ($isunknown(rnew_o) || int'(rnew_o) != e.r)
            c_r.fail($sformatf("cycle %0d: rnew_o=%0d exp %0d", cyc, rnew_o, e.r));
          else c_r.pass();
          if ($isunknown(app_o) || int'(app_o) != e.a)
            c_a.fail($sformatf("cycle %0d: app_o=%0d exp %0d", cyc, app_o, e.a));
          else c_a.pass();
          if ($isunknown({h_o, dlt_o}) || int'(h_o) != e.h || int'(dlt_o) != e.dl)
            c_h.fail($sformatf("cycle %0d: h_o=%b dlt_o=%b exp %0d %0d", cyc, h_o, dlt_o, e.h, e.dl));
          else c_h.pass();
        end
        exp_v.delete(cyc);
      end else begin
        if (valid_o !== 1'b0) c_v.fail($sformatf("cycle %0d: valid_o=%b, expected 0", cyc, valid_o));
        else c_v.pass();
      end
    end else if (valid_o !== 1'b0) c_v.fail($sformatf("valid_o=%b during reset", valid_o));
  end

  function automatic int other_idx(int idx);
    int r;
    case ($urandom_range(3))
      0: r = idx ^ 1;                       // differs in the LSB
      1: r = idx ^ (1 << (IDX_W - 1));      // differs in the MSB
      default: do r = $urandom_range((1 << IDX_W) - 1); while (r == idx);
    endcase
    return IDX_W > 0 ? r : 0;
  endfunction

  // exhaustive: one group per (f1, f2, sgn); inside the group every d x eq x ha in shuffled order
  task automatic run_ex();
    int ord[];
    p2_t grp[$];
    ord = new[(2 * DMAX + 1) * 4];
    foreach (ord[i]) ord[i] = i;
    for (int f1 = 0; f1 <= FMAX; f1++)
      for (int f2 = 0; f2 <= FMAX; f2++)
        for (int s = 0; s < 2; s++) grp.push_back('{f1: f1, f2: f2, idx: $urandom_range((1 << IDX_W) - 1), sgn: s});
    cycle(1'b1, grp[0], 1'b0, 0, 1'b0, 0);                 // first group: load alone
    foreach (grp[gi]) begin
      ord.shuffle();
      foreach (ord[i]) begin
        int d = ord[i] / 4 - DMAX, eq = ord[i] % 2, ha = (ord[i] / 2) % 2;
        int rp = eq ? grp[gi].idx : other_idx(grp[gi].idx);
        // the next group's load rides on this group's last edge (that edge still uses this group's P2)
        bit ld = (i == ord.size() - 1) && (gi + 1 < grp.size());
        cycle(ld, ld ? grp[gi + 1] : grp[gi], 1'b1, d, ha[0], rp);
      end
    end
  endtask

  // random d: decoder range, whole port range, or saturation boundaries
  function automatic int rnd_d(int r);
    case ($urandom_range(9))
      0, 1: return rnd(-DMAX, DMAX);
      2: begin int b[8] = '{AMAX, -AMAX, AMAX + 1, -AMAX - 1, MMAX, -MMAX, MMAX + 1, -MMAX - 1};
           return b[$urandom_range(7)] - (($urandom_range(1) == 1) ? r : 0); end
      3: return $urandom_range(1) ? DMAX : -DMAX;
      default: return rnd(-(AMAX + FMAX), AMAX + FMAX);
    endcase
  endfunction

  function automatic p2_t rnd_p2();
    p2_t x;
    int fm = (2 ** (W_M - 1)) - 1;
    case ($urandom_range(5))
      0: begin x.f1 = rnd(0, fm); x.f2 = rnd(0, fm); end                    // port range, any order
      1: begin x.f1 = rnd(0, FMAX); x.f2 = x.f1; end                        // f1 = f2
      2: begin x.f1 = $urandom_range(1) ? 0 : FMAX; x.f2 = $urandom_range(1) ? 0 : FMAX; end
      default: begin x.f1 = rnd(0, FMAX); x.f2 = rnd(x.f1, FMAX); end       // decoder: f1 <= f2
    endcase
    x.idx = $urandom_range((1 << IDX_W) - 1);
    x.sgn = $urandom_range(1);
    return x;
  endfunction

  task automatic run_rnd(int n);
    p2_t np = rnd_p2();
    cycle(1'b1, np, 1'b0, 0, 1'b0, 0);
    for (int k = 0; k < n; ) begin
      int u = $urandom_range(99);
      bit ld = u < 4, v = $urandom_range(99) >= gpct;
      int d = 0, rp = 0, rr;
      bit ha = $urandom_range(1);
      if (ld) np = rnd_p2();
      if (v) begin
        rr = p2.f1;
        d = rnd_d(rr);
        rp = $urandom_range(1) ? p2.idx : other_idx(p2.idx);
        k++;
      end
      cycle(ld, np, v, d, ha, rp);
    end
  endtask

  task automatic main();
    int unsigned seed;
    int mode = 3, nrand = 1000000;
    string qc = "../../model/code/qc_t8.txt";
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("MODE=%d", mode));
    void'($value$plusargs("NRAND=%d", nrand));
    void'($value$plusargs("GPCT=%d", gpct));
    void'($value$plusargs("QC=%s", qc));
    $display("tb_vnu_lane: W_A=%0d W_M=%0d IDX_W=%0d AUPD=%0d NMS_NUM=%0d (FMAX %0d) seed=%0d MODE=%0d NRAND=%0d GPCT=%0d",
             W_A, W_M, IDX_W, AUPD, NMS_NUM, FMAX, seed, mode, nrand, gpct);
    g = gd_open(qc);
    if (g == null) $fatal(1, "DPI_OPEN cannot open %s", qc);
    if (gd_cfg(g, (W_M - 1 > 8) ? 8 : W_M - 1, W_M, W_A, DF_NMS, NMS_NUM, 20, DF_ET_A,
               AUPD ? DF_AUPD_EXACT : DF_AUPD_SAT) != 0)
      $fatal(1, "DPI gd_cfg rejected the format");
    if (gd_info(g, G_AUPD) != (AUPD ? DF_AUPD_EXACT : DF_AUPD_SAT)) $fatal(1, "golden aupd not set");
    if (dut.LATENCY !== SPEC_LAT) c_lat.fail($sformatf("LATENCY=%0d, spec %0d", dut.LATENCY, SPEC_LAT));
    else c_lat.pass();

    repeat (3) idle();
    rst_n <= 1'b1;
    idle();
    if (mode & 1) run_ex();
    if (mode & 2) run_rnd(nrand);
    repeat (4) idle();
    if (exp_v.num() != 0) c_v.fail("expected outputs never checked");
    $display("tb_vnu_lane: edges %0d, P2 loads %0d; rpos == idx %0d, |Q| = MMAX %0d, |APP| = AMAX %0d, dlt = 1 %0d",
             n_vec, n_load, n_eq, n_qsat, n_appsat, n_dlt);
    void'(tb_final_report('{c_v, c_r, c_a, c_h, c_lat}));
    gd_close(g);
    $finish;
  endtask

  initial main();
endmodule
