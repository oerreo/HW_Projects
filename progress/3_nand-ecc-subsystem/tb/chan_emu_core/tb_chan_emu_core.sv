// tb_chan_emu_core: chan_emu_core (rtl/l2/chan_emu_core.sv, N4-12) against the golden channel frame g_frame
// (gd_frame) through DPI, frame by frame bit-exact, docs/spec/ip5_arch.md 2, 5, 6.
//
// Segments, each with one table loaded while the core is idle (idle_o = 1; tables through tw_*, then cfg_*):
//   golden  TLC channel from a list (page, grid points G, step, alpha -> npt 15 .. 63). Frame = gd_frame(g, h, seed,
//           stream, zero_cw): the TB sends the frame's generator state after the message words (gd_rng_state with
//           skip = zero_cw ? 0 : ceil(K / 32)) on the state channel and the codeword cw as NOB input beats (bits
//           beyond N in the last beat random); expected cells = the frame's q (golden). The TB also checks the golden
//           itself: q_i = gd_ch_q(h, cw_i, word 2 i, word 2 i + 1) with the words of gd_rng_words (c_gold).
//   table   random non-decreasing table (ties, runs of 0 and 2^32 - 1), npt 0 .. 63, ob 0 .. 2, random state_of;
//           cells = random bits (also all 0 / all 1); expected q = the count definition on the golden words
//           (gd_rng_words of the frame's (seed, stream) after skip words).
// Streams: state valid with probability +PST percent, input beats +PIN percent (junk while idle), out_ready +POUT
// percent. Inputs change at posedge, checks at negedge.
// Checks per output beat: the 10 cells against the expected frame (cells beyond N 0, [63:60] 0), out_last_o on the
// last beat (NQB = ceil(N / 10) beats per frame); no beat without an open frame; output held under backpressure;
// idle_o = 0 while a frame is partly accepted. Counts: frames, beats, cells compared.
// +MEAS=1: afterwards +NMEAS frames with PIN = PST = POUT = 100 and the states sent ahead: the first output beats of
// consecutive frames must be NGR = ceil(N / G) cycles apart (one group per cycle) and the first output beat of the
// first frame must come LAT0 = R + XL + LL + 1 cycles after its first input beat (ip5_arch.md 4).
// Watchdog: no handshake on any stream for 20,000 cycles while work is pending or the core is not idle ends the run
// (TB_TIMEOUT).
// Plusargs: +SEED +NSEG +NFMAX (frames per segment) +PIN +PST +POUT +PZ (percent zero_cw frames) +MEAS +NMEAS.
`timescale 1ns / 1ps
module tb_chan_emu_core #(
  parameter int G   = 10,
  parameter int WPS = ((2 * G) % 4 == 0) ? 4 : (((2 * G) % 5 == 0) ? 5 : 2 * G),
  parameter int OFD = 16
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::N, ldpc_code_pkg::K;

  localparam int NOB = (N + 63) / 64, NQB = (N + 9) / 10, NGR = (N + G - 1) / G, R = 10 / G;
  localparam int XL = 2 * G / WPS + 1, LL = 7, LAT0 = R + XL + LL + 1, SKIP = (K + 31) / 32;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic [5:0]   npt = '0;
  logic [1:0]   ob = '0;
  logic [23:0]  sof = '0;
  logic         tw_en = 1'b0, st_valid = 1'b0, in_valid = 1'b0, out_ready = 1'b0;
  logic [2:0]   tw_s = '0;
  logic [5:0]   tw_j = '0;
  logic [31:0]  tw_d = '0;
  logic [127:0] st = '0;
  logic [63:0]  in_data = '0;
  logic         st_ready, in_ready, out_valid, out_last, idle;
  logic [63:0]  out_data;

  chan_emu_core #(.G(G), .WPS(WPS), .OFD(OFD)) dut (
    .clk, .rst_n, .cfg_npt_i (npt), .cfg_ob_i (ob), .cfg_sof_i (sof), .tw_en_i (tw_en), .tw_s_i (tw_s),
    .tw_j_i (tw_j), .tw_d_i (tw_d), .st_valid_i (st_valid), .st_ready_o (st_ready), .st_i (st),
    .in_valid_i (in_valid), .in_ready_o (in_ready), .in_data_i (in_data), .out_valid_o (out_valid),
    .out_ready_i (out_ready), .out_data_o (out_data), .out_last_o (out_last), .idle_o (idle));

  tb_checker c_q = new("frame_cells"), c_gold = new("golden_self"), c_proto = new("protocol"), c_meas = new("cycles");
  chandle g;
  int     pin = 80, pst = 80, pout = 80;
  longint cyc = 0, n_cells = 0, n_obeats = 0, n_frames = 0, n_ibeats = 0;

  typedef byte bytes_t[];
  bytes_t      exp_f[$];        // expected q of the frames, oldest first
  logic [127:0] st_src[$];      // states to send
  logic [63:0]  bt_src[$];      // input beats to send
  longint       t_in0[$], t_out0[$];

  // ---------------------------------------------------------------------------------------------
  // drivers (posedge)
  // ---------------------------------------------------------------------------------------------
  always @(posedge clk) out_ready <= ($urandom_range(99) < pout);

  bit st_hs_n = 0, in_hs_n = 0;      // handshake seen at the last negedge
  always @(posedge clk) if (rst_n) begin
    if (st_hs_n) void'(st_src.pop_front());
    if (!st_valid || st_hs_n) begin
      if (st_src.size() != 0 && $urandom_range(99) < pst) begin
        st_valid <= 1'b1;
        st       <= st_src[0];
      end else begin
        st_valid <= 1'b0;
        st       <= {$urandom, $urandom, $urandom, $urandom};
      end
    end
    if (in_hs_n) void'(bt_src.pop_front());
    if (!in_valid || in_hs_n) begin
      if (bt_src.size() != 0 && $urandom_range(99) < pin) begin
        in_valid <= 1'b1;
        in_data  <= bt_src[0];
      end else begin
        in_valid <= 1'b0;
        in_data  <= {$urandom, $urandom};
      end
    end
  end

  // ---------------------------------------------------------------------------------------------
  // monitors (negedge)
  // ---------------------------------------------------------------------------------------------
  localparam longint WDOG = 20000;
  longint last_prog = 0;
  int     ob_i = 0, ib_i = 0;
  bit     pend_q = 0;
  logic [64:0] pend_d;
  always @(negedge clk) if (rst_n) begin
    cyc++;
    st_hs_n = st_valid === 1'b1 && st_ready === 1'b1;
    in_hs_n = in_valid === 1'b1 && in_ready === 1'b1;
    // watchdog
    if (st_hs_n || in_hs_n || (out_valid === 1'b1 && out_ready === 1'b1)) last_prog = cyc;
    else if ((exp_f.size() != 0 || st_src.size() != 0 || bt_src.size() != 0 || idle !== 1'b1) && cyc - last_prog > WDOG) begin
      c_proto.fail($sformatf("TB_TIMEOUT cycle %0d: no handshake for %0d cycles (%0d frames open)", cyc, WDOG,
                             exp_f.size()));
      void'(tb_final_report('{c_q, c_gold, c_proto, c_meas}));
      $finish;
    end
    // held output
    if (pend_q) begin
      if (out_valid === 1'b1 && {out_last, out_data} === pend_d) c_proto.pass();
      else c_proto.fail($sformatf("cycle %0d: output changed while out_ready_i = 0", cyc));
    end
    pend_q = out_valid === 1'b1 && out_ready === 1'b0;
    pend_d = {out_last, out_data};
    // input beats (idle_o checked with the beats accepted before this cycle)
    if (ib_i != 0) begin
      if (idle === 1'b0) c_proto.pass();
      else c_proto.fail($sformatf("cycle %0d: idle_o = 1 inside a frame (%0d beats accepted)", cyc, ib_i));
    end
    if (in_hs_n) begin
      if (ib_i == 0) t_in0.push_back(cyc);
      ib_i = (ib_i == NOB - 1) ? 0 : ib_i + 1;
      n_ibeats++;
    end
    // output beats
    if (out_valid === 1'b1 && out_ready === 1'b1) begin
      if (exp_f.size() == 0) c_q.fail($sformatf("cycle %0d: output beat without an open frame", cyc));
      else begin
        automatic logic [63:0] e = '0;
        automatic bit lst = ob_i == NQB - 1;
        for (int l = 0; l < 10; l++) if (10 * ob_i + l < N) e[6 * l +: 6] = 6'(exp_f[0][10 * ob_i + l]);
        if (ob_i == 0) t_out0.push_back(cyc);
        if (out_data === e && out_last === lst) c_q.pass();
        else c_q.fail($sformatf("frame %0d beat %0d: data %h last %b, expected %h last %b", n_frames, ob_i, out_data,
                                out_last, e, lst));
        n_obeats++;
        if (lst) begin
          n_cells += N;
          n_frames++;
          void'(exp_f.pop_front());
          ob_i = 0;
        end else ob_i++;
      end
    end
  end

  // ---------------------------------------------------------------------------------------------
  // tables and frames
  // ---------------------------------------------------------------------------------------------
  logic [31:0] tab [8][63];
  int          c_npt, c_ob;
  logic [23:0] c_sof;

  function automatic int qdef(bit b, logic [31:0] r, logic [31:0] uu);
    int i = (c_ob == 0) ? 0 : (c_ob == 1) ? int'(r[31]) : int'(r[31:30]);
    int s = int'(c_sof[3 * (4 * b + i) +: 3]), n = 0;
    for (int j = 0; j < c_npt; j++) n += (uu >= tab[s][j]) ? 1 : 0;
    return n;
  endfunction

  // wait until everything sent has come out and the core is idle, then load the table and the configuration
  task automatic load();
    while (exp_f.size() != 0 || st_src.size() != 0 || bt_src.size() != 0 || idle !== 1'b1) @(negedge clk);
    for (int s = 0; s < 8; s++)
      for (int j = 0; j < 63; j++) begin
        @(posedge clk);
        tw_en <= 1'b1;
        tw_s  <= 3'(s);
        tw_j  <= 6'(j);
        tw_d  <= tab[s][j];
      end
    @(posedge clk);
    tw_en <= 1'b0;
    npt   <= 6'(c_npt);
    ob    <= 2'(c_ob);
    sof   <= c_sof;
    @(posedge clk);
  endtask

  // queue one frame: state, NOB beats of the bits cw, expected cells q
  task automatic queue_frame(logic [127:0] s, byte cw[], byte q[]);
    for (int b = 0; b < NOB; b++) begin
      logic [63:0] d = {$urandom, $urandom};
      for (int i = 0; i < 64; i++) if (64 * b + i < N) d[i] = cw[64 * b + i][0];
      bt_src.push_back(d);
    end
    st_src.push_back(s);
    exp_f.push_back(q);
  endtask

  function automatic logic [127:0] st_of(longint unsigned sd, longint unsigned sm, int skip);
    int unsigned s[];
    s = new[4];
    if (gd_rng_state(sd, sm, skip, s) != 0) $fatal(1, "TB_GOLDEN gd_rng_state");
    return {s[3], s[2], s[1], s[0]};
  endfunction

  task automatic gold_frame(chandle h, int pz);
    longint unsigned sd = {$urandom, $urandom}, sm = {$urandom, $urandom};
    int zc = $urandom_range(99) < pz, skip;
    byte u[], cw[], q[], l[];
    int unsigned w[];
    u = new[K]; cw = new[N]; q = new[N]; l = new[N];
    skip = zc ? 0 : SKIP;
    if (gd_frame(g, h, sd, sm, zc, u, cw, q, l) != 0) $fatal(1, "TB_GOLDEN gd_frame");
    // golden self-check of the stream position (a sample of cells, every cell for short codes)
    w = new[skip + 2 * N];
    void'(gd_rng_words(sd, sm, w, skip + 2 * N));
    for (int i = 0; i < N; i += (N > 2400) ? 7 : 1)
      if (gd_ch_q(h, cw[i], w[skip + 2 * i], w[skip + 2 * i + 1]) == int'(q[i])) c_gold.pass();
      else c_gold.fail($sformatf("cell %0d: gd_ch_q %0d, gd_frame q %0d", i,
                                 gd_ch_q(h, cw[i], w[skip + 2 * i], w[skip + 2 * i + 1]), q[i]));
    queue_frame(st_of(sd, sm, skip), cw, q);
  endtask

  task automatic table_frame(int kind);
    longint unsigned sd = {$urandom, $urandom}, sm = {$urandom, $urandom};
    int skip = $urandom_range(1) ? SKIP : $urandom_range(300);
    byte cw[], q[];
    int unsigned w[];
    cw = new[N]; q = new[N];
    w = new[skip + 2 * N];
    void'(gd_rng_words(sd, sm, w, skip + 2 * N));
    foreach (cw[i]) cw[i] = (kind == 0) ? 0 : (kind == 1) ? 1 : byte'($urandom_range(1));
    foreach (q[i]) q[i] = byte'(qdef(cw[i][0], w[skip + 2 * i], w[skip + 2 * i + 1]));
    queue_frame(st_of(sd, sm, skip), cw, q);
  endtask

  initial begin
    automatic int nseg = 12, nfmax = 6, pz = 15, meas = 0, nmeas = 8, seed;
    automatic string tlc = "../../data/params/tlc_cui2021.txt";
    automatic int  cpg[6] = '{2, 1, 0, 2, 0, 1};
    automatic int  cg[6]  = '{15, 15, 15, 7, 63, 31};
    automatic real cst[6] = '{2.0, 2.0, 2.0, 1.0, 0.25, 1.0};
    automatic real cal[6] = '{3.0, 2.6, 3.4, 2.8, 3.0, 3.2};
    chandle ch[6];
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("NSEG=%d", nseg));
    void'($value$plusargs("NFMAX=%d", nfmax));
    void'($value$plusargs("PIN=%d", pin));
    void'($value$plusargs("PST=%d", pst));
    void'($value$plusargs("POUT=%d", pout));
    void'($value$plusargs("PZ=%d", pz));
    void'($value$plusargs("MEAS=%d", meas));
    void'($value$plusargs("NMEAS=%d", nmeas));
    g = gd_open($sformatf("../../model/code/qc_%s.txt", CODE_NAME));
    if (g == null) $fatal(1, "DPI_OPEN cannot open the QC table of code %s", CODE_NAME);
    if (gd_info(g, G_N) != N || gd_info(g, G_K) != K) $fatal(1, "TB_CFG golden code size differs");
    $display("tb_chan_emu_core: code %s N %0d K %0d G %0d WPS %0d OFD %0d (NOB %0d NQB %0d NGR %0d R %0d XL %0d LAT0 %0d) | seed %0d nseg %0d nfmax %0d pin %0d pst %0d pout %0d pz %0d meas %0d",
             CODE_NAME, N, K, G, WPS, OFD, NOB, NQB, NGR, R, XL, LAT0, seed, nseg, nfmax, pin, pst, pout, pz, meas);
    foreach (ch[i]) begin
      ch[i] = gd_ch_open(tlc, 30, 3000, cal[i], cpg[i], cg[i], cst[i], 1, 1, 6, 3.0, 15);
      if (ch[i] == null) $fatal(1, "TB_GOLDEN gd_ch_open page %0d G %0d", cpg[i], cg[i]);
    end
    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    for (int sg = 0; sg < nseg + (meas ? 1 : 0); sg++) begin
      automatic bit gold = (sg % 3 != 2) || sg == nseg;
      automatic int ci = (sg == nseg) ? 0 : (sg / 3 * 2 + sg % 3) % 6, nf = $urandom_range(1, nfmax);
      if (gold) begin
        c_npt = gd_ch_info(ch[ci], CH_NPT);
        c_ob  = gd_ch_info(ch[ci], CH_OTHER_BITS);
        for (int b = 0; b < 2; b++)
          for (int i = 0; i < 4; i++) c_sof[3 * (4 * b + i) +: 3] = 3'(gd_ch_state(ch[ci], b, 32'(i) << 30));
        for (int s = 0; s < 8; s++)
          for (int j = 0; j < 63; j++) tab[s][j] = (j < c_npt) ? gd_ch_T(ch[ci], s, j) : $urandom;
      end else begin
        c_npt = (sg % 4 == 2) ? 63 : $urandom_range(63);
        c_ob  = $urandom_range(2);
        c_sof = 24'($urandom);
        for (int s = 0; s < 8; s++) begin
          automatic longint v = ($urandom_range(3) == 0) ? 0 : $urandom_range(32'h0100_0000);
          for (int j = 0; j < 63; j++) begin
            automatic int k = $urandom_range(5);
            v += (k == 0) ? 0 : (k == 1) ? $urandom_range(3) : (k < 4) ? $urandom_range(32'h0800_0000) : $urandom;
            if (v > 64'hFFFF_FFFF) v = 64'hFFFF_FFFF;
            tab[s][j] = 32'(v);
          end
        end
      end
      load();
      if (sg == nseg) begin
        // measurement: everything ready, states queued ahead
        automatic int k0 = t_out0.size(), i0 = t_in0.size(), bad = 0;
        automatic longint dmin = -1, dmax = 0;
        pin = 100; pst = 100; pout = 100;
        for (int f = 0; f < nmeas; f++) gold_frame(ch[ci], 0);
        while (exp_f.size() != 0) @(negedge clk);
        for (int k = k0 + 1; k < k0 + nmeas; k++) begin
          automatic longint d = t_out0[k] - t_out0[k - 1];
          if (dmin < 0 || d < dmin) dmin = d;
          if (d > dmax) dmax = d;
          if (d == NGR) c_meas.pass();
          else c_meas.fail($sformatf("frame %0d: first output beat %0d cycles after the previous frame's, expected %0d",
                                     k - k0, d, NGR));
        end
        if (t_out0[k0] - t_in0[i0] == LAT0) c_meas.pass();
        else c_meas.fail($sformatf("first input beat -> first output beat %0d cycles, expected %0d",
                                   t_out0[k0] - t_in0[i0], LAT0));
        $display("MEAS frame spacing min %0d max %0d (NGR = ceil(N/G) = %0d), first input -> first output %0d (LAT0 %0d)",
                 dmin, dmax, NGR, t_out0[k0] - t_in0[i0], LAT0);
      end else
        for (int f = 0; f < nf; f++) begin
          if (gold) gold_frame(ch[ci], pz);
          else table_frame((f == 0 && sg % 6 == 2) ? 0 : (f == 0 && sg % 6 == 5) ? 1 : 2);
        end
    end
    while (exp_f.size() != 0 && cyc - last_prog <= WDOG) @(negedge clk);
    repeat (5) @(negedge clk);
    $display("STATS frames %0d, input beats %0d, output beats %0d, cells compared %0d, golden self-checks %0d, cycles %0d",
             n_frames, n_ibeats, n_obeats, n_cells, c_gold.n_checks, cyc);
    if (exp_f.size() == 0 && n_ibeats == longint'(n_frames) * NOB) c_proto.pass();
    else c_proto.fail($sformatf("frames left %0d, input beats %0d for %0d frames", exp_f.size(), n_ibeats, n_frames));
    begin
      automatic tb_checker l[$] = '{c_q, c_gold, c_proto};
      if (meas) l.push_back(c_meas);
      void'(tb_final_report(l));
    end
    foreach (ch[i]) gd_ch_close(ch[i]);
    gd_close(g);
    $finish;
  end
endmodule
