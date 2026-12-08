// tb_popcnt: popcnt (rtl/l0/popcnt.sv) against the integer popcount, N4-1 (hierarchy.md 4: golden = integer
// popcount; $countones here).
// Phases:
//   exhaustive  N <= 20: every x in 0 .. 2^N - 1 in order, back to back (valid gaps come from the random phase)
//   boundary    all 0, all 1, single one at every position, single zero at every position, alternating 01/10,
//               lower half / upper half all ones
//   random      +NRAND vectors with a random density per vector (so every count range is hit), valid_i random
//               (+VPCT percent)
// Checks: valid_o exactly LATENCY = PIPE cycles after valid_i and never otherwise, cnt_o (no X) with valid_o,
// LATENCY localparam == PIPE. Inputs at posedge (non-blocking), checks at negedge.
// Plusargs: +SEED, +NRAND (default 100000), +VPCT (default 70).
`timescale 1ns / 1ps
module tb_popcnt #(
  parameter int N    = 16,
  parameter int PIPE = 1
);
  import tb_util_pkg::*;

  localparam int CW = $clog2(N + 1);

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic          valid_i = 1'b0;
  logic [N-1:0]  x_i = '0;
  logic          valid_o;
  logic [CW-1:0] cnt_o;

  popcnt #(.N(N), .PIPE(PIPE)) dut (.clk, .rst_n, .valid_i, .x_i, .valid_o, .cnt_o);

  tb_checker c_val = new("valid"), c_cnt = new("count"), c_lat = new("latency");
  longint unsigned cyc = 0;
  int exp_c [longint unsigned];
  int hist [];          // count histogram of checked vectors (coverage print)

  task automatic step();
    @(posedge clk);
    cyc++;
  endtask

  task automatic drive(bit v, logic [N-1:0] x);
    valid_i <= v;
    x_i     <= x;
    if (v) exp_c[cyc + longint'(PIPE)] = $countones(x);
  endtask

  always @(negedge clk) begin
    if (rst_n) begin
      if (exp_c.exists(cyc)) begin
        if (valid_o !== 1'b1) c_val.fail($sformatf("cycle %0d: valid_o=%b, expected 1", cyc, valid_o));
        else begin
          c_val.pass();
          if ($isunknown(cnt_o) || int'(cnt_o) != exp_c[cyc])
            c_cnt.fail($sformatf("cycle %0d: cnt_o=%0d exp=%0d", cyc, cnt_o, exp_c[cyc]));
          else c_cnt.pass();
          hist[exp_c[cyc]]++;
        end
        exp_c.delete(cyc);
      end else begin
        if (valid_o !== 1'b0) c_val.fail($sformatf("cycle %0d: valid_o=%b, expected 0", cyc, valid_o));
        else c_val.pass();
      end
    end else if (valid_o !== 1'b0 && PIPE > 0) c_val.fail($sformatf("valid_o=%b during reset", valid_o));
  end

  function automatic logic [N-1:0] rnd_dens();
    logic [N-1:0] x;
    int p = $urandom_range(1000);
    for (int i = 0; i < N; i++) x[i] = ($urandom_range(999) < p);
    return x;
  endfunction

  task automatic main();
    int unsigned seed;
    int nrand = 100000, vpct = 70, hit = 0;
    longint n_ex = 0, n_bd = 0;
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("NRAND=%d", nrand));
    void'($value$plusargs("VPCT=%d", vpct));
    hist = new[N + 1];
    $display("tb_popcnt: N=%0d PIPE=%0d seed=%0d NRAND=%0d VPCT=%0d", N, PIPE, seed, nrand, vpct);
    if (dut.LATENCY !== PIPE) c_lat.fail($sformatf("LATENCY=%0d, spec PIPE=%0d", dut.LATENCY, PIPE));
    else c_lat.pass();
    repeat (3) step();
    rst_n <= 1'b1;
    step();

    if (N <= 20)
      for (longint x = 0; x < (longint'(1) << N); x++) begin
        drive(1'b1, N'(x));
        n_ex++;
        step();
      end
    begin
      logic [N-1:0] b;
      drive(1'b1, '0); step(); drive(1'b1, '1); step();
      for (int i = 0; i < N; i++) begin
        b = '0; b[i] = 1'b1; drive(1'b1, b); step();
        b = '1; b[i] = 1'b0; drive(1'b1, b); step();
      end
      for (int i = 0; i < N; i++) b[i] = i % 2; drive(1'b1, b); step();
      drive(1'b1, ~b); step();
      b = '0; for (int i = 0; i < N / 2; i++) b[i] = 1'b1; drive(1'b1, b); step();
      drive(1'b1, ~b); step();
      n_bd = 2 * N + 6;
    end
    for (int k = 0; k < nrand; ) begin
      bit v = ($urandom_range(99) < vpct);
      drive(v, rnd_dens());
      if (v) k++;
      step();
    end
    drive(1'b0, '0);
    repeat (PIPE + 3) step();
    if (exp_c.num() != 0) c_val.fail($sformatf("%0d expected outputs never checked", exp_c.num()));
    foreach (hist[i]) hit += hist[i] != 0;
    $display("tb_popcnt: exhaustive %0d, boundary %0d, random %0d vectors; counts hit %0d of %0d", n_ex, n_bd,
             nrand, hit, N + 1);
    if (hit != N + 1) c_cnt.fail("not every count value 0..N was produced");
    void'(tb_final_report('{c_val, c_cnt, c_lat}));
    $finish;
  endtask

  initial main();
endmodule
