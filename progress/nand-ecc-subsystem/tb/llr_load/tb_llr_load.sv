// tb_llr_load: llr_load (rtl/l1/llr_load.sv, N4-7) against the golden saturation rule and LLR buffer layout.
//
// Stimulus: NCW codewords of N = NB*Z int8 bytes (DDR layout, ip1_arch.md 8.3) as beats of LPB bytes (parameter LPB:
// 8 = 64-bit DDR beats, 16 = the llr_gen lane stream of the top, N4-11) with random valid
// gaps (+VPCT = percent of cycles with valid offered). Byte kinds per codeword (cycled, then random):
//   0 sweep: byte j of codeword k = (j + N k) mod 256 - 128 for the first NSW = ceil(256 / N) codewords (all 256
//     int8 values in order), later kinds 1..8 once each, then random kinds 0..8
//   1 uniform int8   2 in range [-CH, CH]   3 edge values {-128, -127, -CH-2, -CH-1, -CH, -CH+1, -1, 0, 1, CH-1,
//   CH, CH+1, CH+2, 126, 127}   4 all 0   5 all 127   6 all -128   7 golden frame (tb_frame_pkg fr_rnd: random
//   codeword, |LLR| <= CH, 2 % wrong signs)   8 in range except one out-of-range byte at a random position
// Core model: a half is "core" from rdy_o until rel_i; rel_i follows rdy_o after a random 1..+RELMAX cycles
// (in order, one pulse per half).
// Reference (golden, tb/dpi): gd_llr_sat(x, W_CH) per byte and gd_llr_sat_vec(...) > 0 for the codeword flag;
// layout: word h*NB*D + c*D + b, lane u = variable c*Z + b + D*u (hierarchy.md 3.4).
//
// Checkers
//   wr      every llr_we_o: address and all P lanes equal the expected next word (codeword, column, word order)
//   tim     word b of a column is written exactly at (cycle of the column's last accepted beat) + 1 + b
//   rdy     rdy_o exactly with the codeword's last word write; sat_cw_o = golden flag; rdy count = NCW
//   ev      range_ev_o every cycle = (the beat accepted in the previous cycle had an out-of-range byte)
//   cred    no write into a half held by the core (rdy .. rel); halves in use (loader + core) <= 2; the loader
//           waits (in_ready_o = 0 at a codeword's first beat) only when no half is free
//   tput    (+TPUT=1, P = Z) in_ready_o = 1 whenever a half is free or held by the current codeword
//   cov     every int8 value 0..255 was accepted at least once; credit wait seen (+CWAIT=1)
// Plusargs: +SEED +NCW +VPCT +RELMAX +TPUT +CWAIT
`timescale 1ns / 1ps
module tb_llr_load #(
  parameter int P    = ldpc_code_pkg::Z,
  parameter int W_CH = ldpc_pkg::W_CH,
  parameter int LPB  = 8
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import tb_frame_pkg::*;
  import ldpc_code_pkg::Z, ldpc_code_pkg::NB;

  localparam int D   = Z / P;
  localparam int N   = NB * Z;
  localparam int HAW = $clog2(2 * NB * D);
  localparam int CH  = (1 << (W_CH - 1)) - 1;
  localparam int NBT = N / LPB;            // beats per codeword
  localparam int BPC = Z / LPB;
  localparam int NSW = (256 + N - 1) / N; // sweep codewords at the start (all 256 values)

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  int cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  logic              in_valid = 1'b0, in_ready;
  logic [LPB*8-1:0]  in_data = '0;
  logic              rel = 1'b0;
  logic              llr_we, rdy, sat_cw, range_ev;
  logic [HAW-1:0]    llr_waddr;
  logic [P*W_CH-1:0] llr_wdata;

  llr_load #(.P(P), .Z(Z), .NB(NB), .W_CH(W_CH), .LPB(LPB)) dut (
    .clk, .rst_n,
    .in_valid_i (in_valid), .in_ready_o (in_ready), .in_data_i (in_data),
    .rel_i (rel), .llr_we_o (llr_we), .llr_waddr_o (llr_waddr), .llr_wdata_o (llr_wdata),
    .rdy_o (rdy), .sat_cw_o (sat_cw), .range_ev_o (range_ev));

  tb_checker c_wr = new("wr"), c_tim = new("tim"), c_rdy = new("rdy"), c_ev = new("ev"), c_cred = new("cred"),
             c_tput = new("tput"), c_cov = new("cov");

  int ncw = 40, vpct = 80, relmax = 40, tput = 0, cwait = 0;
  chandle g;
  byte cwb [][];                 // input bytes per codeword
  bit  csat [];                  // golden flag per codeword
  int  n_lanes = 0;

  // ---------------- stimulus generation ----------------
  function automatic byte edge_val();
    int v[15] = '{-128, -127, -CH - 2, -CH - 1, -CH, -CH + 1, -1, 0, 1, CH - 1, CH, CH + 1, CH + 2, 126, 127};
    return byte'(v[$urandom_range(14)]);
  endfunction

  function automatic void gen_cw(int k, int kind);
    byte l[];
    byte o[];
    cwb[k] = new[N];
    case (kind)
      0: foreach (cwb[k][j]) cwb[k][j] = byte'((j + N * k + 37 * (k / NSW)) % 256 - 128);
      1: foreach (cwb[k][j]) cwb[k][j] = byte'($urandom_range(255));
      2: foreach (cwb[k][j]) cwb[k][j] = byte'(int'($urandom_range(2 * CH)) - CH);
      3: foreach (cwb[k][j]) cwb[k][j] = edge_val();
      4: foreach (cwb[k][j]) cwb[k][j] = 8'sd0;
      5: foreach (cwb[k][j]) cwb[k][j] = 8'sd127;
      6: foreach (cwb[k][j]) cwb[k][j] = -8'sd128;
      7: begin
           fr_rnd(g, CH, 20, l);
           foreach (cwb[k][j]) cwb[k][j] = l[j];
         end
      default: begin
           foreach (cwb[k][j]) cwb[k][j] = byte'(int'($urandom_range(2 * CH)) - CH);
           cwb[k][$urandom_range(N - 1)] = (CH < 127 && $urandom_range(1)) ? byte'(CH + 1 + int'($urandom_range(126 - CH)))
                                                                           : byte'(-CH - 1 - int'($urandom_range(127 - CH)));
         end
    endcase
    o = new[N];
    csat[k] = gd_llr_sat_vec(cwb[k], N, W_CH, o) > 0;
  endfunction

  // ---------------- drivers (posedge, NBA) ----------------
  int  bk = 0, bi = 0;           // next beat: codeword, beat
  int  rel_due[$];               // cycles of pending rel_i pulses
  always @(posedge clk) begin
    if (rst_n) begin
      // beat source: hold the beat while not accepted
      if (!(in_valid && !in_ready)) begin
        if (in_valid && in_ready) begin
          bi++;
          if (bi == NBT) begin bi = 0; bk++; end
        end
        if (bk < ncw && $urandom_range(99) < vpct) begin
          automatic logic [LPB*8-1:0] d;
          for (int i = 0; i < LPB; i++) d[8*i +: 8] = cwb[bk][LPB * bi + i];
          in_valid <= 1'b1;
          in_data  <= d;
        end else begin
          in_valid <= 1'b0;
          in_data  <= (LPB * 8)'({$urandom, $urandom, $urandom, $urandom});
        end
      end
      // core release
      rel <= 1'b0;
      if (rel_due.size() > 0 && rel_due[0] <= cyc) begin
        rel <= 1'b1;
        void'(rel_due.pop_front());
      end
    end
  end

  // ---------------- monitor (negedge) ----------------
  int  ek = 0, ec = 0, eb = 0;   // expected next write: codeword, column, word
  int  t_last [$];               // cycle of each column's last accepted beat (writes pending)
  int  n_rdy = 0, n_wait = 0;
  bit  prev_oor = 0;
  int  core_half [2];            // 1: half held by the core (rdy .. rel)
  int  in_use = 0;               // halves claimed by the loader (current codeword) or held by the core
  int  mk = 0, mbi = 0;          // monitor beat position
  bit  seen [256];
  int  rel_q_half [$];

  always @(negedge clk) if (rst_n) begin
    // range event of the previous cycle's beat
    if (range_ev !== prev_oor) c_ev.fail($sformatf("cycle %0d: range_ev %b exp %b", cyc, range_ev, prev_oor));
    else c_ev.pass();
    prev_oor = 0;
    // writes
    if (llr_we) begin
      automatic int h = ek % 2, exp_a = h * NB * D + ec * D + eb, nb = 0;
      if (ek >= ncw) c_wr.fail($sformatf("cycle %0d: write after the last codeword", cyc));
      else begin
        for (int u = 0; u < P; u++) begin
          automatic int x = cwb[ek][ec * Z + eb + D * u];
          automatic logic [W_CH-1:0] e = W_CH'(gd_llr_sat(x, W_CH));
          if (llr_wdata[u*W_CH +: W_CH] !== e) begin
            if (nb < 3) $display("  lane %0d: x %0d got %0d exp %0d", u, x, $signed(llr_wdata[u*W_CH +: W_CH]), $signed(e));
            nb++;
          end
        end
        n_lanes += P;
        if (llr_waddr !== HAW'(exp_a) || nb != 0)
          c_wr.fail($sformatf("cycle %0d: cw %0d col %0d word %0d: addr %0d exp %0d, %0d lanes differ", cyc, ek, ec, eb,
                              llr_waddr, exp_a, nb));
        else c_wr.pass();
        if (core_half[h]) c_cred.fail($sformatf("cycle %0d: write into half %0d held by the core", cyc, h));
        else c_cred.pass();
      end
      if (t_last.size() == 0) c_tim.fail($sformatf("cycle %0d: write without a complete column", cyc));
      else if (cyc != t_last[0] + 1 + eb) c_tim.fail($sformatf("cycle %0d: word %0d of column due %0d", cyc, eb, t_last[0] + 1 + eb));
      else c_tim.pass();
      // rdy with the last word of the codeword
      if (ec == NB - 1 && eb == D - 1) begin
        if (rdy !== 1'b1 || sat_cw !== csat[ek])
          c_rdy.fail($sformatf("cycle %0d: cw %0d last write: rdy %b sat %b exp 1 %b", cyc, ek, rdy, sat_cw, csat[ek]));
        else c_rdy.pass();
        if (rdy === 1'b1) begin
          core_half[h] = 1;
          rel_q_half.push_back(h);
          rel_due.push_back(cyc + 1 + $urandom_range(relmax));
          n_rdy++;
        end
      end else if (rdy !== 1'b0) c_rdy.fail($sformatf("cycle %0d: rdy without the last write", cyc));
      eb++;
      if (eb == D) begin
        eb = 0;
        void'(t_last.pop_front());
        ec++;
        if (ec == NB) begin ec = 0; ek++; end
      end
    end else if (rdy !== 1'b0) c_rdy.fail($sformatf("cycle %0d: rdy without a write", cyc));
    // accepted beat
    if (in_valid && in_ready) begin
      for (int i = 0; i < LPB; i++) begin
        automatic byte x = in_data[8*i +: 8];
        seen[int'(x) & 255] = 1;
        if (x > CH || x < -CH) prev_oor = 1;
      end
      if (mbi == 0) begin
        in_use++;
        if (in_use > 2) c_cred.fail($sformatf("cycle %0d: %0d halves in use", cyc, in_use));
        else c_cred.pass();
      end
      if (mbi % BPC == BPC - 1) t_last.push_back(cyc);
      mbi++;
      if (mbi == NBT) begin mbi = 0; mk++; end
    end
    // waiting at a codeword's first beat: only without a free half
    if (in_valid && !in_ready && mbi == 0) begin
      if (in_use < 2 && t_last.size() == 0) c_cred.fail($sformatf("cycle %0d: first beat held with %0d halves in use", cyc, in_use));
      else c_cred.pass();
      if (in_use == 2) n_wait++;
    end
    // throughput: P = Z never holds a beat except for the credit
    if (tput && in_valid && !in_ready && !(mbi == 0 && in_use == 2))
      c_tput.fail($sformatf("cycle %0d: beat %0d of cw %0d held", cyc, mbi, mk));
    else if (tput && in_valid) c_tput.pass();
    // release seen this cycle (driven at the last posedge, taken by the DUT at the next one)
    if (rel) begin
      automatic int h = rel_q_half.pop_front();
      core_half[h] = 0;
      in_use--;
    end
  end

  initial begin
    int seed;
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("NCW=%d", ncw));
    void'($value$plusargs("VPCT=%d", vpct));
    void'($value$plusargs("RELMAX=%d", relmax));
    void'($value$plusargs("TPUT=%d", tput));
    void'($value$plusargs("CWAIT=%d", cwait));
    $display("tb_llr_load: code %s Z %0d NB %0d P %0d D %0d W_CH %0d LPB %0d seed %0d NCW %0d VPCT %0d RELMAX %0d",
             ldpc_code_pkg::CODE_NAME, Z, NB, P, D, W_CH, LPB, seed, ncw, vpct, relmax);
    g = fr_open("../../model/code");
    cwb  = new[ncw];
    csat = new[ncw];
    for (int k = 0; k < ncw; k++) gen_cw(k, k < NSW ? 0 : k < NSW + 8 ? k - NSW + 1 : $urandom_range(8));
    repeat (3) @(posedge clk);
    rst_n <= 1'b1;
    fork
      while (!(n_rdy == ncw && rel_due.size() == 0)) @(posedge clk);
      begin
        repeat (ncw * NBT * 20 + 2000) @(posedge clk);
        c_rdy.fail($sformatf("timeout: %0d of %0d codewords loaded", n_rdy, ncw));
      end
    join_any
    disable fork;
    repeat (5) @(posedge clk);
    @(negedge clk);
    if (llr_we !== 1'b0 || t_last.size() != 0) c_wr.fail("writes left at the end");
    else c_wr.pass();
    for (int v = 0; v < 256; v++) if (!seen[v]) begin
      c_cov.fail($sformatf("int8 value %0d never accepted", $signed(8'(v))));
      break;
    end
    c_cov.pass();
    if (cwait && n_wait == 0) c_cov.fail("credit wait never seen");
    else c_cov.pass();
    if (!tput) c_tput.pass();
    $display("tb_llr_load: codewords %0d, words %0d, lane values %0d, credit wait cycles %0d", n_rdy, n_rdy * NB * D,
             n_lanes, n_wait);
    gd_close(g);
    void'(tb_final_report('{c_wr, c_tim, c_rdy, c_ev, c_cred, c_tput, c_cov}));
    $finish;
  end
endmodule
