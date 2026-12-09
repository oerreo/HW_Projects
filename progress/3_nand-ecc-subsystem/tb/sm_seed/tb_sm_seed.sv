// tb_sm_seed: sm_seed (rtl/l0/sm_seed.sv, N4-13) against the golden rng_seed through DPI (gd_rng_state with skip 0),
// docs/spec/fer_arch.md 2.1, 6.1.
//
// Stimulus (posedge): computations started with random (seed, stream); directed values first (0, all ones, single
// high / low bits, 32-bit halves). While a computation runs: restart with new values (+PRS percent per run) or abort
// (+PAB percent per run), at a random cycle of the run; start and abort together in some cycles (start wins). Gaps
// between computations random (0 .. +GAP cycles), including a start in the cycle of done_o.
// Checks (negedge, against what the DUT sampled): done_o exactly LATENCY = 5 * 64 / DW + 1 cycles after the start it
// belongs to and never otherwise (not after an abort or a restarted computation); st_o = golden at done_o and held
// until the next start; busy_o = 1 exactly in the LATENCY - 1 cycles between start and done.
// Watchdog: a computation pending for LATENCY + 20 cycles without done_o, or no completion for 100,000 cycles, ends the
// run (TB_TIMEOUT).
// Plusargs: +SEED +NVEC (completed computations) +PRS +PAB +GAP.
`timescale 1ns / 1ps
module tb_sm_seed #(
  parameter int DW = 16
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;

  localparam int LATENCY = 5 * (64 / DW) + 1;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic         start = 1'b0, abort = 1'b0;
  logic [63:0]  seed = '0, stream = '0;
  logic         busy, done;
  logic [127:0] st;

  sm_seed #(.DW(DW)) dut (.clk, .rst_n, .start_i (start), .seed_i (seed), .stream_i (stream), .abort_i (abort),
                          .busy_o (busy), .done_o (done), .st_o (st));

  tb_checker c_st = new("state"), c_time = new("timing"), c_busy = new("busy");

  function automatic logic [127:0] gold(longint unsigned sd, longint unsigned sm);
    int unsigned s[];
    s = new[4];
    if (gd_rng_state(sd, sm, 0, s) != 0) $fatal(1, "TB_GOLDEN gd_rng_state");
    return {s[3], s[2], s[1], s[0]};
  endfunction

  // ---- monitor (negedge): expectations from what the DUT samples at the next posedge
  longint       cyc = 0, t_pend = -1, last_done = 0;
  logic [127:0] e_pend, held;
  bit           have_held = 0;
  int           n_done = 0, n_start = 0, n_abort = 0, n_restart = 0;
  always @(negedge clk) if (rst_n) begin
    cyc++;
    if (done === 1'b1) begin
      if (t_pend < 0) c_time.fail($sformatf("cycle %0d: done_o without a pending computation", cyc));
      else begin
        if (cyc - t_pend == LATENCY) c_time.pass();
        else c_time.fail($sformatf("cycle %0d: done_o %0d cycles after start, expected %0d", cyc, cyc - t_pend, LATENCY));
        if (st === e_pend) c_st.pass();
        else c_st.fail($sformatf("cycle %0d: st_o %h, expected %h", cyc, st, e_pend));
        t_pend = -1;
      end
      n_done++;
      last_done = cyc;
      held = st;
      have_held = 1;
    end else if (t_pend >= 0 && cyc - t_pend > LATENCY + 20) begin
      c_time.fail($sformatf("TB_TIMEOUT cycle %0d: no done_o %0d cycles after start", cyc, cyc - t_pend));
      void'(tb_final_report('{c_st, c_time, c_busy}));
      $finish;
    end else if (have_held && done !== 1'b1) begin
      if (st === held) c_st.pass();
      else c_st.fail($sformatf("cycle %0d: st_o changed without done_o", cyc));
    end
    if (busy === ((t_pend >= 0) && cyc - t_pend >= 1 && cyc - t_pend <= LATENCY - 1)) c_busy.pass();
    else c_busy.fail($sformatf("cycle %0d: busy_o %b (pending start at %0d)", cyc, busy, t_pend));
    if (cyc - last_done > 100000) begin
      c_time.fail($sformatf("TB_TIMEOUT cycle %0d: no completion for 100000 cycles", cyc));
      void'(tb_final_report('{c_st, c_time, c_busy}));
      $finish;
    end
    // this cycle's inputs
    if (start === 1'b1) begin
      if (t_pend >= 0) n_restart++;
      t_pend = cyc;
      e_pend = gold(seed, stream);
      n_start++;
    end else if (abort === 1'b1) begin
      if (t_pend >= 0) n_abort++;
      t_pend = -1;
    end
  end

  initial begin
    automatic int nvec = 2000, prs = 5, pab = 5, gap = 3, seedv;
    automatic longint unsigned dsd[$] = '{64'h0, 64'hFFFF_FFFF_FFFF_FFFF, 64'h1, 64'h8000_0000_0000_0000,
                                          64'h0000_0000_FFFF_FFFF, 64'hFFFF_FFFF_0000_0000, 64'h0, 64'h9E37_79B9_7F4A_7C15};
    automatic longint unsigned dsm[$] = '{64'h0, 64'hFFFF_FFFF_FFFF_FFFF, 64'h0, 64'h8000_0000_0000_0000,
                                          64'hFFFF_FFFF_0000_0000, 64'h1, 64'hFFFF_FFFF_FFFF_FFFF, 64'h0};
    seedv = tb_seed_from_plusarg();
    void'($value$plusargs("NVEC=%d", nvec));
    void'($value$plusargs("PRS=%d", prs));
    void'($value$plusargs("PAB=%d", pab));
    void'($value$plusargs("GAP=%d", gap));
    $display("tb_sm_seed: DW %0d LATENCY %0d | seed %0d nvec %0d prs %0d pab %0d gap %0d", DW, LATENCY, seedv, nvec,
             prs, pab, gap);
    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    @(posedge clk);
    for (int v = 0; n_done < nvec; v++) begin
      automatic int mode = $urandom_range(99), k;
      start  <= 1'b1;
      abort  <= ($urandom_range(9) == 0);     // start and abort together: start wins
      seed   <= (v < dsd.size()) ? dsd[v] : {$urandom, $urandom};
      stream <= (v < dsm.size()) ? dsm[v] : (($urandom_range(3) == 0) ? 64'($urandom_range(1000)) : {$urandom, $urandom});
      @(posedge clk);
      start <= 1'b0;
      abort <= 1'b0;
      seed  <= {$urandom, $urandom};
      stream <= {$urandom, $urandom};
      if (mode < prs || mode >= 100 - pab) begin
        // restart or abort at a random cycle of the run
        k = $urandom_range(LATENCY - 1);
        repeat (k) @(posedge clk);
        if (mode < prs) begin
          start  <= 1'b1;
          seed   <= {$urandom, $urandom};
          stream <= {$urandom, $urandom};
          @(posedge clk);
          start <= 1'b0;
        end else begin
          abort <= 1'b1;
          @(posedge clk);
          abort <= 1'b0;
          repeat ($urandom_range(gap)) @(posedge clk);
          continue;
        end
      end
      // wait for done (watched by the monitor), then a random gap. Gap 0: the next start in the done_o cycle (at a
      // posedge, cyc = the number of the previous cycle; the done cycle is t_pend + LATENCY).
      k = $urandom_range(gap);
      if (k == 0) while (t_pend >= 0 && cyc != t_pend + LATENCY - 1) @(posedge clk);
      else begin
        while (t_pend >= 0) @(posedge clk);
        repeat (k - 1) @(posedge clk);
      end
    end
    repeat (LATENCY + 5) @(posedge clk);
    $display("STATS starts %0d, completed %0d, restarts %0d, aborts %0d, cycles %0d", n_start, n_done, n_restart,
             n_abort, cyc);
    void'(tb_final_report('{c_st, c_time, c_busy}));
    $finish;
  end
endmodule
