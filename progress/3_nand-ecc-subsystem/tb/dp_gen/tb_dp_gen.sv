// tb_dp_gen: dp_gen (rtl/l1/dp_gen.sv, N4-13) against the golden frame message and generator state through DPI
// (gd_rng_words, gd_rng_state), docs/spec/fer_arch.md 2.2, 6.1.
//
// Runs: random seed, first stream f0 (some near 2^64 - 1 so that the stream wraps), nfr (0, 1, random up to +NFMAX),
// zero (+PZ percent). Per run the TB starts the DUT (start_i one cycle, inputs random otherwise) and takes outputs with
// m_ready_i / s_ready_i at +PM / +PS percent per cycle. Some runs (+PSTOP percent) raise stop_i at a random cycle and
// hold it to the end of the run; some (+PAB percent) are aborted at a random cycle; some (+PRST percent) are cut by a
// new start_i while running. A run ends when fin_o = 1 (or with the abort / restart).
// Expected (frame f of the run, stream f0 + f mod 2^64):
//   state = gd_rng_state(seed, f0 + f, zero ? 0 : K / 32), first
//   message beat b = {word 2b+1, word 2b} of gd_rng_words(seed, f0 + f, K / 32) (0 when zero), KB = K / 64 beats
// Checks (negedge): every state and beat in order; m_* / s_* held while not accepted; the state of frame f before its
// first beat, and not before frame f - 2's last beat (stage A runs at most one frame ahead); without stop: exactly nfr frames; with stop: every frame whose
// state came out is completed and at most 2 more states (one frame in the generator, one seeding) come out after
// stop_i was raised; fin_o = 1 only when
// no further output follows (checked by 3 x LATENCY quiet cycles with both readies 1 after fin_o); busy_o = !fin_o;
// after an abort no valid output and fin_o = 1 from the next cycle.
// +MEAS=1: one run with both readies 1, zero 0 and nfr +NMEAS: frame spacing (first beats) = max(LATENCY + 1,
// KB + 3) and start -> first beat = LATENCY + KB + 5 (LATENCY = sm_seed latency 5 * 64 / DW + 1).
// Watchdog: no output handshake for 20,000 cycles while fin_o = 0 ends the run (TB_TIMEOUT).
// Plusargs: +SEED +NRUN +NFMAX +PM +PS +PZ +PSTOP +PAB +PRST +MEAS +NMEAS.
`timescale 1ns / 1ps
module tb_dp_gen #(
  parameter int DW = 16
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::K;

  localparam int KB = K / 64, NWD = K / 32, LAT = 5 * (64 / DW) + 1;
  localparam int SPC = (LAT + 1 > KB + 3) ? LAT + 1 : KB + 3, LAT0 = LAT + KB + 5;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic         start = 1'b0, zero = 1'b0, stop = 1'b0, abort = 1'b0, m_ready = 1'b0, s_ready = 1'b0;
  logic [63:0]  seed = '0, f0 = '0;
  logic [31:0]  nfr = '0;
  logic         m_valid, s_valid, fin, busy;
  logic [63:0]  m_data;
  logic [127:0] s_data;

  dp_gen #(.K(K), .DW(DW)) dut (
    .clk, .rst_n, .start_i (start), .seed_i (seed), .f0_i (f0), .nfr_i (nfr), .zero_i (zero), .stop_i (stop),
    .abort_i (abort), .m_valid_o (m_valid), .m_ready_i (m_ready), .m_data_o (m_data), .s_valid_o (s_valid),
    .s_ready_i (s_ready), .s_data_o (s_data), .fin_o (fin), .busy_o (busy));

  tb_checker c_msg = new("message"), c_st = new("state"), c_proto = new("protocol"), c_meas = new("cycles");
  int pm = 80, ps = 80;
  bit hold_rdy = 0;                       // force both readies 1 (fin quiet check, MEAS)
  always @(posedge clk) begin
    m_ready <= hold_rdy || ($urandom_range(99) < pm);
    s_ready <= hold_rdy || ($urandom_range(99) < ps);
  end

  // ---- run under test (set by the stimulus, read by the monitor)
  longint unsigned r_seed, r_f0;
  int              r_nfr, r_zero;
  bit              r_act = 0, r_stop = 0;
  int              mf = 0, mb = 0, sf = 0, f_at_stop = -1;   // frame / beat of the next beat, next state's frame
                                                             // f_at_stop: states out when stop_i was raised
  longint          cyc = 0, last_prog = 0;
  longint          t_start, t_beat0[$];
  int unsigned     w[];
  int              w_f = -1;
  int              n_beats = 0, n_states = 0, n_runs = 0;

  function automatic void words_of(int f);
    if (w_f == f) return;
    w = new[NWD];
    void'(gd_rng_words(r_seed, r_f0 + longint'(f), w, NWD));
    w_f = f;
  endfunction

  function automatic logic [127:0] state_of(int f);
    int unsigned s[];
    s = new[4];
    void'(gd_rng_state(r_seed, r_f0 + longint'(f), r_zero ? 0 : NWD, s));
    return {s[3], s[2], s[1], s[0]};
  endfunction

  bit          pm_q = 0, ps_q = 0;
  logic [63:0] pm_d;
  logic [127:0] ps_d;
  always @(negedge clk) if (rst_n) begin
    cyc++;
    // held outputs
    if (pm_q) begin
      if (m_valid === 1'b1 && m_data === pm_d) c_proto.pass();
      else c_proto.fail($sformatf("cycle %0d: message beat changed while not accepted", cyc));
    end
    if (ps_q) begin
      if (s_valid === 1'b1 && s_data === ps_d) c_proto.pass();
      else c_proto.fail($sformatf("cycle %0d: state changed while not accepted", cyc));
    end
    // (a start_i or abort_i sampled at the end of this cycle drops the outputs: no hold requirement)
    pm_q = m_valid === 1'b1 && m_ready === 1'b0 && start !== 1'b1 && abort !== 1'b1;
    pm_d = m_data;
    ps_q = s_valid === 1'b1 && s_ready === 1'b0 && start !== 1'b1 && abort !== 1'b1;
    ps_d = s_data;
    if (busy !== !fin) c_proto.fail($sformatf("cycle %0d: busy_o %b fin_o %b", cyc, busy, fin));
    // beats
    if (m_valid === 1'b1 && m_ready === 1'b1) begin
      last_prog = cyc;
      if (!r_act) c_proto.fail($sformatf("cycle %0d: message beat outside a run", cyc));
      else begin
        automatic logic [63:0] e;
        if (mf >= sf) c_proto.fail($sformatf("cycle %0d: beat of frame %0d, %0d states out", cyc, mf, sf));
        if (mf >= r_nfr) c_proto.fail($sformatf("cycle %0d: beat of frame %0d, nfr %0d", cyc, mf, r_nfr));
        if (mb == 0) t_beat0.push_back(cyc);
        if (r_zero) e = '0;
        else begin
          words_of(mf);
          e = {w[2 * mb + 1], w[2 * mb]};
        end
        if (m_data === e) c_msg.pass();
        else c_msg.fail($sformatf("run %0d frame %0d beat %0d: %h, expected %h", n_runs, mf, mb, m_data, e));
        n_beats++;
        if (mb == KB - 1) begin mb = 0; mf++; end
        else mb++;
      end
    end
    if (s_valid === 1'b1 && s_ready === 1'b1) begin
      last_prog = cyc;
      if (!r_act) c_proto.fail($sformatf("cycle %0d: state outside a run", cyc));
      else begin
        automatic logic [127:0] e = state_of(sf);
        if (!((mf == sf && mb == 0) || mf == sf - 1))
          c_proto.fail($sformatf("cycle %0d: state of frame %0d at beat %0d of frame %0d", cyc, sf, mb, mf));
        if (sf >= r_nfr) c_proto.fail($sformatf("cycle %0d: state of frame %0d, nfr %0d", cyc, sf, r_nfr));
        if (r_stop && sf > f_at_stop + 1)
          c_proto.fail($sformatf("cycle %0d: state of frame %0d after stop (%0d states out at stop)", cyc, sf, f_at_stop));
        if (s_data === e) c_st.pass();
        else c_st.fail($sformatf("run %0d frame %0d state %h, expected %h", n_runs, sf, s_data, e));
        n_states++;
        sf++;
      end
    end
    if (fin !== 1'b1 && cyc - last_prog > 20000) begin
      c_proto.fail($sformatf("TB_TIMEOUT cycle %0d: no output for 20000 cycles while fin_o = 0", cyc));
      void'(tb_final_report('{c_msg, c_st, c_proto}));
      $finish;
    end
  end

  // start a run (start_i one cycle; the monitor run variables switch at that cycle's negedge region via r_act)
  task automatic run_start(longint unsigned sd, longint unsigned f, int n, int z);
    @(posedge clk);
    start <= 1'b1;
    seed  <= sd;
    f0    <= f;
    nfr   <= 32'(n);
    zero  <= z[0];
    @(posedge clk);
    // the DUT sampled start_i at this posedge: the monitor switches to the new run from this cycle (the previous
    // cycle's outputs, checked at its negedge, still belonged to the old run); cyc = the start cycle
    r_seed = sd; r_f0 = f; r_nfr = n; r_zero = z; r_act = 1; r_stop = 0; f_at_stop = -1;
    mf = 0; mb = 0; sf = 0; w_f = -1;
    t_start = cyc;
    n_runs++;
    start <= 1'b0;
    seed  <= {$urandom, $urandom};
    f0    <= {$urandom, $urandom};
    nfr   <= $urandom;
    zero  <= $urandom_range(1);
  endtask

  // wait for fin_o (watchdog in the monitor), then check that nothing follows
  task automatic run_finish(bit expect_all);
    @(negedge clk);
    while (fin !== 1'b1) @(negedge clk);
    hold_rdy = 1;
    repeat (3 * LAT + KB + 4) @(negedge clk);
    if (mb == 0 && mf == sf) c_proto.pass();   // every frame whose state came out has all its beats
    else c_proto.fail($sformatf("run %0d: ends inside a frame (beat %0d of frame %0d, %0d states)", n_runs, mb, mf, sf));
    if (expect_all) begin
      if (sf == r_nfr) c_proto.pass();
      else c_proto.fail($sformatf("run %0d: %0d frames, nfr %0d", n_runs, sf, r_nfr));
    end else if (sf <= r_nfr) c_proto.pass();
    else c_proto.fail($sformatf("run %0d (stopped): %0d frames > nfr %0d", n_runs, sf, r_nfr));
    hold_rdy = 0;
    r_act = 0;
  endtask

  initial begin
    automatic int nrun = 40, nfmax = 6, pz = 15, pstop = 20, pab = 10, prst = 10, meas = 0, nmeas = 6, sd;
    sd = tb_seed_from_plusarg();
    void'($value$plusargs("NRUN=%d", nrun));
    void'($value$plusargs("NFMAX=%d", nfmax));
    void'($value$plusargs("PM=%d", pm));
    void'($value$plusargs("PS=%d", ps));
    void'($value$plusargs("PZ=%d", pz));
    void'($value$plusargs("PSTOP=%d", pstop));
    void'($value$plusargs("PAB=%d", pab));
    void'($value$plusargs("PRST=%d", prst));
    void'($value$plusargs("MEAS=%d", meas));
    void'($value$plusargs("NMEAS=%d", nmeas));
    $display("tb_dp_gen: code %s K %0d KB %0d DW %0d LATENCY %0d SPC %0d | seed %0d nrun %0d nfmax %0d pm %0d ps %0d pz %0d pstop %0d pab %0d prst %0d meas %0d",
             CODE_NAME, K, KB, DW, LAT, SPC, sd, nrun, nfmax, pm, ps, pz, pstop, pab, prst, meas);
    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    // fin_o after reset
    @(negedge clk);
    if (fin === 1'b1 && m_valid === 1'b0 && s_valid === 1'b0) c_proto.pass();
    else c_proto.fail("after reset: fin_o 0 or an output valid");
    for (int r = 0; r < nrun; r++) begin
      automatic int kind = $urandom_range(99), n, z = $urandom_range(99) < pz;
      automatic longint unsigned f = ($urandom_range(4) == 0) ? 64'hFFFF_FFFF_FFFF_FFFF - $urandom_range(3)
                                                               : {$urandom, $urandom};
      n = (r % 7 == 3) ? 0 : (r % 7 == 5) ? 1 : $urandom_range(1, nfmax);
      run_start({$urandom, $urandom}, f, n, z);
      if (kind < pstop) begin
        repeat ($urandom_range(1, (n + 1) * (SPC + 4))) @(posedge clk);
        stop <= 1'b1;
        @(negedge clk);
        #1;                                       // after the monitor of this cycle
        r_stop = 1;
        f_at_stop = sf;                           // states out so far: frames 0 .. sf - 1
        run_finish(0);
        @(posedge clk);
        stop <= 1'b0;
      end else if (kind < pstop + pab) begin
        repeat ($urandom_range(1, (n + 1) * (SPC + 4))) @(posedge clk);
        abort <= 1'b1;
        @(posedge clk);
        abort <= 1'b0;
        @(negedge clk);
        r_act = 0;
        repeat (3 * LAT + KB + 4) begin
          if (fin === 1'b1 && m_valid === 1'b0 && s_valid === 1'b0) c_proto.pass();
          else c_proto.fail($sformatf("cycle %0d: after abort fin_o %b m_valid %b s_valid %b", cyc, fin, m_valid, s_valid));
          @(negedge clk);
        end
      end else if (kind < pstop + pab + prst) begin
        repeat ($urandom_range(1, (n + 1) * (SPC + 4))) @(posedge clk);
        // new start cuts the run: outputs of the old run must stop at once (checked as "outside a run" by the monitor
        // being switched to the new run: any old-run beat would mismatch the new run's frame 0)
      end else run_finish(1);
    end
    if (r_act) run_finish(1);
    if (meas) begin
      automatic int k0 = t_beat0.size(), bad = 0;
      hold_rdy = 1;
      run_start({$urandom, $urandom}, {$urandom, $urandom}, nmeas, 0);
      run_finish(1);
      for (int k = k0 + 1; k < k0 + nmeas; k++)
        if (t_beat0[k] - t_beat0[k - 1] == SPC) c_meas.pass();
        else c_meas.fail($sformatf("frame %0d: first beat %0d cycles after the previous frame's, expected %0d", k - k0,
                                   t_beat0[k] - t_beat0[k - 1], SPC));
      if (t_beat0[k0] - t_start == LAT0) c_meas.pass();
      else c_meas.fail($sformatf("start -> first beat %0d cycles, expected %0d", t_beat0[k0] - t_start, LAT0));
      $display("MEAS frame spacing %0d (expected %0d), start -> first beat %0d (expected %0d)",
               t_beat0[k0 + 1] - t_beat0[k0], SPC, t_beat0[k0] - t_start, LAT0);
    end
    $display("STATS runs %0d, beats %0d, states %0d, cycles %0d", n_runs, n_beats, n_states, cyc);
    begin
      automatic tb_checker l[$] = '{c_msg, c_st, c_proto};
      if (meas) l.push_back(c_meas);
      void'(tb_final_report(l));
    end
    $finish;
  end
endmodule
