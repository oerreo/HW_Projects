// tb_cnu_array: cnu_array (rtl/l1/cnu_array.sv) by golden trace replay, N4-3.
// Golden: tb/dpi gd_decode_trace of whole frames with the layer edge order = RTL ROM read order (tb_frame_pkg
// fr_open, g_cfg_order), then per iteration it, layer L and check set g (D = Z / P; P = Z: one set) one unit of
// LAYER_DC[L] edges in read slot order j = 0..dc-1 (column RD_COL[LAYER_BASE[L] + j], slot_i = j):
//   lane u = check g + D*u:  a = LI(check, j), R_old = ROLD(check, j), mask_i = (it == 0)
//   (with mask_i = 1 the rold_i lanes are random and must be ignored; the golden R_old is 0 there)
// Checks (negedge): dv_o exactly LAT_D = 1 cycle after each edge and never otherwise; q_o lane u = {a < 0,
// a - R_old} and sat(d, MMAX) = golden Q; res_valid_o exactly LAT_RES = 2 cycles after each last edge and never
// otherwise; F lanes {f1, f2, idx, sgn} = g_tr_cn of the check (idx bit-exact: ROM order golden), par =
// g_tr_par, par_any_o = OR of the golden par; F held between pulses; LAT_D / LAT_RES localparams = (1, 2).
// Frames (+KIND bit mask): 1 FK_SAT (7 directional, ET none 8 it), 2 FK_DEG2 (16 directional, ET-A 20),
// 4 +NCH channel frames (gd_frame seed +CHSEED, stream = frame index, alpha 2.15 / 2.6 / 3.4 with 7 levels and
// 2.6 hard, in turn), 8 +NRF random LLR frames (wrong sign 0..1 % or 0..10 %, half each). Channel and random frames: ET-A 20
// (60 %), ET-B 20 (25 %), none 1..6 iterations (15 %), sometimes a cap of 3..8.
// Timing: valid_i gaps inside units (+GPCT percent per edge), 0..3 idle cycles between units (often back to
// back); while valid_i = 0 every other input is random.
// Plusargs: +SEED, +KIND (default 15), +NCH (default 4), +NRF (default 4), +CHSEED (default 0x4E34), +GPCT
// (default 10), +CODE_DIR (default ../../model/code), +TLC (default ../../data/params/tlc_cui2021.txt).
`timescale 1ns / 1ps
module tb_cnu_array #(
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
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::MB, ldpc_code_pkg::Z, ldpc_code_pkg::LAYER_DC;

  localparam int D    = Z / P;
  localparam int AMAX = 2 ** (W_A - 1) - 1;
  localparam int MMAX = 2 ** (W_M - 1) - 1;
  localparam int CHMAX = 2 ** (W_CH - 1) - 1;
  localparam int W_QE = W_A + 2, W_F = W_M - 1;
  localparam int SPEC_LAT_D = 1, SPEC_LAT_RES = 2;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic                   valid_i = 1'b0, first_i = 1'b0, last_i = 1'b0, mask_i = 1'b0;
  logic [IDX_W-1:0]       slot_i = '0;
  logic [P*W_A-1:0]       a_i = '0;
  logic [P*W_M-1:0]       rold_i = '0;
  logic                   dv_o, res_valid_o, par_any_o;
  logic [P*W_QE-1:0]      q_o;
  logic [P*W_F-1:0]       res_f1_o, res_f2_o;
  logic [P*IDX_W-1:0]     res_idx_o;
  logic [P-1:0]           res_sgn_o, res_par_o;

  cnu_array #(.P(P), .W_A(W_A), .W_M(W_M), .IDX_W(IDX_W), .NMS_NUM(NMS_NUM)) dut (
    .clk, .rst_n, .valid_i, .first_i, .last_i, .mask_i, .slot_i, .a_i, .rold_i,
    .dv_o, .q_o, .res_valid_o, .res_f1_o, .res_f2_o, .res_idx_o, .res_sgn_o, .res_par_o, .par_any_o);

  tb_checker c_dv = new("edge_valid"), c_d = new("lane_d_ha"), c_q = new("lane_q"), c_rv = new("res_valid"),
             c_res = new("lane_f1_f2_idx_sgn"), c_par = new("lane_par"), c_pany = new("par_any"),
             c_hold = new("result_hold"), c_lat = new("spec_lat"), c_gold = new("golden_frame");

  typedef struct { longint unsigned cyc; int d[]; int ha[]; int q[]; } eexp_t;
  typedef struct { longint unsigned cyc; int f1[]; int f2[]; int idx[]; int sgn[]; int par[]; } rexp_t;
  eexp_t exp_e[$];
  rexp_t exp_r[$];
  longint unsigned cyc = 0;
  logic [P*W_F-1:0] h_f1, h_f2;
  logic [P*IDX_W-1:0] h_idx;
  logic [P-1:0] h_sgn, h_par;
  bit have_held = 1'b0;

  chandle g;
  int gpct = 10;
  longint n_frames = 0, n_units = 0, n_edges = 0, n_ties = 0, n_tie_idx = 0, n_qsat = 0, n_mask_units = 0;
  longint n_iters = 0, n_ok = 0, n_par1 = 0;

  task automatic step();
    @(posedge clk);
    cyc++;
  endtask

  function automatic int sat(int x, int m);
    return x > m ? m : (x < -m ? -m : x);
  endfunction

  task automatic idle();
    logic [P*W_A-1:0] ra;
    logic [P*W_M-1:0] rr;
    for (int u = 0; u < P; u++) begin ra[u*W_A +: W_A] = W_A'($urandom); rr[u*W_M +: W_M] = W_M'($urandom); end
    valid_i <= 1'b0;
    first_i <= 1'($urandom); last_i <= 1'($urandom); mask_i <= 1'($urandom); slot_i <= IDX_W'($urandom);
    a_i <= ra; rold_i <= rr;
    step();
  endtask

  // one frame: golden trace, then every unit of every iteration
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
        shortint li[], ro[], qq[], f1[], f2[];
        byte idx[], sg[], par[];
        li = new[Z*dc]; ro = new[Z*dc]; qq = new[Z*dc];
        f1 = new[Z]; f2 = new[Z]; idx = new[Z]; sg = new[Z]; par = new[Z];
        if (gd_tr_layer(g, it, L, G_LI, li) != Z*dc || gd_tr_layer(g, it, L, G_ROLD, ro) != Z*dc ||
            gd_tr_layer(g, it, L, G_Q, qq) != Z*dc || gd_tr_cn(g, it, L, f1, f2, idx, sg) <= 0 ||
            gd_tr_par(g, it, L, par) != Z)
          $fatal(1, "trace read failed: %s it %0d L %0d", tag, it, L);
        for (int gs = 0; gs < D; gs++) run_unit(it, L, gs, dc, li, ro, qq, f1, f2, idx, sg, par);
      end
  endtask

  task automatic run_unit(int it, int L, int gs, int dc, shortint li[], shortint ro[], shortint qq[],
                          shortint f1[], shortint f2[], byte idx[], byte sg[], byte par[]);
    rexp_t r;
    r.f1 = new[P]; r.f2 = new[P]; r.idx = new[P]; r.sgn = new[P]; r.par = new[P];
    for (int u = 0; u < P; u++) begin
      int ck = gs + D * u;
      r.f1[u] = f1[ck]; r.f2[u] = f2[ck]; r.idx[u] = idx[ck]; r.sgn[u] = sg[ck]; r.par[u] = par[ck];
      n_ties += f1[ck] == f2[ck];
      n_par1 += par[ck];
    end
    n_units++;
    n_mask_units += it == 0;
    for (int j = 0; j < dc; j++) begin
      eexp_t e;
      logic [P*W_A-1:0] av;
      logic [P*W_M-1:0] rv;
      e.d = new[P]; e.ha = new[P]; e.q = new[P];
      for (int u = 0; u < P; u++) begin
        int ck = gs + D * u, a = li[ck*dc + j], ro_g = ro[ck*dc + j];
        if (it == 0 && ro_g != 0) $fatal(1, "golden R_old != 0 in iteration 1");
        av[u*W_A +: W_A] = W_A'(a);
        rv[u*W_M +: W_M] = (it == 0) ? W_M'($urandom) : W_M'(ro_g);
        e.d[u] = a - ro_g; e.ha[u] = a < 0; e.q[u] = qq[ck*dc + j];
        n_qsat += (qq[ck*dc + j] == MMAX || qq[ck*dc + j] == -MMAX);
      end
      while ($urandom_range(99) < gpct) idle();
      valid_i <= 1'b1;
      first_i <= j == 0;
      last_i  <= j == dc - 1;
      mask_i  <= it == 0;
      slot_i  <= IDX_W'(j);
      a_i     <= av;
      rold_i  <= rv;
      e.cyc = cyc + SPEC_LAT_D;
      exp_e.push_back(e);
      if (j == dc - 1) begin
        r.cyc = cyc + SPEC_LAT_RES;
        exp_r.push_back(r);
      end
      n_edges++;
      step();
    end
    case ($urandom_range(3))
      0: repeat ($urandom_range(1, 3)) idle();
      default: ;
    endcase
  endtask

  // ---- checker
  always @(negedge clk) begin
    if (rst_n) begin
      if (exp_e.size() > 0 && exp_e[0].cyc == cyc) begin
        automatic eexp_t e = exp_e.pop_front();
        if (dv_o !== 1'b1) c_dv.fail($sformatf("cycle %0d: dv_o=%b, expected 1", cyc, dv_o));
        else begin
          c_dv.pass();
          for (int u = 0; u < P; u++) begin
            automatic logic [W_QE-1:0] qe = q_o[u*W_QE +: W_QE];
            automatic int d = int'($signed(qe[W_A:0]));
            if ($isunknown(qe) || d != e.d[u] || int'(qe[W_A+1]) != e.ha[u])
              c_d.fail($sformatf("cycle %0d lane %0d: d=%0d ha=%b exp d=%0d ha=%0d", cyc, u, d, qe[W_A+1],
                                 e.d[u], e.ha[u]));
            else c_d.pass();
            if ($isunknown(qe) || sat(d, MMAX) != e.q[u])
              c_q.fail($sformatf("cycle %0d lane %0d: sat(d)=%0d golden Q=%0d", cyc, u, sat(d, MMAX), e.q[u]));
            else c_q.pass();
          end
        end
      end else begin
        if (dv_o !== 1'b0) c_dv.fail($sformatf("cycle %0d: dv_o=%b, expected 0", cyc, dv_o));
        else c_dv.pass();
      end
      if (exp_r.size() > 0 && exp_r[0].cyc == cyc) begin
        automatic rexp_t x = exp_r.pop_front();
        automatic bit pany = 1'b0;
        if (res_valid_o !== 1'b1) c_rv.fail($sformatf("cycle %0d: res_valid_o=%b, expected 1", cyc, res_valid_o));
        else begin
          c_rv.pass();
          for (int u = 0; u < P; u++) begin
            automatic int gf1 = res_f1_o[u*W_F +: W_F];
            automatic int gf2 = res_f2_o[u*W_F +: W_F];
            automatic int gi = res_idx_o[u*IDX_W +: IDX_W];
            if ($isunknown({res_f1_o[u*W_F +: W_F], res_f2_o[u*W_F +: W_F], res_idx_o[u*IDX_W +: IDX_W],
                            res_sgn_o[u]}) ||
                gf1 != x.f1[u] || gf2 != x.f2[u] || gi != x.idx[u] || int'(res_sgn_o[u]) != x.sgn[u])
              c_res.fail($sformatf("cycle %0d lane %0d: f1 %0d f2 %0d idx %0d sgn %b, exp %0d %0d %0d %0d", cyc, u,
                                   gf1, gf2, gi, res_sgn_o[u], x.f1[u], x.f2[u], x.idx[u], x.sgn[u]));
            else c_res.pass();
            if (res_par_o[u] !== 1'(x.par[u]))
              c_par.fail($sformatf("cycle %0d lane %0d: par %b exp %0d", cyc, u, res_par_o[u], x.par[u]));
            else c_par.pass();
            pany |= x.par[u] != 0;
            if (x.f1[u] == x.f2[u] && x.idx[u] != 0) n_tie_idx++;
          end
          if (par_any_o !== pany) c_pany.fail($sformatf("cycle %0d: par_any_o=%b exp %b", cyc, par_any_o, pany));
          else c_pany.pass();
        end
        h_f1 = res_f1_o; h_f2 = res_f2_o; h_idx = res_idx_o; h_sgn = res_sgn_o; h_par = res_par_o;
        have_held = 1'b1;
      end else begin
        if (res_valid_o !== 1'b0) c_rv.fail($sformatf("cycle %0d: res_valid_o=%b, expected 0", cyc, res_valid_o));
        else c_rv.pass();
        if (have_held) begin
          if ({res_f1_o, res_f2_o, res_idx_o, res_sgn_o, res_par_o} !== {h_f1, h_f2, h_idx, h_sgn, h_par})
            c_hold.fail($sformatf("cycle %0d: F changed without res_valid_o", cyc));
          else c_hold.pass();
        end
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
    $display("tb_cnu_array: code %s Z %0d P %0d D %0d format (%0d,%0d,%0d) NMS %0d/16 AUPD %0d seed %0d kind %0d nch %0d nrf %0d chseed %0d",
             CODE_NAME, Z, P, D, W_CH, W_M, W_A, NMS_NUM, AUPD, seed, kind, nch, nrf, chseed);
    if (D * P != Z) $fatal(1, "P=%0d does not divide Z=%0d", P, Z);
    g = fr_open(dir);
    if (dut.LAT_D !== SPEC_LAT_D || dut.LAT_RES !== SPEC_LAT_RES)
      c_lat.fail($sformatf("LAT_D=%0d LAT_RES=%0d, spec %0d %0d", dut.LAT_D, dut.LAT_RES, SPEC_LAT_D, SPEC_LAT_RES));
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
    repeat (6) idle();
    if (exp_e.size() != 0 || exp_r.size() != 0) c_dv.fail("expected outputs left at the end");
    $display("STATS frames=%0d iterations=%0d ok=%0d units=%0d edges=%0d masked_units=%0d lanes_tie(f1==f2)=%0d tie_with_idx!=0=%0d lanes_par1=%0d lane_Q_sat=%0d",
             n_frames, n_iters, n_ok, n_units, n_edges, n_mask_units, n_ties, n_tie_idx, n_par1, n_qsat);
    void'(tb_final_report('{c_dv, c_d, c_q, c_rv, c_res, c_par, c_pany, c_hold, c_lat, c_gold}));
    gd_close(g);
    $finish;
  endtask

  // channel / random frame config: ET-A 20 (60 %), ET-B 20 (25 %), none 1..6 (15 %), sometimes cap 3..8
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
