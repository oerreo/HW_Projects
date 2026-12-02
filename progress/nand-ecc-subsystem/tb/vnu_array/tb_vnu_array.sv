// tb_vnu_array: vnu_array (rtl/l1/vnu_array.sv) by golden trace replay, N4-3.
// Golden: tb/dpi gd_decode_trace of whole frames with the layer edge order = RTL ROM read order (tb_frame_pkg
// fr_open), then per iteration it, layer L and check set g (D = Z / P) one unit:
//   P2 load: lane u (check g + D*u) = g_tr_cn {f1, f2, idx, sgn} of the check
//   LAYER_DC[L] edges in ROM write order w = 0..dc-1 (column WR_COL[e], e = LAYER_BASE[L] + w, rpos_i =
//   WR_RPOS[e], the read slot of the column): lane u q_i = {LI < 0, LI - ROLD} of (check, rpos)
// Checks (negedge): valid_o exactly LATENCY = 1 cycle after each edge and never otherwise; lane u rnew_o =
// RNEW(check, rpos), app_o = LO(check, rpos), h_o = LO < 0, dlt_o = h ^ (LI < 0); LATENCY localparam = 1;
// RD_COL[base + WR_RPOS[e]] = WR_COL[e] (ROM consistency).
// P2 load timing: in the same cycle as the last edge of the previous unit (that edge must still use the old
// P2) or after 1..3 cycles; sometimes an extra load of random data in an idle cycle before the real load.
// While load_i / valid_i are 0 their data inputs are random. Edge gaps +GPCT percent.
// Frames (+KIND, +NCH, +NRF, +CHSEED) and config as tb_cnu_array. Plusargs: +SEED, +KIND (default 15), +NCH
// (default 4), +NRF (default 4), +CHSEED, +GPCT (default 10), +CODE_DIR, +TLC.
`timescale 1ns / 1ps
module tb_vnu_array #(
  parameter int P       = 128,
  parameter int W_CH    = 6,
  parameter int W_M     = 7,
  parameter int W_A     = 8,
  parameter int IDX_W   = 6,
  parameter int NMS_NUM = 12,
  parameter bit AUPD    = 1'b1
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import tb_frame_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::MB, ldpc_code_pkg::Z, ldpc_code_pkg::LAYER_DC,
         ldpc_code_pkg::LAYER_BASE, ldpc_code_pkg::RD_COL, ldpc_code_pkg::WR_COL, ldpc_code_pkg::WR_RPOS;

  localparam int D     = Z / P;
  localparam int CHMAX = 2 ** (W_CH - 1) - 1;
  localparam int AMAX  = 2 ** (W_A - 1) - 1;
  localparam int W_QE = W_A + 2, W_F = W_M - 1;
  localparam int SPEC_LAT = 1;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic                 load_i = 1'b0, valid_i = 1'b0;
  logic [P*W_F-1:0]     f1_i = '0, f2_i = '0;
  logic [P*IDX_W-1:0]   idx_i = '0;
  logic [P-1:0]         sgn_i = '0;
  logic [P*W_QE-1:0]    q_i = '0;
  logic [IDX_W-1:0]     rpos_i = '0;
  logic                 valid_o;
  logic [P*W_M-1:0]     rnew_o;
  logic [P*W_A-1:0]     app_o;
  logic [P-1:0]         h_o, dlt_o;

  vnu_array #(.P(P), .W_A(W_A), .W_M(W_M), .IDX_W(IDX_W), .AUPD(AUPD)) dut (
    .clk, .rst_n, .load_i, .f1_i, .f2_i, .idx_i, .sgn_i, .valid_i, .q_i, .rpos_i,
    .valid_o, .rnew_o, .app_o, .h_o, .dlt_o);

  tb_checker c_v = new("valid"), c_rn = new("lane_rnew"), c_app = new("lane_app"), c_h = new("lane_h_dlt"),
             c_rom = new("rom_rpos"), c_lat = new("spec_lat"), c_gold = new("golden_frame");

  typedef struct { longint unsigned cyc; int rn[]; int app[]; int h[]; int dl[]; } exp_t;
  exp_t exp_q[$];
  longint unsigned cyc = 0;
  bit pend_load = 1'b0;      // a P2 load is waiting to be driven together with the next edge or idle cycle

  chandle g;
  int gpct = 10;
  longint n_frames = 0, n_units = 0, n_edges = 0, n_iters = 0, n_ok = 0, n_same = 0, n_app_sat = 0,
          n_dsat = 0, n_dlt = 0, n_garb = 0;

  task automatic step();
    @(posedge clk);
    cyc++;
  endtask

  // random data on every input whose enable is 0
  task automatic rnd_inputs(bit keep_p2);
    logic [P*W_QE-1:0] rq;
    for (int u = 0; u < P; u++) rq[u*W_QE +: W_QE] = W_QE'($urandom);
    q_i <= rq; rpos_i <= IDX_W'($urandom);
    if (!keep_p2) begin
      logic [P*W_F-1:0] r1, r2;
      logic [P*IDX_W-1:0] ri;
      for (int u = 0; u < P; u++) begin
        r1[u*W_F +: W_F] = W_F'($urandom); r2[u*W_F +: W_F] = W_F'($urandom); ri[u*IDX_W +: IDX_W] = IDX_W'($urandom);
      end
      f1_i <= r1; f2_i <= r2; idx_i <= ri; sgn_i <= P'({$urandom, $urandom, $urandom, $urandom});
    end
  endtask

  task automatic idle();
    valid_i <= 1'b0;
    load_i  <= 1'b0;
    rnd_inputs(1'b0);
    step();
  endtask

  task automatic run_frame(byte llr[], string tag);
    byte hard[];
    int iters, synd, ok;
    hard = new[llr.size()];
    ok = gd_decode_trace(g, llr, hard, iters, synd);
    if (ok < 0) $fatal(1, "gd_decode_trace failed (%s)", tag);
    c_gold.pass();
    n_frames++; n_iters += iters; n_ok += ok;
    for (int it = 0; it < iters; it++)
      for (int L = 0; L < MB; L++) begin
        int dc = LAYER_DC[L];
        shortint li[], ro[], rn[], lo[], f1[], f2[];
        byte idx[], sg[];
        li = new[Z*dc]; ro = new[Z*dc]; rn = new[Z*dc]; lo = new[Z*dc];
        f1 = new[Z]; f2 = new[Z]; idx = new[Z]; sg = new[Z];
        if (gd_tr_layer(g, it, L, G_LI, li) != Z*dc || gd_tr_layer(g, it, L, G_ROLD, ro) != Z*dc ||
            gd_tr_layer(g, it, L, G_RNEW, rn) != Z*dc || gd_tr_layer(g, it, L, G_LO, lo) != Z*dc ||
            gd_tr_cn(g, it, L, f1, f2, idx, sg) <= 0)
          $fatal(1, "trace read failed: %s it %0d L %0d", tag, it, L);
        for (int gs = 0; gs < D; gs++) run_unit(L, gs, dc, li, ro, rn, lo, f1, f2, idx, sg);
      end
  endtask

  // drive the P2 load of a unit: either with the last edge of the previous unit (left in pend_load by the
  // caller of the edges) or now, after an optional garbage load
  task automatic run_unit(int L, int gs, int dc, shortint li[], shortint ro[], shortint rn[], shortint lo[],
                          shortint f1[], shortint f2[], byte idx[], byte sg[]);
    logic [P*W_F-1:0] v1, v2;
    logic [P*IDX_W-1:0] vi;
    logic [P-1:0] vs;
    for (int u = 0; u < P; u++) begin
      int ck = gs + D * u;
      v1[u*W_F +: W_F] = W_F'(f1[ck]); v2[u*W_F +: W_F] = W_F'(f2[ck]);
      vi[u*IDX_W +: IDX_W] = IDX_W'(idx[ck]); vs[u] = sg[ck][0];
    end
    n_units++;
    // load: the previous unit's last edge is still in the input registers if pend_load (same cycle), else idle
    if (pend_load) begin
      // same cycle as the previous unit's last edge: that edge (already set up, step not yet taken) uses old P2
      load_i <= 1'b1; f1_i <= v1; f2_i <= v2; idx_i <= vi; sgn_i <= vs;
      n_same++;
      step();
      pend_load = 1'b0;
    end else begin
      if ($urandom_range(4) == 0) begin
        valid_i <= 1'b0; load_i <= 1'b1; rnd_inputs(1'b0); n_garb++;   // garbage load, overwritten below
        step();
      end
      valid_i <= 1'b0; load_i <= 1'b1; f1_i <= v1; f2_i <= v2; idx_i <= vi; sgn_i <= vs;
      rnd_inputs(1'b1);
      step();
    end
    for (int w = 0; w < dc; w++) begin
      int e = LAYER_BASE[L] + w, rp = WR_RPOS[e];
      exp_t x;
      logic [P*W_QE-1:0] qv;
      if (RD_COL[LAYER_BASE[L] + rp] != WR_COL[e])
        c_rom.fail($sformatf("layer %0d write slot %0d: WR_COL %0d RD_COL[rpos %0d] %0d", L, w, WR_COL[e], rp,
                             RD_COL[LAYER_BASE[L] + rp]));
      else c_rom.pass();
      x.rn = new[P]; x.app = new[P]; x.h = new[P]; x.dl = new[P];
      for (int u = 0; u < P; u++) begin
        int ck = gs + D * u, k = ck * dc + rp, d = li[k] - ro[k];
        qv[u*W_QE +: W_QE] = {li[k] < 0, (W_A+1)'(d)};
        x.rn[u] = rn[k]; x.app[u] = lo[k]; x.h[u] = lo[k] < 0; x.dl[u] = (lo[k] < 0) ^ (li[k] < 0);
        n_app_sat += lo[k] == AMAX || lo[k] == -AMAX;
        n_dsat += d > 2 ** (W_M - 1) - 1 || d < -(2 ** (W_M - 1) - 1);
        n_dlt += x.dl[u];
      end
      while ($urandom_range(99) < gpct) idle();
      valid_i <= 1'b1; load_i <= 1'b0; q_i <= qv; rpos_i <= IDX_W'(rp);
      rnd_inputs_p2();
      x.cyc = cyc + SPEC_LAT;
      exp_q.push_back(x);
      n_edges++;
      if (w == dc - 1 && $urandom_range(2) == 0) begin
        pend_load = 1'b1;                     // the next unit loads P2 in this cycle
        return;
      end
      step();
    end
    if ($urandom_range(3) == 0) repeat ($urandom_range(1, 3)) idle();
  endtask

  task automatic rnd_inputs_p2();
    logic [P*W_F-1:0] r1, r2;
    logic [P*IDX_W-1:0] ri;
    for (int u = 0; u < P; u++) begin
      r1[u*W_F +: W_F] = W_F'($urandom); r2[u*W_F +: W_F] = W_F'($urandom); ri[u*IDX_W +: IDX_W] = IDX_W'($urandom);
    end
    f1_i <= r1; f2_i <= r2; idx_i <= ri; sgn_i <= P'({$urandom, $urandom, $urandom, $urandom});
  endtask

  // ---- checker
  always @(negedge clk) begin
    if (rst_n) begin
      if (exp_q.size() > 0 && exp_q[0].cyc == cyc) begin
        automatic exp_t x = exp_q.pop_front();
        if (valid_o !== 1'b1) c_v.fail($sformatf("cycle %0d: valid_o=%b, expected 1", cyc, valid_o));
        else begin
          c_v.pass();
          for (int u = 0; u < P; u++) begin
            automatic int rn = int'($signed(rnew_o[u*W_M +: W_M]));
            automatic int ap = int'($signed(app_o[u*W_A +: W_A]));
            if ($isunknown(rnew_o[u*W_M +: W_M]) || rn != x.rn[u])
              c_rn.fail($sformatf("cycle %0d lane %0d: rnew %0d exp %0d", cyc, u, rn, x.rn[u]));
            else c_rn.pass();
            if ($isunknown(app_o[u*W_A +: W_A]) || ap != x.app[u])
              c_app.fail($sformatf("cycle %0d lane %0d: app %0d exp %0d", cyc, u, ap, x.app[u]));
            else c_app.pass();
            if (h_o[u] !== 1'(x.h[u]) || dlt_o[u] !== 1'(x.dl[u]))
              c_h.fail($sformatf("cycle %0d lane %0d: h %b dlt %b exp %0d %0d", cyc, u, h_o[u], dlt_o[u], x.h[u],
                                 x.dl[u]));
            else c_h.pass();
          end
        end
      end else begin
        if (valid_o !== 1'b0) c_v.fail($sformatf("cycle %0d: valid_o=%b, expected 0", cyc, valid_o));
        else c_v.pass();
      end
    end
  end

  task automatic main();
    string dir = "../../model/code", tlc = "../../data/params/tlc_cui2021.txt";
    int unsigned seed;
    int kind = 15, nch = 4, nrf = 4;
    longint unsigned chseed = 64'h4E34;
    chandle ch[4];
    real alpha[4] = '{2.15, 2.6, 3.4, 2.6};
    int  lev[4] = '{7, 7, 7, 1};
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("KIND=%d", kind));
    void'($value$plusargs("NCH=%d", nch));
    void'($value$plusargs("NRF=%d", nrf));
    void'($value$plusargs("CHSEED=%d", chseed));
    void'($value$plusargs("GPCT=%d", gpct));
    void'($value$plusargs("CODE_DIR=%s", dir));
    void'($value$plusargs("TLC=%s", tlc));
    $display("tb_vnu_array: code %s Z %0d P %0d D %0d format (%0d,%0d,%0d) NMS %0d/16 AUPD %0d seed %0d kind %0d nch %0d nrf %0d chseed %0d",
             CODE_NAME, Z, P, D, W_CH, W_M, W_A, NMS_NUM, AUPD, seed, kind, nch, nrf, chseed);
    if (D * P != Z) $fatal(1, "P=%0d does not divide Z=%0d", P, Z);
    g = fr_open(dir);
    if (dut.LATENCY !== SPEC_LAT) c_lat.fail($sformatf("LATENCY=%0d, spec %0d", dut.LATENCY, SPEC_LAT));
    else c_lat.pass();
    repeat (3) idle();
    rst_n <= 1'b1;
    repeat (2) idle();
    if (kind & 1) for (int k = 0; k < N_SAT; k++) begin
      byte l[]; int it, et; string tag;
      tag = fr_dir(g, FK_SAT, k, CHMAX, l, it, et);
      fr_cfg(g, W_CH, W_M, W_A, NMS_NUM, it, et, AUPD);
      run_frame(l, tag);
    end
    if (kind & 2) for (int k = 0; k < N_DEG2; k++) begin
      byte l[]; int it, et; string tag;
      tag = fr_dir(g, FK_DEG2, k, CHMAX, l, it, et);
      fr_cfg(g, W_CH, W_M, W_A, NMS_NUM, it, et, AUPD);
      run_frame(l, tag);
    end
    if (kind & 4) begin
      for (int i = 0; i < 4; i++) begin
        ch[i] = gd_ch_open(tlc, 30, 3000, alpha[i], 0, 15, 2.0, lev[i], 2, W_CH, 3.0, CHMAX < 15 ? CHMAX : 15);
        if (ch[i] == null) $fatal(1, "DPI_OPEN channel %s", tlc);
      end
      for (int f = 0; f < nch; f++) begin
        byte u[], cw[], q[], l[];
        int n = gd_info(g, G_N);
        u = new[gd_info(g, G_K)]; cw = new[n]; q = new[n]; l = new[n];
        void'(gd_frame(g, ch[f % 4], chseed, longint'(f), 0, u, cw, q, l));
        cfg_rand();
        run_frame(l, $sformatf("ch%0d", f));
      end
      foreach (ch[i]) gd_ch_close(ch[i]);
    end
    if (kind & 8) for (int f = 0; f < nrf; f++) begin
      byte l[];
      fr_rnd(g, CHMAX, $urandom_range(1) ? $urandom_range(10) : $urandom_range(100), l);
      cfg_rand();
      run_frame(l, $sformatf("rnd%0d", f));
    end
    if (pend_load) begin pend_load = 1'b0; step(); end
    repeat (4) idle();
    if (exp_q.size() != 0) c_v.fail("expected outputs left at the end");
    $display("STATS frames=%0d iterations=%0d ok=%0d units=%0d edges=%0d load_with_edge=%0d garbage_loads=%0d lanes_app_sat=%0d lanes_d_beyond_mmax=%0d lanes_dlt=%0d",
             n_frames, n_iters, n_ok, n_units, n_edges, n_same, n_garb, n_app_sat, n_dsat, n_dlt);
    void'(tb_final_report('{c_v, c_rn, c_app, c_h, c_rom, c_lat, c_gold}));
    gd_close(g);
    $finish;
  endtask

  task automatic cfg_rand();
    int r = $urandom_range(99), et, iters;
    if (r < 60) begin et = DF_ET_A; iters = 20; end
    else if (r < 85) begin et = DF_ET_B; iters = 20; end
    else begin et = DF_ET_NONE; iters = $urandom_range(1, 6); end
    if (et != DF_ET_NONE && $urandom_range(9) == 0) iters = $urandom_range(3, 8);
    fr_cfg(g, W_CH, W_M, W_A, NMS_NUM, iters, et, AUPD);
  endtask

  initial main();
endmodule
