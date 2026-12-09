// tb_ce_tmem: ce_tmem (rtl/l0/ce_tmem.sv, N4-12) against a TB model of T[s][j], docs/spec/ip5_arch.md 3.3, 6.
//
// The table is first written completely (every s < NS, j < 63, random words), then for +NCYC cycles: random writes
// (probability +PW percent, random s < NS and j < 63) and on each of the 6 read ports a random read (probability +PR
// percent) of a random state and m. Expected read data (next cycle, port k): the model word T[s][j] with
// j = m * 2^(6-k) + 2^(5-k) - 1 as it was before a write in the same cycle (read-first); without a read the port keeps
// its last word. Every port and every word of every memory is read many times.
// +BADW=n: n writes outside the table (j = 63 or s >= NS, alternating; s >= NS only if NS < 8) must not change any
// word; each raises one CE_TW assertion (expected count in the cfg).
// Inputs change at posedge, outputs are checked at negedge. Watchdog: TB_TIMEOUT after 10^7 cycles.
// Plusargs: +SEED +NCYC +PW +PR +BADW.
`timescale 1ns / 1ps
module tb_ce_tmem #(
  parameter int NS = 8
);
  import tb_util_pkg::*;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic         we = 1'b0;
  logic [2:0]   ws = '0;
  logic [5:0]   wj = '0;
  logic [31:0]  wd = '0;
  logic [5:0]   re = '0;
  logic [17:0]  rs = '0;
  logic [35:0]  rm = '0;
  logic [191:0] rd;

  ce_tmem #(.NS(NS)) dut (.clk, .rst_n, .we_i (we), .ws_i (ws), .wj_i (wj), .wd_i (wd), .re_i (re), .rs_i (rs),
                          .rm_i (rm), .rd_o (rd));

  tb_checker c_rd = new("read_data");
  longint cyc = 0;
  logic [31:0] T [8][64];
  logic [31:0] exp_rd [6];
  bit          exp_v [6];
  logic [31:0] chk_rd [6];
  bit          chk_v [6];

  always @(posedge clk) begin
    cyc++;
    if (cyc > 64'd10_000_000) begin
      c_rd.fail("TB_TIMEOUT: run did not end within 10^7 cycles");
      void'(tb_final_report('{c_rd}));
      $finish;
    end
  end

  // one cycle: optional write (s, j, d), reads per port; expected values from the model before the write
  task automatic cyc1(bit w, int s, int j, logic [31:0] d, logic [5:0] r, int rsv[6], int rmv[6]);
    @(posedge clk);
    we <= w;
    ws <= 3'(s);
    wj <= 6'(j);
    wd <= d;
    re <= r;
    for (int k = 0; k < 6; k++) begin
      rs[3 * k +: 3] <= 3'(rsv[k]);
      rm[6 * k +: 6] <= 6'(rmv[k]);
      if (r[k]) begin
        exp_rd[k] = T[rsv[k]][rmv[k] * (1 << (6 - k)) + (1 << (5 - k)) - 1];
        exp_v[k]  = 1;
      end
    end
    if (w && s < NS && j < 63) T[s][j] = d;
    // the DUT samples these inputs at the next posedge, so this negedge still shows the result of the previous call
    @(negedge clk);
    for (int k = 0; k < 6; k++) begin
      if (chk_v[k]) begin
        if (rd[32 * k +: 32] === chk_rd[k]) c_rd.pass();
        else c_rd.fail($sformatf("cycle %0d port %0d: %h, expected %h", cyc, k, rd[32 * k +: 32], chk_rd[k]));
      end
      chk_rd[k] = exp_rd[k];
      chk_v[k]  = exp_v[k];
    end
  endtask

  initial begin
    automatic int ncyc = 20000, pw = 30, pr = 70, badw = 0, seed;
    int rsv[6], rmv[6];
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("NCYC=%d", ncyc));
    void'($value$plusargs("PW=%d", pw));
    void'($value$plusargs("PR=%d", pr));
    void'($value$plusargs("BADW=%d", badw));
    $display("tb_ce_tmem: NS %0d seed %0d ncyc %0d pw %0d pr %0d badw %0d", NS, seed, ncyc, pw, pr, badw);
    foreach (exp_v[k]) begin exp_v[k] = 0; chk_v[k] = 0; end
    foreach (rsv[k]) begin rsv[k] = 0; rmv[k] = 0; end
    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    for (int s = 0; s < NS; s++)
      for (int j = 0; j < 63; j++) cyc1(1, s, j, $urandom, '0, rsv, rmv);
    // every word of every memory once, in order
    for (int s = 0; s < NS; s++)
      for (int m = 0; m < 32; m++) begin
        for (int k = 0; k < 6; k++) begin rsv[k] = s; rmv[k] = m % (1 << k); end
        cyc1(0, 0, 0, '0, 6'b111111, rsv, rmv);
      end
    for (int c = 0; c < ncyc; c++) begin
      automatic logic [5:0] r;
      for (int k = 0; k < 6; k++) begin
        r[k] = $urandom_range(99) < pr;
        rsv[k] = $urandom_range(NS - 1);
        rmv[k] = $urandom_range((1 << k) - 1);
      end
      // writes aim at words being read in a quarter of the cases (read-first)
      if ($urandom_range(99) < pw) begin
        automatic int k = $urandom_range(5), s, j;
        if ($urandom_range(3) == 0) begin
          s = rsv[k];
          j = rmv[k] * (1 << (6 - k)) + (1 << (5 - k)) - 1;
        end else begin
          s = $urandom_range(NS - 1);
          j = $urandom_range(62);
        end
        cyc1(1, s, j, $urandom, r, rsv, rmv);
      end else cyc1(0, 0, 0, '0, r, rsv, rmv);
    end
    for (int b = 0; b < badw; b++) begin
      automatic bit hi_s = (b % 2 == 1) && NS < 8;
      cyc1(1, hi_s ? NS + $urandom_range(7 - NS) : $urandom_range(NS - 1), hi_s ? $urandom_range(62) : 63, $urandom,
           '0, rsv, rmv);
    end
    for (int s = 0; s < NS; s++)
      for (int m = 0; m < 32; m++) begin
        for (int k = 0; k < 6; k++) begin rsv[k] = s; rmv[k] = m % (1 << k); end
        cyc1(0, 0, 0, '0, 6'b111111, rsv, rmv);
      end
    cyc1(0, 0, 0, '0, '0, rsv, rmv);   // flush: check the last call
    $display("STATS reads compared %0d, cycles %0d", c_rd.n_checks, cyc);
    void'(tb_final_report('{c_rd}));
    $finish;
  end
endmodule
