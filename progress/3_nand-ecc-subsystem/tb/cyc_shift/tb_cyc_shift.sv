// tb_cyc_shift: cyc_shift (rtl/l0/cyc_shift.sv) against the golden g_shift_fwd (tb/dpi gd_shift_fwd), N4-1.
//   lane i of the output = src lane (i + sh) mod N, src = sel2 ? d2 : d (SRC2), LATENCY = PIPE.
// Phases:
//   path     every shift 0..N-1 x every one-hot lane position 0..N-1 (the hot lane holds all ones or a random
//            nonzero value, the others 0; with SRC2 both sources, the unused source carries random data), and
//            the same with one-cold lanes (all lanes all ones except one zero lane)
//   random   +NRAND vectors: random data, shift, source select; valid_i random (+VPCT percent)
// Checks: valid_o exactly LATENCY cycles after valid_i and never otherwise; q_o == golden (no X) with valid_o;
// LATENCY localparam == PIPE (hierarchy.md 3.2). Inputs at posedge (non-blocking), checks at negedge.
// Plusargs: +SEED, +NRAND (default 10000), +VPCT (default 70).
`timescale 1ns / 1ps
module tb_cyc_shift #(
  parameter int N    = 8,
  parameter int W    = 1,
  parameter bit SRC2 = 1'b0,
  parameter int PIPE = 1
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;

  localparam int LZ = (N > 1) ? $clog2(N) : 1;
  localparam int NW = N * W;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic          valid_i = 1'b0, sel2_i = 1'b0;
  logic [NW-1:0] d_i = '0, d2_i = '0;
  logic [LZ-1:0] sh_i = '0;
  logic          valid_o;
  logic [NW-1:0] q_o;

  cyc_shift #(.N(N), .W(W), .SRC2(SRC2), .PIPE(PIPE)) dut (
    .clk, .rst_n, .valid_i, .d_i, .d2_i, .sel2_i, .sh_i, .valid_o, .q_o);

  tb_checker c_val = new("valid"), c_q = new("data"), c_lat = new("latency");

  // expected outputs keyed by the cycle in which they must appear
  longint unsigned cyc = 0;
  logic [NW-1:0] exp_q [longint unsigned];

  initial if (W > 16) $fatal(1, "TB_CFG tb_cyc_shift supports W <= 16 (golden lanes are int16)");

  // golden: lane vector of the selected source rotated by sh
  function automatic logic [NW-1:0] golden(logic [NW-1:0] src, int sh);
    shortint blk[], lane[];
    logic [NW-1:0] r;
    blk = new[N]; lane = new[N];
    for (int i = 0; i < N; i++) blk[i] = shortint'(src[i*W +: W]);
    if (gd_shift_fwd(N, sh, blk, lane) != 0) $fatal(1, "DPI gd_shift_fwd failed");
    for (int i = 0; i < N; i++) r[i*W +: W] = W'(lane[i]);
    return r;
  endfunction

  function automatic logic [NW-1:0] rnd_vec();
    logic [NW+31:0] v;
    for (int i = 0; i < NW; i += 32) v[i +: 32] = $urandom;
    return v[NW-1:0];
  endfunction

  function automatic logic [W-1:0] rnd_nz();
    logic [W-1:0] v;
    do v = W'($urandom); while (v == '0);
    return v;
  endfunction

  // drive one cycle (called right after a posedge)
  task automatic drive(bit v, logic [NW-1:0] d, logic [NW-1:0] d2, bit s2, int sh);
    valid_i <= v;
    d_i     <= d;
    d2_i    <= d2;
    sel2_i  <= s2;
    sh_i    <= LZ'(sh);
    if (v) exp_q[cyc + longint'(PIPE)] = golden((SRC2 && s2) ? d2 : d, sh);
  endtask

  task automatic step();
    @(posedge clk);
    cyc++;
  endtask

  // ---- checker
  always @(negedge clk) begin
    if (rst_n) begin
      if (exp_q.exists(cyc)) begin
        if (valid_o !== 1'b1) c_val.fail($sformatf("cycle %0d: valid_o=%b, expected 1", cyc, valid_o));
        else begin
          c_val.pass();
          if (q_o !== exp_q[cyc]) c_q.fail($sformatf("cycle %0d: q_o=%h exp=%h", cyc, q_o, exp_q[cyc]));
          else c_q.pass();
        end
        exp_q.delete(cyc);
      end else begin
        if (valid_o !== 1'b0) c_val.fail($sformatf("cycle %0d: valid_o=%b, expected 0", cyc, valid_o));
        else c_val.pass();
      end
    end else if (valid_o !== 1'b0 && PIPE > 0) c_val.fail($sformatf("valid_o=%b during reset", valid_o));
  end

  task automatic main();
    int unsigned seed;
    int nrand = 10000, vpct = 70;
    longint n_path = 0;
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("NRAND=%d", nrand));
    void'($value$plusargs("VPCT=%d", vpct));
    $display("tb_cyc_shift: N=%0d W=%0d SRC2=%0d PIPE=%0d seed=%0d NRAND=%0d VPCT=%0d", N, W, SRC2, PIPE, seed,
             nrand, vpct);
    if (dut.LATENCY !== PIPE) c_lat.fail($sformatf("LATENCY=%0d, spec PIPE=%0d", dut.LATENCY, PIPE));
    else c_lat.pass();

    repeat (3) step();
    rst_n <= 1'b1;
    step();

    // ---- path: shift x one-hot (and one-cold) lane, both sources
    for (int src = 0; src < (SRC2 ? 2 : 1); src++)
      for (int cold = 0; cold < 2; cold++)
        for (int sh = 0; sh < N; sh++)
          for (int p = 0; p < N; p++) begin
            logic [NW-1:0] v = cold ? '1 : '0, other;
            logic [W-1:0]  lv;
            lv = cold ? '0 : (((p + sh) % 2 == 0) ? '1 : rnd_nz());
            v[p*W +: W] = lv;
            other = rnd_vec();
            if (src == 0) drive(1'b1, v, other, 1'b0, sh);
            else          drive(1'b1, other, v, 1'b1, sh);
            n_path++;
            step();
          end
    // ---- random
    for (int k = 0; k < nrand; ) begin
      bit v = ($urandom_range(99) < vpct);
      drive(v, rnd_vec(), rnd_vec(), $urandom_range(1), $urandom_range(N - 1));
      if (v) k++;
      step();
    end
    drive(1'b0, '0, '0, 1'b0, 0);
    repeat (PIPE + 3) step();
    if (exp_q.num() != 0) c_val.fail($sformatf("%0d expected outputs never checked", exp_q.num()));
    $display("tb_cyc_shift: path vectors %0d, random vectors %0d", n_path, nrand);
    void'(tb_final_report('{c_val, c_q, c_lat}));
    $finish;
  endtask

  initial main();
endmodule
