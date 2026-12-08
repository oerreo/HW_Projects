// tb_ldpc_enc_core: ldpc_enc_core (rtl/l2/ldpc_enc_core.sv, N4-10) against the golden encoder enc_qc (gd_encode)
// through DPI, docs/spec/ip3_arch.md 3, 4.
//
// Source: information vectors as KB = K / 64 beats (bit j = beat j / 64 bit j % 64), in_valid_i with random idle
// cycles (valid probability +PIN percent; junk data while idle), data held until the handshake. Sink: out_ready_i
// random (+POUT percent). Inputs change at posedge (non-blocking), handshakes are sampled at negedge.
// Checks per output beat (negedge): data = golden codeword bits 64 b .. 64 b + 63 of the oldest open codeword (bits
// beyond N are 0), out_last_o = (b == NOB - 1); no beat without an open codeword. Per codeword: the RTL codeword
// (from the beats) has syndrome 0 under the golden gd_syndrome (expanded H). Protocol: out_valid_o / out_data_o /
// out_last_o held while out_ready_i = 0; in_ready_o never 1 while the core still owes parity beats of the codeword
// whose information is complete: the first beat of codeword j is taken only with >= j * NOB - (OFD - 1) beats emitted.
// Vectors: all zero, all one, single bits (+SINGLE=1: all K, else the first / last bit of every column and of every
// beat plus +NSINGLE random positions), column boundary pairs (c*Z + Z - 1, (c+1)*Z), beat boundary pairs, +NRAND
// random vectors (density 1/2, 1/16, 1/256 or 15/16 per vector).
// +MEAS=1: afterwards +NMEAS random codewords with PIN = POUT = 100: the spacing of the codeword starts (first input
// handshake) must be KB * G + RG + NPB cycles (ip3_arch.md 4.3) and the first output beat must follow the first input
// handshake by LATENCY = 1 cycle; measured values are printed.
// Watchdog: no handshake for 20,000 cycles while a beat is offered or a codeword is open fails the run (TB_TIMEOUT).
// Plusargs: +SEED +SINGLE +NSINGLE +NRAND +PIN +POUT +MEAS +NMEAS +CODE_DIR.
`timescale 1ns / 1ps
module tb_ldpc_enc_core #(
  parameter int OFD = 2,
  parameter int RG  = (ldpc_code_pkg::Z >= 128 && ldpc_code_pkg::MB % (ldpc_code_pkg::Z / 64) == 0)
                      ? ldpc_code_pkg::Z / 64 : 1
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::MB, ldpc_code_pkg::NB, ldpc_code_pkg::Z, ldpc_code_pkg::N,
         ldpc_code_pkg::K;

  localparam int NI = NB - MB, KB = K / 64, NPB = (MB * Z + 63) / 64, NOB = KB + NPB;
  localparam int G = (Z < 64) ? 64 / Z : 1, T_CW = KB * G + RG + NPB;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic        in_valid = 1'b0, out_ready = 1'b0;
  logic [63:0] in_data = '0;
  logic        in_ready, out_valid, out_last;
  logic [63:0] out_data;

  ldpc_enc_core #(.OFD(OFD), .RG(RG)) dut (
    .clk, .rst_n,
    .in_valid_i (in_valid), .in_ready_o (in_ready), .in_data_i (in_data),
    .out_valid_o (out_valid), .out_ready_i (out_ready), .out_data_o (out_data), .out_last_o (out_last));

  tb_checker c_beat = new("codeword_beats"), c_syn = new("rtl_syndrome"), c_proto = new("protocol"),
             c_meas = new("cycles");
  chandle g;
  int     pin = 70, pout = 70, n_cw_in = 0, n_cw_out = 0, n_beats = 0;
  longint n_bits = 0, cyc = 0;

  // expected codewords, oldest first
  typedef byte bytes_t[];
  bytes_t exp_q[$];

  // ---------------------------------------------------------------------------------------------
  // sink and monitors (negedge)
  // ---------------------------------------------------------------------------------------------
  int          ob = 0, n_in_beats = 0;
  byte         rcw[];
  bit          pend_q = 0;
  logic [64:0] pend_d;
  longint      t_in_first[$], t_out_first[$];

  always @(posedge clk) out_ready <= ($urandom_range(99) < pout);

  // watchdog: no input or output handshake for WDOG cycles while work is pending (a beat offered or a codeword
  // open) ends the run with a failure (a stuck DUT must not hang the simulation and the regression lock)
  localparam longint WDOG = 20000;
  longint last_prog = 0;
  always @(negedge clk) if (rst_n) begin
    if ((in_valid === 1'b1 && in_ready === 1'b1) || (out_valid === 1'b1 && out_ready === 1'b1)) last_prog = cyc;
    else if ((in_valid === 1'b1 || exp_q.size() != 0) && cyc - last_prog > WDOG) begin
      c_proto.fail($sformatf("TB_TIMEOUT cycle %0d: no handshake for %0d cycles (%0d codewords open)", cyc, WDOG,
                             exp_q.size()));
      void'(tb_final_report('{c_beat, c_syn, c_proto, c_meas}));
      $finish;
    end
  end

  always @(negedge clk) if (rst_n) begin
    cyc++;
    // protocol: held output
    if (pend_q) begin
      if (out_valid === 1'b1 && {out_last, out_data} === pend_d) c_proto.pass();
      else c_proto.fail($sformatf("cycle %0d: output changed while out_ready_i = 0", cyc));
    end
    pend_q = out_valid === 1'b1 && out_ready === 1'b0;
    pend_d = {out_last, out_data};
    // input handshake
    // ordering: the first beat of codeword j is taken only after all NOB beats of codewords 0 .. j-1 are in the output
    // FIFO (at most OFD - 1 of them not yet emitted, since the FIFO accepts the push): emitted >= j * NOB - (OFD - 1)
    if (in_valid === 1'b1 && in_ready === 1'b1) begin
      if (n_in_beats % KB == 0) begin
        t_in_first.push_back(cyc);
        if (n_beats >= (n_in_beats / KB) * NOB - (OFD - 1)) c_proto.pass();
        else c_proto.fail($sformatf("cycle %0d: codeword %0d starts with %0d beats emitted (< %0d)", cyc,
                                    n_in_beats / KB, n_beats, (n_in_beats / KB) * NOB - (OFD - 1)));
      end
      n_in_beats++;
    end
    // output beat
    if (out_valid === 1'b1 && out_ready === 1'b1) begin
      if (exp_q.size() == 0) c_beat.fail($sformatf("cycle %0d: output beat without an open codeword", cyc));
      else begin
        automatic logic [63:0] e = '0;
        for (int i = 0; i < 64; i++) if (64 * ob + i < N) e[i] = exp_q[0][64 * ob + i][0];
        if (ob == 0) begin rcw = new[N]; t_out_first.push_back(cyc); end
        for (int i = 0; i < 64; i++) if (64 * ob + i < N) rcw[64 * ob + i] = byte'(out_data[i]);
        if (out_data === e && out_last === (ob == NOB - 1)) c_beat.pass();
        else c_beat.fail($sformatf("codeword %0d beat %0d: data %h last %b, expected %h last %b", n_cw_out, ob,
                                   out_data, out_last, e, ob == NOB - 1));
        n_beats++;
        if (ob == NOB - 1) begin
          automatic int w = gd_syndrome(g, rcw);
          if (w == 0) c_syn.pass();
          else c_syn.fail($sformatf("codeword %0d: RTL codeword has syndrome weight %0d", n_cw_out, w));
          n_bits += N;
          void'(exp_q.pop_front());
          n_cw_out++;
          ob = 0;
        end else ob++;
      end
    end
  end

  // ---------------------------------------------------------------------------------------------
  // source
  // ---------------------------------------------------------------------------------------------
  task automatic send(byte u[]);
    byte cw[];
    cw = new[N];
    if (gd_encode(g, u, cw) != 0) $fatal(1, "TB_GOLDEN gd_encode failed");
    exp_q.push_back(cw);
    for (int b = 0; b < KB; b++) begin
      logic [63:0] d;
      for (int i = 0; i < 64; i++) d[i] = u[64 * b + i][0];
      while ($urandom_range(99) >= pin) begin
        @(posedge clk);
        in_valid <= 1'b0;
        in_data  <= {$urandom, $urandom};
      end
      @(posedge clk);
      in_valid <= 1'b1;
      in_data  <= d;
      do @(negedge clk); while (!(in_valid === 1'b1 && in_ready === 1'b1));
    end
    n_cw_in++;
  endtask

  task automatic drain();
    longint t0 = cyc;
    @(posedge clk);
    in_valid <= 1'b0;
    while (exp_q.size() != 0 && cyc - t0 < 100000) @(posedge clk);
    if (exp_q.size() != 0) c_beat.fail($sformatf("%0d codewords not completed (timeout)", exp_q.size()));
  endtask

  initial begin
    automatic string dir = "../../model/code";
    automatic int single = 0, nsingle = 64, nrand = 200, meas = 0, nmeas = 16, seed;
    byte u[];
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("SINGLE=%d", single));
    void'($value$plusargs("NSINGLE=%d", nsingle));
    void'($value$plusargs("NRAND=%d", nrand));
    void'($value$plusargs("PIN=%d", pin));
    void'($value$plusargs("POUT=%d", pout));
    void'($value$plusargs("MEAS=%d", meas));
    void'($value$plusargs("NMEAS=%d", nmeas));
    void'($value$plusargs("CODE_DIR=%s", dir));
    g = gd_open($sformatf("%s/qc_%s.txt", dir, CODE_NAME));
    if (g == null) $fatal(1, "DPI_OPEN cannot open the QC table of code %s", CODE_NAME);
    if (gd_info(g, G_N) != N || gd_info(g, G_K) != K) $fatal(1, "TB_CFG golden code size differs");
    $display("tb_ldpc_enc_core: code %s N %0d K %0d Z %0d KB %0d NPB %0d OFD %0d RG %0d | seed %0d single %0d nsingle %0d nrand %0d pin %0d pout %0d meas %0d",
             CODE_NAME, N, K, Z, KB, NPB, OFD, RG, seed, single, nsingle, nrand, pin, pout, meas);
    repeat (3) @(posedge clk);
    #2 rst_n = 1'b0;
    repeat (2) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    u = new[K];
    foreach (u[i]) u[i] = 0;
    send(u);
    foreach (u[i]) u[i] = 1;
    send(u);
    begin
      int pos[$];
      if (single) for (int j = 0; j < K; j++) pos.push_back(j);
      else begin
        for (int c = 0; c < NI; c++) begin pos.push_back(c * Z); pos.push_back(c * Z + Z - 1); end
        for (int b = 0; b < KB; b++) begin pos.push_back(64 * b); pos.push_back(64 * b + 63); end
        for (int i = 0; i < nsingle; i++) pos.push_back($urandom_range(K - 1));
      end
      foreach (pos[k]) begin
        foreach (u[i]) u[i] = 0;
        u[pos[k]] = 1;
        send(u);
      end
      $display("single-bit vectors: %0d", pos.size());
    end
    for (int c = 0; c + 1 < NI; c++) begin
      foreach (u[i]) u[i] = 0;
      u[c * Z + Z - 1] = 1;
      u[(c + 1) * Z] = 1;
      send(u);
    end
    for (int b = 0; b + 1 < KB; b++) begin
      foreach (u[i]) u[i] = 0;
      u[64 * b + 63] = 1;
      u[64 * (b + 1)] = 1;
      send(u);
    end
    for (int v = 0; v < nrand; v++) begin
      automatic int d = $urandom_range(3), th;
      th = (d == 0) ? 32768 : (d == 1) ? 4096 : (d == 2) ? 256 : 61440;
      foreach (u[i]) u[i] = ($urandom_range(65535) < th) ? 1 : 0;
      send(u);
    end
    drain();
    if (meas) begin
      automatic int k0 = t_in_first.size(), o0 = t_out_first.size(), bad = 0;
      automatic longint dmin = -1, dmax = 0;
      pin = 100;
      pout = 100;
      repeat (3) @(posedge clk);
      for (int v = 0; v < nmeas; v++) begin
        foreach (u[i]) u[i] = 1'($urandom);
        send(u);
      end
      drain();
      for (int k = k0 + 1; k < k0 + nmeas; k++) begin
        automatic longint d2 = t_in_first[k] - t_in_first[k - 1];
        if (dmin < 0 || d2 < dmin) dmin = d2;
        if (d2 > dmax) dmax = d2;
        if (d2 == T_CW) c_meas.pass();
        else c_meas.fail($sformatf("codeword %0d starts %0d cycles after the previous one, expected %0d", k, d2, T_CW));
      end
      for (int k = 0; k < nmeas; k++)
        if (t_out_first[o0 + k] - t_in_first[k0 + k] == 1) c_meas.pass();
        else c_meas.fail($sformatf("codeword %0d: first output %0d cycles after the first input", k,
                                   t_out_first[o0 + k] - t_in_first[k0 + k]));
      $display("MEAS codeword start spacing min %0d max %0d (formula KB*G+RG+NPB = %0d), first input -> first output %0d",
               dmin, dmax, T_CW, t_out_first[o0] - t_in_first[k0]);
    end
    $display("STATS codewords in %0d out %0d, output beats %0d, codeword bits compared %0d, cycles %0d",
             n_cw_in, n_cw_out, n_beats, n_bits, cyc);
    if (n_cw_out == n_cw_in) c_proto.pass(); else c_proto.fail("codeword count");
    begin
      automatic tb_checker l[$] = '{c_beat, c_syn, c_proto};
      if (meas) l.push_back(c_meas);
      void'(tb_final_report(l));
    end
    gd_close(g);
    $finish;
  end
endmodule
