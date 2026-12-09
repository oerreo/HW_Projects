// tb_ce_state: ce_state (rtl/l0/ce_state.sv, N4-12, combinational) against the golden state of a cell (gd_ch_state)
// and the definition of numeric.md 3.2, docs/spec/ip5_arch.md 3.2, 6.
//
// golden   TLC channels (pages 0, 1, 2; gd_ch_open): state_of read back from gd_ch_state(h, b, i << 30), ob =
//          CH_OTHER_BITS; +NGOLD random r1 per channel and bit plus every (bit, r1[31:30]) with random low bits;
//          expected s = gd_ch_state(h, bit, r1).
// table    +NTAB random state_of tables, ob 0, 1, 2, 3 (3 = reserved, defined to act as 2), every (bit, r1[31:30])
//          with random low bits: expected s = state_of[bit][ob ? r1 >> (32 - ob) : 0] (definition).
// Inputs change at posedge, outputs are checked at negedge. Watchdog: the run ends with TB_TIMEOUT after 10^7 cycles.
// Plusargs: +SEED +NGOLD +NTAB.
`timescale 1ns / 1ps
module tb_ce_state;
  import tb_util_pkg::*;
  import gdpi_pkg::*;

  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic        bit_v = 1'b0;
  logic [31:0] r1 = '0;
  logic [1:0]  ob = '0;
  logic [23:0] sof = '0;
  logic [2:0]  s;

  ce_state dut (.bit_i (bit_v), .r1_top_i (r1[31:30]), .ob_i (ob), .sof_i (sof), .s_o (s));

  tb_checker c_gold = new("golden_state"), c_def = new("definition");
  longint cyc = 0;

  always @(posedge clk) begin
    cyc++;
    if (cyc > 64'd10_000_000) begin
      c_def.fail("TB_TIMEOUT: run did not end within 10^7 cycles");
      void'(tb_final_report('{c_gold, c_def}));
      $finish;
    end
  end

  function automatic int defs(logic [23:0] t, int o, bit b, logic [31:0] r);
    int i = (o == 0) ? 0 : (o == 1) ? int'(r[31]) : int'(r[31:30]);
    return int'(t[3 * (4 * b + i) +: 3]);
  endfunction

  task automatic apply(bit b, logic [31:0] r, int o, logic [23:0] t, int exp, tb_checker c, string tag);
    @(posedge clk);
    bit_v <= b;
    r1    <= r;
    ob    <= 2'(o);
    sof   <= t;
    @(negedge clk);
    if (int'(s) === exp) c.pass();
    else c.fail($sformatf("%s: bit %0d r1 %h ob %0d sof %h: s %0d, expected %0d", tag, b, r, o, t, s, exp));
  endtask

  initial begin
    automatic int ngold = 2000, ntab = 2000, seed;
    automatic string tlc = "../../data/params/tlc_cui2021.txt";
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("NGOLD=%d", ngold));
    void'($value$plusargs("NTAB=%d", ntab));
    $display("tb_ce_state: seed %0d ngold %0d ntab %0d", seed, ngold, ntab);
    for (int pg = 0; pg < 3; pg++) begin
      automatic chandle h = gd_ch_open(tlc, 30, 3000, 3.0, pg, 15, 2.0, 1, 1, 6, 3.0, 15);
      automatic logic [23:0] t = '0;
      automatic int o;
      if (h == null) $fatal(1, "TB_GOLDEN gd_ch_open page %0d", pg);
      o = gd_ch_info(h, CH_OTHER_BITS);
      for (int b = 0; b < 2; b++)
        for (int i = 0; i < 4; i++) t[3 * (4 * b + i) +: 3] = 3'(gd_ch_state(h, b, 32'(i) << 30));
      $display("channel page %0d: other bits %0d, state_of %h", pg, o, t);
      for (int b = 0; b < 2; b++)
        for (int i = 0; i < 4; i++) begin
          automatic logic [31:0] r = {2'(i), 30'($urandom)};
          apply(b, r, o, t, gd_ch_state(h, b, r), c_gold, $sformatf("page %0d", pg));
        end
      for (int k = 0; k < ngold; k++) begin
        automatic logic [31:0] r = $urandom;
        automatic bit b = 1'($urandom);
        apply(b, r, o, t, gd_ch_state(h, b, r), c_gold, $sformatf("page %0d", pg));
      end
      gd_ch_close(h);
    end
    for (int k = 0; k < ntab; k++) begin
      automatic logic [23:0] t = 24'($urandom);
      automatic int o = k % 4;
      for (int b = 0; b < 2; b++)
        for (int i = 0; i < 4; i++) begin
          automatic logic [31:0] r = {2'(i), 30'($urandom)};
          apply(b, r, o, t, defs(t, o, b, r), c_def, "table");
        end
    end
    $display("STATS cells golden %0d definition %0d, cycles %0d", c_gold.n_checks, c_def.n_checks, cyc);
    void'(tb_final_report('{c_gold, c_def}));
    $finish;
  end
endmodule
