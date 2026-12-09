// tb_xo_gen: xo_gen (rtl/l0/xo_gen.sv, N4-12) against the golden xoshiro128** stream (gd_rng_words, gd_rng_state)
// through DPI, docs/spec/ip5_arch.md 3.1, 6.
//
// Sequences: each loads the golden state after rng_seed(seed, stream) and `skip` words (gd_rng_state, skip 0 .. 40)
// and advances A times (1 .. +MAXADV); the words of advance a must be golden words skip + NW a .. skip + NW a + NW - 1
// (gd_rng_words). Load modes, random per sequence: load together with the first advance (ld_i + adv_i, the chan_emu
// frame start), or load alone some idle cycles before. +PLD percent of the sequences first load a junk state that is
// overridden by the real load (load-only, then the real load). Advance cycles: probability +PADV percent per cycle.
// Directed first: state {1, 2, 3, 4} whose first outputs are 0x2d00, 0x0, 0x5a7080, 0x4389d80 (numeric.md 2, an
// independent Python computation recorded there), checked as constants.
// Checks (negedge): wv_o exactly LATENCY = NW / WPS + 1 cycles after every advance and never otherwise; every word of
// every advance (w_o) against the golden; w_o held while no new advance arrives (spot check one cycle later).
// Watchdog: an advance outstanding for 1,000 cycles without wv_o ends the run (TB_TIMEOUT).
// Plusargs: +SEED +NSEQ +MAXADV +PADV +PLD.
`timescale 1ns / 1ps
module tb_xo_gen #(
  parameter int NW  = 20,
  parameter int WPS = 4
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;

  localparam int LATENCY = NW / WPS + 1;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic             ld = 1'b0, adv = 1'b0;
  logic [127:0]     ld_st = '0;
  logic             wv;
  logic [NW*32-1:0] w;

  xo_gen #(.NW(NW), .WPS(WPS)) dut (.clk, .rst_n, .ld_i (ld), .ld_st_i (ld_st), .adv_i (adv), .wv_o (wv), .w_o (w));

  tb_checker c_word = new("words"), c_time = new("timing");
  longint cyc = 0, n_words = 0, n_adv = 0;

  typedef struct { int unsigned w[]; bit m[]; longint t; } exp_t;
  exp_t exp_q[$];

  // monitor
  logic [NW*32-1:0] w_prev;
  bit               chk_hold = 0;
  always @(negedge clk) if (rst_n) begin
    cyc++;
    if (chk_hold && wv !== 1'b1) begin
      if (w === w_prev) c_word.pass(); else c_word.fail($sformatf("cycle %0d: w_o changed without a new advance", cyc));
    end
    chk_hold = 0;
    if (wv === 1'b1) begin
      if (exp_q.size() == 0) c_time.fail($sformatf("cycle %0d: wv_o without an advance", cyc));
      else begin
        automatic exp_t e = exp_q.pop_front();
        if (cyc - e.t == LATENCY) c_time.pass();
        else c_time.fail($sformatf("cycle %0d: words %0d cycles after the advance, expected %0d", cyc, cyc - e.t, LATENCY));
        for (int t = 0; t < NW; t++)
          if (e.m[t]) begin
            n_words++;
            if (w[32 * t +: 32] === e.w[t]) c_word.pass();
            else c_word.fail($sformatf("advance %0d word %0d: %h, expected %h", n_adv, t, w[32 * t +: 32], e.w[t]));
          end
        n_adv++;
      end
      w_prev   = w;
      chk_hold = $urandom_range(3) == 0;
    end else if (exp_q.size() != 0 && cyc - exp_q[0].t > 1000) begin
      c_time.fail($sformatf("TB_TIMEOUT cycle %0d: no wv_o for an advance of cycle %0d", cyc, exp_q[0].t));
      void'(tb_final_report('{c_word, c_time}));
      $finish;
    end
  end

  int padv = 60, pld = 20;

  // one cycle of drive at posedge; e (if an advance) recorded with the negedge cycle number of this cycle
  task automatic drive(bit l, logic [127:0] st, bit a, int unsigned ew[], bit em[]);
    @(posedge clk);
    ld    <= l;
    ld_st <= l ? st : {$urandom, $urandom, $urandom, $urandom};
    adv   <= a;
    if (a) begin
      exp_t e;
      e.w = ew;
      e.m = em;
      e.t = cyc + 1;      // the negedge of this cycle increments cyc first
      exp_q.push_back(e);
    end
  endtask

  task automatic idle(int n);
    repeat (n) drive(0, '0, 0, {}, {});
  endtask

  function automatic logic [127:0] pack(int unsigned s[]);
    return {s[3], s[2], s[1], s[0]};
  endfunction

  // run A advances from state st whose words are g[0 .. NW A - 1] (mask m), load mode lm
  task automatic seq(logic [127:0] st, int unsigned g[], bit m[], int A, int lm);
    for (int a = 0; a < A; a++) begin
      int unsigned ew[];
      bit em[];
      ew = new[NW];
      em = new[NW];
      for (int t = 0; t < NW; t++) begin ew[t] = g[NW * a + t]; em[t] = m[NW * a + t]; end
      if (a == 0 && lm == 0) drive(1, st, 1, ew, em);          // load with the first advance
      else begin
        if (a == 0) begin                                     // load alone, then idle, then advance
          drive(1, st, 0, {}, {});
          idle($urandom_range(3));
        end
        while ($urandom_range(99) >= padv) idle(1);
        drive(0, '0, 1, ew, em);
      end
    end
  endtask

  initial begin
    automatic int nseq = 200, maxadv = 8, seed;
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("NSEQ=%d", nseq));
    void'($value$plusargs("MAXADV=%d", maxadv));
    void'($value$plusargs("PADV=%d", padv));
    void'($value$plusargs("PLD=%d", pld));
    $display("tb_xo_gen: NW %0d WPS %0d LATENCY %0d | seed %0d nseq %0d maxadv %0d padv %0d pld %0d", NW, WPS, LATENCY,
             seed, nseq, maxadv, padv, pld);
    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    // directed: state {1, 2, 3, 4}
    begin
      automatic int A = (4 + NW - 1) / NW;
      int unsigned g[];
      bit m[];
      int unsigned k4[4];
      k4 = '{32'h2d00, 32'h0, 32'h5a7080, 32'h4389d80};
      g = new[NW * A];
      m = new[NW * A];
      foreach (g[i]) begin g[i] = (i < 4) ? k4[i] : 0; m[i] = i < 4; end
      seq({32'd4, 32'd3, 32'd2, 32'd1}, g, m, A, 0);
      idle(LATENCY + 2);
    end
    for (int q = 0; q < nseq; q++) begin
      automatic longint unsigned sd = {$urandom, $urandom}, sm = (q % 4 == 0) ? 64'(q) : {$urandom, $urandom};
      automatic int skip = $urandom_range(40), A = $urandom_range(1, maxadv), lm = $urandom_range(1);
      int unsigned s[], gw[], g[];
      bit m[];
      s  = new[4];
      gw = new[skip + NW * A];
      g  = new[NW * A];
      m  = new[NW * A];
      if (gd_rng_state(sd, sm, skip, s) != 0) $fatal(1, "TB_GOLDEN gd_rng_state");
      if (gd_rng_words(sd, sm, gw, skip + NW * A) != skip + NW * A) $fatal(1, "TB_GOLDEN gd_rng_words");
      foreach (g[i]) begin g[i] = gw[skip + i]; m[i] = 1; end
      if ($urandom_range(99) < pld) drive(1, {$urandom, $urandom, $urandom, $urandom}, 0, {}, {});
      seq(pack(s), g, m, A, lm);
      if ($urandom_range(3) == 0) idle($urandom_range(LATENCY + 2));
    end
    idle(LATENCY + 3);
    $display("STATS advances %0d, words compared %0d, cycles %0d", n_adv, n_words, cyc);
    if (exp_q.size() == 0) c_time.pass(); else c_time.fail("advances without words at the end");
    void'(tb_final_report('{c_word, c_time}));
    $finish;
  end
endmodule
