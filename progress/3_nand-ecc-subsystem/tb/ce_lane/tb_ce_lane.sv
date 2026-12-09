// tb_ce_lane: ce_lane (rtl/l1/ce_lane.sv, N4-12) against the golden grid region of a cell (gd_ch_q) and the count
// definition of numeric.md 3.2, docs/spec/ip5_arch.md 3.4, 6.
//
// Segments, each with one table loaded through the write port while the lane is empty:
//   golden  TLC channel from a list (page, grid points per boundary G, step -> npt 1 .. 63), T = gd_ch_T, state_of
//           from gd_ch_state(h, b, i << 30), ob = CH_OTHER_BITS. Cells: random bit and r1, u from a mix of uniform,
//           T[s][j] - 1 / T[s][j] / T[s][j] + 1 at a random j of the cell's state, 0 and 2^32 - 1. Expected q =
//           gd_ch_q(h, bit, r1, u). The first segment of every channel also runs the exhaustive edge set: every state
//           s, every j < npt, u in {T - 1, T, T + 1} (wrapping at the ends).
//   table   random non-decreasing tables (runs of equal words, runs of 0 and of 2^32 - 1), npt 0 .. 63, ob 0 .. 2,
//           random state_of; cells as above; expected q = #{ j < npt : u >= T[s][j] } with s from the definition.
// Input: in_v_i with probability +PV percent per cycle (data random while idle). Checks (negedge): q_v_o exactly
// LATENCY = 7 cycles after every input and never otherwise; q_o against the expected value.
// Watchdog: an input outstanding for 1,000 cycles without q_v_o ends the run (TB_TIMEOUT).
// Plusargs: +SEED +NSEG +NCELL (cells per segment) +PV.
`timescale 1ns / 1ps
module tb_ce_lane;
  import tb_util_pkg::*;
  import gdpi_pkg::*;

  localparam int LATENCY = 7;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic [5:0]  npt = '0;
  logic [1:0]  ob = '0;
  logic [23:0] sof = '0;
  logic        tw_en = 1'b0, in_v = 1'b0, bit_v = 1'b0;
  logic [2:0]  tw_s = '0;
  logic [5:0]  tw_j = '0;
  logic [31:0] tw_d = '0, r1 = '0, u = '0;
  logic        q_v;
  logic [5:0]  q;

  ce_lane dut (.clk, .rst_n, .cfg_npt_i (npt), .cfg_ob_i (ob), .cfg_sof_i (sof), .tw_en_i (tw_en), .tw_s_i (tw_s),
               .tw_j_i (tw_j), .tw_d_i (tw_d), .in_v_i (in_v), .bit_i (bit_v), .r1_i (r1), .u_i (u), .q_v_o (q_v),
               .q_o (q));

  tb_checker c_q = new("grid_region"), c_time = new("timing");
  longint cyc = 0;
  typedef struct { int q; longint t; string tag; } exp_t;
  exp_t exp_q[$];

  always @(negedge clk) if (rst_n) begin
    cyc++;
    if (q_v === 1'b1) begin
      if (exp_q.size() == 0) c_time.fail($sformatf("cycle %0d: q_v_o without an input", cyc));
      else begin
        automatic exp_t e = exp_q.pop_front();
        if (cyc - e.t == LATENCY) c_time.pass();
        else c_time.fail($sformatf("cycle %0d: q %0d cycles after the input, expected %0d", cyc, cyc - e.t, LATENCY));
        if (int'(q) === e.q) c_q.pass();
        else c_q.fail($sformatf("%s: q %0d, expected %0d", e.tag, q, e.q));
      end
    end else if (q_v !== 1'b0) c_time.fail($sformatf("cycle %0d: q_v_o = %b", cyc, q_v));
    else if (exp_q.size() != 0 && cyc - exp_q[0].t > 1000) begin
      c_time.fail($sformatf("TB_TIMEOUT cycle %0d: no q_v_o for the input of cycle %0d", cyc, exp_q[0].t));
      void'(tb_final_report('{c_q, c_time}));
      $finish;
    end
  end

  int          pv = 80;
  logic [31:0] tab [8][63];
  int          c_npt, c_ob;
  logic [23:0] c_sof;

  function automatic int st_of(bit b, logic [31:0] r);
    int i = (c_ob == 0) ? 0 : (c_ob == 1) ? int'(r[31]) : int'(r[31:30]);
    return int'(c_sof[3 * (4 * b + i) +: 3]);
  endfunction
  function automatic int qdef(bit b, logic [31:0] r, logic [31:0] uu);
    int s = st_of(b, r), n = 0;
    for (int j = 0; j < c_npt; j++) n += (uu >= tab[s][j]) ? 1 : 0;
    return n;
  endfunction

  task automatic send(bit b, logic [31:0] r, logic [31:0] uu, int e, string tag);
    exp_t x;
    while ($urandom_range(99) >= pv) begin
      @(posedge clk);
      in_v  <= 1'b0;
      bit_v <= 1'($urandom);
      r1    <= $urandom;
      u     <= $urandom;
    end
    @(posedge clk);
    in_v  <= 1'b1;
    bit_v <= b;
    r1    <= r;
    u     <= uu;
    x.q   = e;
    x.t   = cyc + 1;
    x.tag = $sformatf("%s bit %0d r1 %h u %h", tag, b, r, uu);
    exp_q.push_back(x);
  endtask

  // load the table (tab, c_npt, c_ob, c_sof) while the lane is empty
  task automatic load();
    @(posedge clk);
    in_v <= 1'b0;
    while (exp_q.size() != 0) @(posedge clk);
    for (int s = 0; s < 8; s++)
      for (int j = 0; j < 63; j++) begin
        @(posedge clk);
        tw_en <= 1'b1;
        tw_s  <= 3'(s);
        tw_j  <= 6'(j);
        tw_d  <= tab[s][j];
      end
    @(posedge clk);
    tw_en <= 1'b0;
    npt   <= 6'(c_npt);
    ob    <= 2'(c_ob);
    sof   <= c_sof;
  endtask

  // r1 whose state (under c_sof, c_ob) is s for bit b, or a random r1 if no index gives s
  function automatic logic [31:0] r1_for(bit b, int s);
    for (int i = 0; i < 4; i++) begin
      logic [31:0] r = {2'(i), 30'($urandom)};
      if (st_of(b, r) == s) return r;
    end
    return $urandom;
  endfunction

  function automatic logic [31:0] u_pick(int s);
    int k = $urandom_range(9), j = (c_npt > 0) ? $urandom_range(c_npt - 1) : 0;
    case (k)
      0: return 32'h0;
      1: return 32'hFFFF_FFFF;
      2, 3: return tab[s][j] - 32'd1;
      4, 5: return tab[s][j];
      6: return tab[s][j] + 32'd1;
      default: return $urandom;
    endcase
  endfunction

  initial begin
    automatic int nseg = 40, ncell = 2000, seed;
    automatic string tlc = "../../data/params/tlc_cui2021.txt";
    // golden channel list: page, G, step, alpha
    automatic int  cpg[6] = '{2, 1, 0, 0, 2, 1};
    automatic int  cg[6]  = '{15, 15, 15, 63, 7, 31};
    automatic real cst[6] = '{2.0, 2.0, 2.0, 0.25, 1.0, 1.0};
    automatic real cal[6] = '{3.0, 2.6, 3.4, 3.0, 2.8, 3.2};
    chandle ch[6];
    bit     done_edge[6];
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("NSEG=%d", nseg));
    void'($value$plusargs("NCELL=%d", ncell));
    void'($value$plusargs("PV=%d", pv));
    $display("tb_ce_lane: LATENCY %0d seed %0d nseg %0d ncell %0d pv %0d", LATENCY, seed, nseg, ncell, pv);
    foreach (ch[i]) begin
      ch[i] = gd_ch_open(tlc, 30, 3000, cal[i], cpg[i], cg[i], cst[i], 1, 1, 6, 3.0, 15);
      if (ch[i] == null) $fatal(1, "TB_GOLDEN gd_ch_open page %0d G %0d", cpg[i], cg[i]);
      done_edge[i] = 0;
      $display("channel %0d: page %0d G %0d step %.2f alpha %.1f: npt %0d states %0d other bits %0d", i, cpg[i], cg[i],
               cst[i], cal[i], gd_ch_info(ch[i], CH_NPT), gd_ch_info(ch[i], CH_NSTATE), gd_ch_info(ch[i], CH_OTHER_BITS));
    end
    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    for (int sg = 0; sg < nseg; sg++) begin
      automatic bit gold = (sg % 2 == 0);
      automatic int ci = (sg / 2) % 6;
      if (gold) begin
        c_npt = gd_ch_info(ch[ci], CH_NPT);
        c_ob  = gd_ch_info(ch[ci], CH_OTHER_BITS);
        for (int b = 0; b < 2; b++)
          for (int i = 0; i < 4; i++) c_sof[3 * (4 * b + i) +: 3] = 3'(gd_ch_state(ch[ci], b, 32'(i) << 30));
        for (int s = 0; s < 8; s++)
          for (int j = 0; j < 63; j++) tab[s][j] = (j < c_npt) ? gd_ch_T(ch[ci], s, j) : $urandom;
      end else begin
        // random non-decreasing table: steps of 0 (ties), small, or large, saturating at 2^32 - 1; some start at 0
        c_npt = (sg % 8 == 1) ? 63 : (sg % 8 == 3) ? 0 : $urandom_range(63);
        c_ob  = $urandom_range(2);
        c_sof = 24'($urandom);
        for (int s = 0; s < 8; s++) begin
          automatic longint v = ($urandom_range(3) == 0) ? 0 : $urandom_range(32'h0100_0000);
          for (int j = 0; j < 63; j++) begin
            automatic int k = $urandom_range(5);
            v += (k == 0) ? 0 : (k == 1) ? $urandom_range(3) : (k < 4) ? $urandom_range(32'h0800_0000) : $urandom;
            if (v > 64'hFFFF_FFFF) v = 64'hFFFF_FFFF;
            tab[s][j] = 32'(v);
          end
        end
      end
      load();
      if (gold && !done_edge[ci]) begin
        for (int s = 0; s < 8; s++)
          for (int j = 0; j < c_npt; j++)
            for (int d = -1; d <= 1; d++) begin
              automatic bit b = 1'($urandom);
              automatic logic [31:0] r = r1_for(b, s), uu = tab[s][j] + 32'(d);
              if (st_of(b, r) != s) begin b = !b; r = r1_for(b, s); end
              send(b, r, uu, gd_ch_q(ch[ci], b, r, uu), $sformatf("edge ch %0d s %0d j %0d d %0d", ci, s, j, d));
            end
        done_edge[ci] = 1;
      end
      for (int c = 0; c < ncell; c++) begin
        automatic bit b = 1'($urandom);
        automatic logic [31:0] r = $urandom, uu;
        uu = u_pick(st_of(b, r));
        if (gold) send(b, r, uu, gd_ch_q(ch[ci], b, r, uu), $sformatf("ch %0d", ci));
        else send(b, r, uu, qdef(b, r, uu), $sformatf("table seg %0d npt %0d ob %0d", sg, c_npt, c_ob));
      end
    end
    @(posedge clk);
    in_v <= 1'b0;
    repeat (LATENCY + 3) @(posedge clk);
    $display("STATS cells %0d (golden and table), cycles %0d", c_q.n_checks, cyc);
    if (exp_q.size() == 0) c_time.pass(); else c_time.fail("inputs without output at the end");
    void'(tb_final_report('{c_q, c_time}));
    foreach (ch[i]) gd_ch_close(ch[i]);
    $finish;
  end
endmodule
