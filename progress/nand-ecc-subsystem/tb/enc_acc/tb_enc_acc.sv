// tb_enc_acc: enc_acc (rtl/l1/enc_acc.sv, N4-10) against the golden encoder enc_qc through DPI (gd_encode).
//
// The TB drives information columns directly (posedge, non-blocking): column c of a codeword = information bits
// c*Z .. c*Z + Z - 1, columns 0 .. NI-1 in order, each held RG cycles (RG row groups), random idle cycles between
// columns (+GAP percent; col_c_i and col_i carry junk in those idle cycles), and the next codeword's column 0 right after column NI-1 in some cases (no
// gap: the sums must be overwritten, not cleared). At the negedge RG cycles after the last column, p_o (all MB*Z
// parity bits) is compared with the golden codeword bits K .. N-1, and the TB checks that the golden codeword has
// syndrome 0 (gd_syndrome, expanded H: independent of the rotation code). last_o is checked every cycle.
// Vectors (in this order): all zero, all one, every single information bit (+SINGLE=1: all K; else +NSINGLE spread
// over the K positions, first and last bit of every column included), column boundary pairs (bits c*Z + Z - 1 and
// (c+1)*Z of every column pair), +NRAND random vectors with a density drawn from {1/2, 1/16, 1/256, 15/16} per vector.
// Plusargs: +SEED +SINGLE +NSINGLE +NRAND +GAP +CODE_DIR.
`timescale 1ns / 1ps
module tb_enc_acc #(
  parameter int RG = 1
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::MB, ldpc_code_pkg::NB, ldpc_code_pkg::Z, ldpc_code_pkg::N,
         ldpc_code_pkg::K;

  localparam int NI = NB - MB, CCW = (NI > 1) ? $clog2(NI) : 1, PW = MB * Z;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic           col_v = 1'b0;
  logic [CCW-1:0] col_c = '0;
  logic [Z-1:0]   col = '0;
  logic [PW-1:0]  p;

  logic           last;
  enc_acc #(.RG(RG)) dut (.clk, .rst_n, .col_v_i (col_v), .col_c_i (col_c), .col_i (col), .last_o (last), .p_o (p));

  tb_checker c_par = new("parity"), c_syn = new("golden_syndrome"), c_last = new("last_o");
  chandle    g;
  int        gap = 20, n_vec = 0, n_bits = 0, n_nogap = 0;

  // last_o: 1 exactly in the cycle in which the last row group of column NI-1 is updated (RG - 1 cycles after the
  // column's col_v_i); checked every cycle at negedge
  int since = -1;    // cycles since col_v_i of column NI-1 (-1: none pending)
  always @(negedge clk) if (rst_n) begin
    automatic bit exp_last;
    if (col_v === 1'b1) since = (int'(col_c) == NI - 1) ? 0 : -1;
    else if (since >= 0) since++;
    exp_last = since == RG - 1;
    if (last === exp_last) c_last.pass();
    else c_last.fail($sformatf("last_o %b, expected %b (cycles since column NI-1: %0d)", last, exp_last, since));
    if (since >= RG - 1) since = -1;
  end

  // parity check of one codeword, at the negedge after the posedge that updates the last row group of its last column
  task automatic chk_later(logic [PW-1:0] e, int idx);
    fork
      begin
        int bad = 0;
        @(posedge clk);   // called after the RG-cycle hold of the last column: its last group updates here
        @(negedge clk);
        if (p === e) c_par.pass();
        else begin
          for (int i = 0; i < PW; i++) if (p[i] !== e[i]) bad++;
          c_par.fail($sformatf("vector %0d: %0d of %0d parity bits differ (first at bit %0d)", idx, bad, PW,
                               first_diff(p, e)));
        end
      end
    join_none
  endtask

  // one codeword: u -> columns (column 0 right after the previous codeword's last column if nogap)
  task automatic run_vec(byte u[], bit nogap);
    byte cw[];
    logic [PW-1:0] e;
    cw = new[N];
    if (gd_encode(g, u, cw) != 0) $fatal(1, "TB_GOLDEN gd_encode failed");
    if (gd_syndrome(g, cw) == 0) c_syn.pass();
    else c_syn.fail($sformatf("vector %0d: golden codeword has syndrome weight %0d", n_vec, gd_syndrome(g, cw)));
    for (int i = 0; i < PW; i++) e[i] = cw[K + i][0];
    for (int c = 0; c < NI; c++) begin
      while (!(nogap && c == 0) && $urandom_range(99) < gap) begin
        @(posedge clk);
        col_v <= 1'b0;
        col_c <= CCW'($urandom);
        for (int i = 0; i < Z; i++) col[i] <= 1'($urandom);
      end
      @(posedge clk);
      col_v <= 1'b1;
      col_c <= CCW'(c);
      for (int i = 0; i < Z; i++) col[i] <= u[c * Z + i][0];
      // the column holds for RG cycles (enc_acc caller rule); col_v_i only in the first
      for (int h = 1; h < RG; h++) begin @(posedge clk); col_v <= 1'b0; end
    end
    if (nogap) n_nogap++;
    chk_later(e, n_vec);
    n_vec++;
    n_bits += PW;
  endtask

  function automatic int first_diff(logic [PW-1:0] a, logic [PW-1:0] b);
    for (int i = 0; i < PW; i++) if (a[i] !== b[i]) return i;
    return -1;
  endfunction

  initial begin
    automatic string dir = "../../model/code";
    automatic int single = 0, nsingle = 256, nrand = 1000, seed;
    byte u[];
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("SINGLE=%d", single));
    void'($value$plusargs("NSINGLE=%d", nsingle));
    void'($value$plusargs("NRAND=%d", nrand));
    void'($value$plusargs("GAP=%d", gap));
    void'($value$plusargs("CODE_DIR=%s", dir));
    g = gd_open($sformatf("%s/qc_%s.txt", dir, CODE_NAME));
    if (g == null) $fatal(1, "DPI_OPEN cannot open the QC table of code %s", CODE_NAME);
    if (gd_info(g, G_N) != N || gd_info(g, G_K) != K || gd_info(g, G_Z) != Z)
      $fatal(1, "TB_CFG golden code size differs from ldpc_code_pkg");
    $display("tb_enc_acc: code %s N %0d K %0d Z %0d MB %0d NI %0d RG %0d | seed %0d single %0d nsingle %0d nrand %0d gap %0d%%",
             CODE_NAME, N, K, Z, MB, NI, RG, seed, single, nsingle, nrand, gap);
    repeat (3) @(posedge clk);
    #2 rst_n = 1'b0;
    repeat (2) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    u = new[K];
    // all zero, all one
    foreach (u[i]) u[i] = 0;
    run_vec(u, 1);
    foreach (u[i]) u[i] = 1;
    run_vec(u, 0);
    // single bits
    begin
      int pos[$];
      if (single) for (int j = 0; j < K; j++) pos.push_back(j);
      else begin
        for (int c = 0; c < NI; c++) begin pos.push_back(c * Z); pos.push_back(c * Z + Z - 1); end
        for (int i = 0; i < nsingle; i++) pos.push_back($urandom_range(K - 1));
      end
      foreach (pos[k]) begin
        foreach (u[i]) u[i] = 0;
        u[pos[k]] = 1;
        run_vec(u, $urandom_range(1));
      end
      $display("single-bit vectors: %0d", pos.size());
    end
    // column boundary pairs
    for (int c = 0; c + 1 < NI; c++) begin
      foreach (u[i]) u[i] = 0;
      u[c * Z + Z - 1] = 1;
      u[(c + 1) * Z] = 1;
      run_vec(u, $urandom_range(1));
    end
    // random
    for (int v = 0; v < nrand; v++) begin
      automatic int d = $urandom_range(3), th;
      th = (d == 0) ? 32768 : (d == 1) ? 4096 : (d == 2) ? 256 : 61440;
      foreach (u[i]) u[i] = ($urandom_range(65535) < th) ? 1 : 0;
      run_vec(u, $urandom_range(1));
    end
    @(posedge clk);
    col_v <= 1'b0;
    repeat (3) @(posedge clk);
    $display("STATS vectors %0d (%0d with column 0 right after the previous column NI-1) parity bits compared %0d",
             n_vec, n_nogap, n_bits);
    void'(tb_final_report('{c_par, c_syn, c_last}));
    gd_close(g);
    $finish;
  end
endmodule
