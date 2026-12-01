// tb_cnu_lane: cnu_lane (rtl/l0/cnu_lane.sv) against the golden g_cnu (tb/dpi gd_cnu), N4-2.
// A unit (one check) of dc edges is fed one edge per cycle with slot_i = position 0..dc-1 (the core's read
// slot), so the golden idx (position of min1 in input order) is compared exactly. The golden context is the
// QC table of the code package in the file list (ldpc_code_pkg::CODE_NAME) configured with
// (wc, wm, wa) = (min(W_M - 1, 8), W_M, W_A), NMS NMS_NUM/16; DC_MAX of that package bounds dc.
// Modes (+MODE, bit mask, default 1|4):
//   1 EX1  one edge step exhaustive: every a in [-AMAX, AMAX] x every R_old in [-MMAX, MMAX] as the last edge of
//          a unit after a random prefix of 0..3 edges (prefix biased to ties with the target's |Q|), +K units
//          per pair; plus every a with mask_i = 1 and a random R_old
//   2 EX2  two edge units exhaustive: every (a1, R1) x (a2, R2) in the ranges above (small formats only)
//   4 RND  directed units (dc 1, 2, 3, DC_MAX: all zero, all masked, all saturated, ties at |Q| = 0, 1, MMAX - 1 with
//          equal / alternating signs), then +NRAND random units, dc 1..DC_MAX, kinds: uniform, all saturated, ties (several edges at the min |Q|,
//          incl. min1 = min2), Q = 0, all Q of one sign, alternating sign, iteration 1 (mask), extremes, R_old over
//          the whole W_M range, per-edge random mask
// Timing: valid_i gaps inside units (+GPCT percent per edge) and 0..3 idle cycles between units (often 0: back to
// back); while valid_i = 0 every other input is random (first/last/mask must be ignored).
// Checks (negedge): dv_o exactly LAT_D = 1 cycle after each edge, d_o = a - R_old (mask: R_old = 0), ha_o = a < 0,
// sat(d_o, MMAX) = golden Q; res_valid_o exactly LAT_RES = 2 cycles after each last edge and never otherwise,
// {f1, f2, idx, sgn, par} = golden, F held between pulses; LAT_D / LAT_RES localparams = spec (1, 2).
// Plusargs: +SEED, +MODE, +K (default 2), +NRAND (default 100000), +GPCT (default 10), +CODE_DIR.
`timescale 1ns / 1ps
module tb_cnu_lane #(
  parameter int W_A     = 8,
  parameter int W_M     = 7,
  parameter int IDX_W   = 6,
  parameter int NMS_NUM = 12
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::DC_MAX;

  localparam int AMAX = 2 ** (W_A - 1) - 1;
  localparam int MMAX = 2 ** (W_M - 1) - 1;
  localparam int FMAX = (MMAX * NMS_NUM) / 16;
  localparam int SPEC_LAT_D = 1, SPEC_LAT_RES = 2;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic                  valid_i = 1'b0, first_i = 1'b0, last_i = 1'b0, mask_i = 1'b0;
  logic signed [W_A-1:0] a_i = '0;
  logic signed [W_M-1:0] rold_i = '0;
  logic [IDX_W-1:0]      slot_i = '0;
  logic                  dv_o, ha_o, res_valid_o, sgn_o, par_o;
  logic signed [W_A:0]   d_o;
  logic [W_M-2:0]        f1_o, f2_o;
  logic [IDX_W-1:0]      idx_o;

  cnu_lane #(.W_A(W_A), .W_M(W_M), .IDX_W(IDX_W), .NMS_NUM(NMS_NUM)) dut (
    .clk, .rst_n, .valid_i, .first_i, .last_i, .mask_i, .a_i, .rold_i, .slot_i,
    .dv_o, .d_o, .ha_o, .res_valid_o, .f1_o, .f2_o, .idx_o, .sgn_o, .par_o);

  tb_checker c_dv = new("edge_valid"), c_d = new("edge_d"), c_q = new("edge_q"), c_rv = new("res_valid"),
             c_res = new("result"), c_hold = new("result_hold"), c_lat = new("spec_lat_corr");

  typedef struct { int d; int ha; int q; } edge_exp_t;
  typedef struct { int f1; int f2; int idx; int sgn; int par; } res_t;
  longint unsigned cyc = 0;
  edge_exp_t exp_e [longint unsigned];
  res_t      exp_r [longint unsigned];
  res_t      held;
  bit        have_held = 1'b0;

  chandle g;
  int gpct = 10;
  longint n_units = 0, n_edges = 0, n_tie = 0, n_allsat = 0, n_q0 = 0, n_satedge = 0, n_mask = 0, n_f1eqf2 = 0;
  longint n_idx_nz = 0;

  task automatic step();
    @(posedge clk);
    cyc++;
  endtask

  function automatic int sat(int x, int m);
    return x > m ? m : (x < -m ? -m : x);
  endfunction

  // idle cycle: valid_i = 0, every other input random
  task automatic idle();
    valid_i <= 1'b0;
    first_i <= 1'($urandom); last_i <= 1'($urandom); mask_i <= 1'($urandom);
    a_i     <= W_A'($urandom); rold_i <= W_M'($urandom); slot_i <= IDX_W'($urandom);
    step();
  endtask

  // run one unit through the golden and the DUT
  task automatic run_unit(int dc, int a[], int r[], bit m[]);
    shortint ga[], gr[], gq[];
    int st[];
    int mn = MMAX + 1, nmin = 0, nsat = 0;
    ga = new[dc]; gr = new[dc]; gq = new[dc]; st = new[5];
    for (int j = 0; j < dc; j++) begin
      ga[j] = shortint'(a[j]);
      gr[j] = m[j] ? shortint'(0) : shortint'(r[j]);
    end
    if (gd_cnu(g, dc, ga, gr, gq, st) != 0) $fatal(1, "DPI gd_cnu failed (dc %0d)", dc);
    // statistics
    for (int j = 0; j < dc; j++) begin
      int mg = gq[j] < 0 ? -gq[j] : gq[j];
      if (mg < mn) begin mn = mg; nmin = 1; end else if (mg == mn) nmin++;
      nsat += mg == MMAX;
      n_q0 += gq[j] == 0;
      n_mask += m[j];
    end
    n_units++; n_edges += dc; n_satedge += nsat;
    n_tie += nmin >= 2; n_allsat += nsat == dc; n_f1eqf2 += st[0] == st[1]; n_idx_nz += st[2] != 0;
    // drive
    for (int j = 0; j < dc; j++) begin
      while ($urandom_range(99) < gpct) idle();
      valid_i <= 1'b1;
      first_i <= j == 0;
      last_i  <= j == dc - 1;
      mask_i  <= m[j];
      a_i     <= W_A'(a[j]);
      rold_i  <= W_M'(r[j]);
      slot_i  <= IDX_W'(j);
      exp_e[cyc + SPEC_LAT_D] = '{d: a[j] - (m[j] ? 0 : r[j]), ha: a[j] < 0, q: gq[j]};
      if (j == dc - 1) exp_r[cyc + SPEC_LAT_RES] = '{f1: st[0], f2: st[1], idx: st[2], sgn: st[3], par: st[4]};
      step();
    end
  endtask

  // ---- checker
  always @(negedge clk) begin
    if (rst_n) begin
      if (exp_e.exists(cyc)) begin
        automatic edge_exp_t e = exp_e[cyc];
        if (dv_o !== 1'b1) c_dv.fail($sformatf("cycle %0d: dv_o=%b, expected 1", cyc, dv_o));
        else begin
          c_dv.pass();
          if ($isunknown({d_o, ha_o}) || int'(d_o) != e.d || int'(ha_o) != e.ha)
            c_d.fail($sformatf("cycle %0d: d_o=%0d ha_o=%b exp d=%0d ha=%0d", cyc, d_o, ha_o, e.d, e.ha));
          else c_d.pass();
          if ($isunknown(d_o) || sat(int'(d_o), MMAX) != e.q)
            c_q.fail($sformatf("cycle %0d: sat(d_o)=%0d golden Q=%0d", cyc, sat(int'(d_o), MMAX), e.q));
          else c_q.pass();
        end
        exp_e.delete(cyc);
      end else begin
        if (dv_o !== 1'b0) c_dv.fail($sformatf("cycle %0d: dv_o=%b, expected 0", cyc, dv_o));
        else c_dv.pass();
      end
      if (exp_r.exists(cyc)) begin
        automatic res_t x = exp_r[cyc];
        if (res_valid_o !== 1'b1) c_rv.fail($sformatf("cycle %0d: res_valid_o=%b, expected 1", cyc, res_valid_o));
        else begin
          c_rv.pass();
          if ($isunknown({f1_o, f2_o, idx_o, sgn_o, par_o}) || int'(f1_o) != x.f1 || int'(f2_o) != x.f2 ||
              int'(idx_o) != x.idx || int'(sgn_o) != x.sgn || int'(par_o) != x.par)
            c_res.fail($sformatf("cycle %0d: f1 %0d f2 %0d idx %0d sgn %b par %b, exp %0d %0d %0d %0d %0d", cyc,
                                 f1_o, f2_o, idx_o, sgn_o, par_o, x.f1, x.f2, x.idx, x.sgn, x.par));
          else c_res.pass();
        end
        held = x;
        have_held = 1'b1;
        exp_r.delete(cyc);
      end else begin
        if (res_valid_o !== 1'b0) c_rv.fail($sformatf("cycle %0d: res_valid_o=%b, expected 0", cyc, res_valid_o));
        else c_rv.pass();
        if (have_held) begin
          if (int'(f1_o) != held.f1 || int'(f2_o) != held.f2 || int'(idx_o) != held.idx ||
              int'(sgn_o) != held.sgn || int'(par_o) != held.par)
            c_hold.fail($sformatf("cycle %0d: F changed between res_valid pulses", cyc));
          else c_hold.pass();
        end
      end
    end else if (dv_o !== 1'b0 || res_valid_o !== 1'b0)
      c_dv.fail($sformatf("dv_o=%b res_valid_o=%b during reset", dv_o, res_valid_o));
  end

  // ---- random values
  function automatic int rnd(int lo, int hi);
    return lo + int'($urandom_range(hi - lo));
  endfunction
  // a and R_old with |sat(a - r)| = t and sign s (s: 0 positive, 1 negative), a in range
  function automatic void pick_q(int t, bit s, output int a, output int r);
    int tries = 0;
    do begin
      r = rnd(-FMAX, FMAX);
      a = r + (s ? -t : t);
      tries++;
    end while ((a > AMAX || a < -AMAX) && tries < 50);
    if (a > AMAX || a < -AMAX) begin r = 0; a = s ? -t : t; end
  endfunction

  task automatic rnd_unit();
    int dc, kind, a[], r[], t;
    bit m[];
    int u = $urandom_range(9);
    dc = (u < 3) ? DC_MAX : (u < 5) ? rnd(1, 4) : rnd(1, DC_MAX);
    a = new[dc]; r = new[dc]; m = new[dc];
    kind = $urandom_range(9);
    t = rnd(0, MMAX);
    for (int j = 0; j < dc; j++) begin
      m[j] = 1'b0;
      case (kind)
        0: begin a[j] = rnd(-AMAX, AMAX); r[j] = rnd(-FMAX, FMAX); end
        1: begin  // all saturated: |a - r| > MMAX where possible
          bit s = $urandom_range(1);
          r[j] = s ? rnd(0, FMAX) : rnd(-FMAX, 0);
          a[j] = s ? rnd(-AMAX, -AMAX / 2) : rnd(AMAX / 2, AMAX);
          if ((a[j] - r[j] <= MMAX) && (a[j] - r[j] >= -MMAX)) a[j] = s ? -AMAX : AMAX;
        end
        2: begin  // ties at |Q| = t (several edges), others above
          if ($urandom_range(2) != 0) pick_q(t, $urandom_range(1), a[j], r[j]);
          else pick_q(rnd(t, MMAX), $urandom_range(1), a[j], r[j]);
        end
        3: begin  // Q = 0 on some edges
          r[j] = rnd(-FMAX, FMAX);
          a[j] = $urandom_range(1) ? r[j] : rnd(-AMAX, AMAX);
        end
        4: begin  // all Q of one sign (unit-wide sign from t parity), a sign random
          pick_q(rnd(1, MMAX), t % 2, a[j], r[j]);
        end
        5: pick_q(rnd(0, MMAX), j % 2, a[j], r[j]);  // alternating sign
        6: begin m[j] = 1'b1; a[j] = rnd(-AMAX, AMAX); r[j] = rnd(-MMAX, MMAX); end  // iteration 1: mask
        7: begin  // extremes
          int av[5] = '{AMAX, -AMAX, 0, 1, -1};
          int rv[7] = '{FMAX, -FMAX, 0, 1, -1, MMAX, -MMAX};
          a[j] = av[$urandom_range(4)]; r[j] = rv[$urandom_range(6)];
        end
        8: begin a[j] = rnd(-AMAX, AMAX); r[j] = rnd(-MMAX, MMAX); end  // R_old over the whole W_M range
        default: begin a[j] = rnd(-AMAX, AMAX); r[j] = rnd(-FMAX, FMAX); m[j] = $urandom_range(1); end
      endcase
    end
    run_unit(dc, a, r, m);
  endtask

  task automatic gap_between();
    int u = $urandom_range(9);
    if (u >= 6) repeat (rnd(1, 3)) idle();
  endtask

  task automatic main();
    int unsigned seed;
    int mode = 5, k = 2, nrand = 100000;
    string dir = "../../model/code";
    longint n_ex1 = 0, n_ex2 = 0;
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("MODE=%d", mode));
    void'($value$plusargs("K=%d", k));
    void'($value$plusargs("NRAND=%d", nrand));
    void'($value$plusargs("GPCT=%d", gpct));
    void'($value$plusargs("CODE_DIR=%s", dir));
    $display("tb_cnu_lane: W_A=%0d W_M=%0d IDX_W=%0d NMS_NUM=%0d code %s DC_MAX=%0d seed=%0d MODE=%0d K=%0d NRAND=%0d GPCT=%0d",
             W_A, W_M, IDX_W, NMS_NUM, CODE_NAME, DC_MAX, seed, mode, k, nrand, gpct);
    if ((1 << IDX_W) < DC_MAX) $fatal(1, "TB_CFG IDX_W=%0d too small for DC_MAX=%0d", IDX_W, DC_MAX);
    g = gd_open($sformatf("%s/qc_%s.txt", dir, CODE_NAME));
    if (g == null) $fatal(1, "DPI_OPEN cannot open the table of %s", CODE_NAME);
    if (gd_cfg(g, (W_M - 1 > 8) ? 8 : W_M - 1, W_M, W_A, DF_NMS, NMS_NUM, 20, DF_ET_A, DF_AUPD_EXACT) != 0)
      $fatal(1, "DPI gd_cfg rejected the format");
    if (dut.LAT_D !== SPEC_LAT_D || dut.LAT_RES !== SPEC_LAT_RES)
      c_lat.fail($sformatf("LAT_D=%0d LAT_RES=%0d, spec %0d %0d", dut.LAT_D, dut.LAT_RES, SPEC_LAT_D, SPEC_LAT_RES));
    else c_lat.pass();
    for (int mm = 0; mm <= MMAX; mm++)
      if (gd_corr(g, mm) != (mm * NMS_NUM) / 16) c_lat.fail($sformatf("golden f(%0d) != spec", mm));
      else c_lat.pass();

    repeat (3) idle();
    rst_n <= 1'b1;
    idle();

    if (mode & 1) begin
      for (int av = -AMAX; av <= AMAX; av++) begin
        for (int rv = -MMAX; rv <= MMAX; rv++)
          for (int kk = 0; kk < k; kk++) begin
            int np = $urandom_range(3), a[], r[], t;
            bit m[];
            a = new[np + 1]; r = new[np + 1]; m = new[np + 1];
            t = sat(av - rv, MMAX); t = t < 0 ? -t : t;
            for (int j = 0; j < np; j++) begin
              m[j] = 1'b0;
              case ($urandom_range(3))
                0: pick_q(t, $urandom_range(1), a[j], r[j]);                       // tie with the target
                1: pick_q(t == MMAX ? t : t + 1, $urandom_range(1), a[j], r[j]);   // just above
                2: pick_q(t == 0 ? 0 : t - 1, $urandom_range(1), a[j], r[j]);      // just below
                default: begin a[j] = rnd(-AMAX, AMAX); r[j] = rnd(-FMAX, FMAX); end
              endcase
            end
            a[np] = av; r[np] = rv; m[np] = 1'b0;
            run_unit(np + 1, a, r, m);
            n_ex1++;
            gap_between();
          end
        begin  // masked target
          int np = $urandom_range(3), a[], r[];
          bit m[];
          a = new[np + 1]; r = new[np + 1]; m = new[np + 1];
          for (int j = 0; j <= np; j++) begin a[j] = rnd(-AMAX, AMAX); r[j] = rnd(-MMAX, MMAX); m[j] = 1'b1; end
          a[np] = av;
          run_unit(np + 1, a, r, m);
          n_ex1++;
        end
      end
    end
    if (mode & 2) begin
      int a[] = new[2], r[] = new[2];
      bit m[] = new[2];
      m[0] = 1'b0; m[1] = 1'b0;
      for (int a1 = -AMAX; a1 <= AMAX; a1++)
        for (int r1 = -MMAX; r1 <= MMAX; r1++)
          for (int a2 = -AMAX; a2 <= AMAX; a2++)
            for (int r2 = -MMAX; r2 <= MMAX; r2++) begin
              a[0] = a1; r[0] = r1; a[1] = a2; r[1] = r2;
              run_unit(2, a, r, m);
              n_ex2++;
              if ($urandom_range(15) == 0) idle();
            end
    end
    if (mode & 4) begin
      // directed units for dc 1, 2, 3, DC_MAX: all zero, all masked zero, all +MMAX / -MMAX saturated, all ties at
      // |Q| = t with alternating / equal signs (t = 0, 1, MMAX - 1), all a = AMAX with R = -FMAX
      int dcs[4] = '{1, 2, 3, DC_MAX};
      foreach (dcs[di]) begin
        int dc = dcs[di], a[], r[];
        bit m[];
        a = new[dc]; r = new[dc]; m = new[dc];
        for (int pat = 0; pat < 11; pat++) begin
          for (int j = 0; j < dc; j++) begin
            m[j] = pat == 1;
            case (pat)
              0, 1: begin a[j] = 0; r[j] = 0; end
              2: begin a[j] = AMAX; r[j] = -FMAX; end
              3: begin a[j] = -AMAX; r[j] = FMAX; end
              4: begin a[j] = (j % 2) ? -1 : 1; r[j] = 0; end
              5: begin a[j] = 1; r[j] = 0; end
              6: begin a[j] = (j % 2) ? -(MMAX - 1) : MMAX - 1; r[j] = 0; end
              7: begin a[j] = -(MMAX - 1); r[j] = 0; end
              8: begin a[j] = MMAX; r[j] = 0; end
              9: begin a[j] = 0; r[j] = (j % 2) ? FMAX : -FMAX; end
              default: begin a[j] = AMAX; r[j] = -FMAX; m[j] = j % 2; end
            endcase
          end
          run_unit(dc, a, r, m);
          if (pat % 3 == 0) idle();
        end
      end
      for (int u = 0; u < nrand; u++) begin
        rnd_unit();
        gap_between();
      end
    end

    repeat (5) idle();
    if (exp_e.num() != 0 || exp_r.num() != 0) c_dv.fail("expected outputs never checked");
    $display("tb_cnu_lane: units %0d (EX1 %0d, EX2 %0d, random %0d), edges %0d", n_units, n_ex1, n_ex2,
             (mode & 4) ? nrand : 0, n_edges);
    $display("tb_cnu_lane: units with a tie at min |Q| %0d, all saturated %0d, f1 = f2 %0d, idx != 0 %0d; edges with Q = 0 %0d, |Q| = MMAX %0d, masked %0d",
             n_tie, n_allsat, n_f1eqf2, n_idx_nz, n_q0, n_satedge, n_mask);
    void'(tb_final_report('{c_dv, c_d, c_q, c_rv, c_res, c_hold, c_lat}));
    gd_close(g);
    $finish;
  endtask

  initial main();
endmodule
