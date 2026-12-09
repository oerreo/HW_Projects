// tb_fer_loop: fer_loop (rtl/l3/fer_loop.sv, N4-13) against the frame loop of model/tools/fer.c run through DPI,
// frame by frame, docs/spec/fer_arch.md 3, 6.2.
//
// Golden per run: TLC channel h (gd_ch_open; page, sense levels, alpha from a list), decoder g (gd_cfg: (6, 7, 8), NMS
// 12/16, ITER_MAX, ET, EXACT = the IP1 build). Frame i of a run = gd_frame(g, h, seed, f0 + i, zero) -> cw, llr;
// gd_decode -> hard, iters, ok, synd; nerr = bit errors over the n codeword bits, nei = over the k information bits.
// fer.c counters (frames, fe = nerr > 0, fe_info, undet = ok && nerr > 0, fe_ok, be_info, iters, itmax_ok) with its stop
// rule (after the frame that makes frames = nfr or fe >= max_fe). The TB computes nerr from cw and hard itself; it does
// not use the DUT's rule fe = (nunsat != 0 || nei != 0).
// DUT set-up per run while idle: channel table T[s][j] (gd_ch_T, all 8 x 63 entries through tw_*; entries j >= npt
// random), npt, other bits, state_of (gd_ch_state), LUT[q] = gd_ch_llr(h, q) (format 2 full[q]; q > npt random in
// range), ITER_MAX, ET; then start_i with seed, f0 (some runs near 2^64 - 1: the stream wraps), nfr, max_fe, zero.
// Checks: every fr_valid_o (negedge) against the golden frame fr_idx_o: idx in order, nei, ok, iters, nunsat (= synd),
// fe (= nerr > 0), cnt (the model's stop rule); after done_o all counters equal the model, cnt_range_o = 0, busy_o 0
// from the cycle after the run's end; frames processed: = nfr without stop / max_fe, else counted <= processed <= nfr;
// busy_o = 1 from the cycle after start_i (DUT samples at that posedge) until done_o.
// Run variants: stop_i pulse at a random busy cycle (+PSTOP percent of the runs); max_fe 1 .. 3 (+PMFE percent);
// zero_cw (+PZ percent); nfr 0 in the first run with +NF0=1.
// Internal stall (decoder the bottleneck): the TB counts cycles with the IP5 output valid and not ready
// (u_ce out_valid_o && !out_ready_i) and with the IP3 input valid and not ready; +NEEDSTALL=1 fails a run set
// without IP5 output stall cycles.
// MEAS lines: per run, cycles per frame (cyc_o / frames) and the spacing of consecutive frame results.
// Watchdog: no frame result and no handshake on the internal streams for +WDOG cycles (default 100,000) while a run
// is open (from start_i until done_o, including the wait for done_o with nothing left to send) ends the simulation
// (TB_TIMEOUT).
// +XSEED / +XF0 fix the seed / first stream of every run; +XREF=<8 numbers> compares run 0's counters with the output
// of the native golden binary model/build/fer for the same configuration (model/cfg/fl413a.cfg, fl413b.cfg; sim/tests/fer_loop_s32.cfg).
// Plusargs: +SEED +NRUN +NFMIN +NFMAX +CHS=<list> +ITS=<list> +ETS=<list> +PSTOP +PMFE +PZ +NF0 +NEEDSTALL +WDOG.
`timescale 1ns / 1ps
module tb_fer_loop #(
  parameter int G  = 10,
  parameter int DW = 16
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::N, ldpc_code_pkg::K;

  localparam int W_CH = ldpc_pkg::W_CH, NEW = $clog2(K + 1), CHMAX = (1 << (W_CH - 1)) - 1;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic [63:0]        seed = '0, f0 = '0;
  logic [31:0]        nfr = '0, max_fe = '0;
  logic               zero = 1'b0, tw_en = 1'b0, start = 1'b0, stop = 1'b0;
  logic [5:0]         itmax = 6'd20, npt = '0;
  logic [1:0]         et = 2'd1, ob = '0;
  logic [23:0]        sof = '0;
  logic [64*W_CH-1:0] lut = '0;
  logic [2:0]         tw_s = '0;
  logic [5:0]         tw_j = '0;
  logic [31:0]        tw_d = '0;
  logic               busy, done, fr_valid, fr_ok, fr_fe, fr_cnt;
  logic [31:0]        c_fr, c_fe, c_fei, c_ud, c_ok, c_rg, fr_idx;
  logic [47:0]        c_be, cyc_o;
  logic [39:0]        c_it;
  logic [5:0]         c_itm, fr_iters;
  logic [NEW-1:0]     fr_nei;
  logic [10:0]        fr_nunsat;

  fer_loop #(.G(G), .DW(DW)) dut (
    .clk, .rst_n,
    .cfg_seed_i (seed), .cfg_f0_i (f0), .cfg_nfr_i (nfr), .cfg_max_fe_i (max_fe), .cfg_zero_i (zero),
    .cfg_iter_max_i (itmax), .cfg_et_i (et), .cfg_npt_i (npt), .cfg_ob_i (ob), .cfg_sof_i (sof), .lut_i (lut),
    .tw_en_i (tw_en), .tw_s_i (tw_s), .tw_j_i (tw_j), .tw_d_i (tw_d),
    .start_i (start), .stop_i (stop), .busy_o (busy), .done_o (done),
    .cnt_frames_o (c_fr), .cnt_fe_o (c_fe), .cnt_fe_info_o (c_fei), .cnt_undet_o (c_ud), .cnt_ok_o (c_ok),
    .cnt_be_o (c_be), .cnt_iters_o (c_it), .cnt_itmax_ok_o (c_itm), .cnt_range_o (c_rg), .cyc_o (cyc_o),
    .fr_valid_o (fr_valid), .fr_idx_o (fr_idx), .fr_nei_o (fr_nei), .fr_ok_o (fr_ok), .fr_iters_o (fr_iters),
    .fr_nunsat_o (fr_nunsat), .fr_fe_o (fr_fe), .fr_cnt_o (fr_cnt));

  tb_checker c_frm = new("frames"), c_cnt = new("counters"), c_proto = new("protocol"), c_gold = new("golden_self"),
             c_stall = new("stall");
  chandle g;
  chandle chs[$];

  // ---- run under test
  bit              r_open = 0;          // from start_i until done_o
  bit              r_done = 0;          // done_o seen in the open run (monitor)
  longint          t_done, ns_stop, ns_hit;   // done cycle; states out at the stop pulse / when hit_o rose (-1: none)
  longint unsigned r_seed, r_f0;
  int              r_nfr, r_mfe, r_zero, r_ch, r_idx;
  // model (fer.c counters)
  longint m_fr, m_fe, m_fei, m_ud, m_ok, m_be, m_it;
  int     m_itm;
  bit     m_stop;
  longint cyc = 0, last_prog = 0, t_start = 0, t_fr_last = 0, t_fr_first = 0, sp_min, sp_max;
  longint st_ce = 0, st_enc = 0, wdog = 100000;
  int     n_frames_all = 0, n_fe_all = 0, n_fail_all = 0, n_undet_all = 0, n_ok_all = 0;
  longint it_run = 0;
  longint it_all = 0, st_ce_all = 0, st_enc_all = 0;

  byte u[], cw[], q[], llr[], hard[];

  function automatic void golden_frame(int i, output int nei, output int nerr, output int ok, output int iters,
                                       output int synd);
    if (gd_frame(g, chs[r_ch], r_seed, r_f0 + longint'(i), r_zero, u, cw, q, llr) != 0) $fatal(1, "TB_GOLDEN gd_frame");
    ok = gd_decode(g, llr, hard, iters, synd);
    if (ok < 0) $fatal(1, "TB_GOLDEN gd_decode");
    nei = 0;
    nerr = 0;
    for (int j = 0; j < N; j++) if (hard[j] != cw[j]) begin nerr++; if (j < K) nei++; end
    // golden self-check: synd = 0 exactly when hard is a codeword; the message bits are the frame's words
    if ((synd == 0) == (gd_syndrome(g, hard) == 0)) c_gold.pass();
    else c_gold.fail($sformatf("frame %0d: synd %0d, gd_syndrome %0d", i, synd, gd_syndrome(g, hard)));
  endfunction

  // ---- monitor (negedge)
  bit pend_busy = 0;
  longint hs_s0 = 0;
  longint hs_m = 0, hs_s = 0, hs_e = 0, hs_c = 0, hs_lg = 0, n_we = 0, n_rdy = 0, n_cwd = 0, hs_wd = 0, hs_r = 0;
  always @(negedge clk) if (rst_n) begin
    cyc++;
    hs_m += (dut.m_valid && dut.m_ready); hs_s += (dut.s_valid && dut.s_ready); hs_e += (dut.e_valid && dut.e_ready);
    hs_c += (dut.c_valid && dut.c_ready); hs_lg += (dut.lg_valid && dut.lg_ready); n_we += dut.llr_we;
    n_rdy += dut.ll_rdy; n_cwd += dut.cw_done; hs_wd += (dut.wd_valid && dut.wd_ready); hs_r += (dut.r_valid && dut.r_ready);
    // progress: frame results and the internal streams
    if (fr_valid === 1'b1 || done === 1'b1 ||
        (dut.m_valid && dut.m_ready) || (dut.e_valid && dut.e_ready) || (dut.c_valid && dut.c_ready) ||
        (dut.lg_valid && dut.lg_ready) || dut.llr_we || (dut.wd_valid && dut.wd_ready)) last_prog = cyc;
    if (r_open) begin
      if (dut.c_valid === 1'b1 && dut.c_ready === 1'b0) st_ce++;
      if (dut.m_valid === 1'b1 && dut.m_ready === 1'b0) st_enc++;
    end
    if (r_open && cyc - last_prog > wdog) begin
      c_proto.fail($sformatf("TB_TIMEOUT cycle %0d: run open, no frame result or stream handshake for %0d cycles (busy_o %b, %0d results)",
                             cyc, wdog, busy, r_idx));
      $display("TB_TIMEOUT handshakes: msg %0d state %0d enc_out %0d ce_out %0d llr_gen_out %0d llr_we %0d llr_rdy %0d cw_done %0d hard_beats %0d ref_beats %0d",
               hs_m, hs_s, hs_e, hs_c, hs_lg, n_we, n_rdy, n_cwd, hs_wd, hs_r);
      void'(tb_final_report('{c_frm, c_cnt, c_proto, c_gold}));
      $finish;
    end
    // busy_o from the cycle after start_i
    if (pend_busy) begin
      if (busy === 1'b1) c_proto.pass();
      else c_proto.fail($sformatf("cycle %0d: busy_o 0 in the cycle after start_i", cyc));
      pend_busy = 0;
    end
    if (done === 1'b1) begin
      if (!r_open || r_done) c_proto.fail($sformatf("cycle %0d: done_o outside a run or twice", cyc));
      r_done = 1;
      t_done = cyc;
    end
    if (r_open && ns_hit < 0 && dut.hit === 1'b1) ns_hit = hs_s;
    if (r_open && ns_stop < 0 && stop === 1'b1 && busy === 1'b1) ns_stop = hs_s;
    if (fr_valid === 1'b1) begin
      if (!r_open) c_frm.fail($sformatf("cycle %0d: frame result outside a run", cyc));
      else begin
        automatic int nei, nerr, ok, iters, synd;
        automatic bit cnt = !m_stop;
        golden_frame(r_idx, nei, nerr, ok, iters, synd);
        if (fr_idx === 32'(r_idx) && fr_nei === NEW'(nei) && fr_ok === ok[0] && fr_iters === 6'(iters) &&
            fr_nunsat === 11'(synd) && fr_fe === (nerr != 0) && fr_cnt === cnt) c_frm.pass();
        else c_frm.fail($sformatf("frame %0d (stream %0h): idx %0d nei %0d ok %b iters %0d nunsat %0d fe %b cnt %b, golden nei %0d (nerr %0d) ok %0d iters %0d synd %0d cnt %b",
                                  r_idx, r_f0 + longint'(r_idx), fr_idx, fr_nei, fr_ok, fr_iters, fr_nunsat, fr_fe, fr_cnt,
                                  nei, nerr, ok, iters, synd, cnt));
        if (cnt) begin
          m_fr++; m_fe += (nerr != 0); m_fei += (nei != 0); m_ud += (ok && nerr != 0); m_ok += ok; m_be += nei;
          m_it += iters;
          if (ok && iters > m_itm) m_itm = iters;
          if (m_fr == r_nfr || (r_mfe != 0 && m_fe >= r_mfe)) m_stop = 1;
        end
        n_frames_all++; n_fe_all += (nerr != 0); n_fail_all += !ok; n_undet_all += (ok && nerr != 0); n_ok_all += ok;
        it_all += iters;
        it_run += iters;
        if (r_idx > 0) begin
          automatic longint d = cyc - t_fr_last;
          if (sp_min < 0 || d < sp_min) sp_min = d;
          if (d > sp_max) sp_max = d;
        end
        if (r_idx == 0) t_fr_first = cyc;
        t_fr_last = cyc;
        r_idx++;
      end
    end
  end

  // ---- set-up and runs
  task automatic load_channel(int ci);
    chandle h = chs[ci];
    int     np = gd_ch_info(h, CH_NPT);
    @(posedge clk);
    for (int s = 0; s < 8; s++)
      for (int j = 0; j < 63; j++) begin
        tw_en <= 1'b1;
        tw_s  <= 3'(s);
        tw_j  <= 6'(j);
        tw_d  <= (j < np) ? gd_ch_T(h, s, j) : $urandom;
        @(posedge clk);
      end
    tw_en <= 1'b0;
    npt   <= 6'(np);
    ob    <= 2'(gd_ch_info(h, CH_OTHER_BITS));
    for (int b = 0; b < 2; b++)
      for (int i = 0; i < 4; i++) sof[3 * (4 * b + i) +: 3] <= 3'(gd_ch_state(h, b, 32'(i) << 30));
    for (int k = 0; k < 64; k++)
      lut[k * W_CH +: W_CH] <= (k <= np) ? W_CH'(gd_ch_llr(h, k)) : W_CH'($urandom_range(2 * CHMAX) - CHMAX);
    @(posedge clk);
  endtask

  int its[$], ets[$], chsel[$];
  function automatic void parse_list(string s, ref int l[$]);
    string t = "";
    for (int i = 0; i <= s.len(); i++)
      if (i == s.len() || s[i] == ",") begin if (t.len()) l.push_back(t.atoi()); t = ""; end
      else t = {t, string'(s[i])};
  endfunction

  initial begin
    automatic int nrun = 4, nfmin = 1, nfmax = 8, pstop = 20, pmfe = 20, pz = 10, nf0 = 0, needstall = 0, sd;
    automatic string s_ch = "0,1,2,3", s_it = "20", s_et = "1";
    automatic string tlc = "../../data/params/tlc_cui2021.txt";
    // channels: page, sense levels, alpha (TLC fit 30 days, 3000 P/E; G 15 points, step 2.0, soft dstep 2, LUT scale 3)
    automatic int  pg[9] = '{0, 1, 2, 0, 2, 1, 2, 1, 2};
    automatic int  lv[9] = '{1, 1, 3, 7, 7, 1, 1, 1, 7};
    automatic real al[9] = '{2.6, 2.2, 1.6, 2.15, 1.5, 1.2, 3.4, 1.5, 1.65};
    automatic longint unsigned xseed = 0, xf0 = 0;
    automatic bit has_xseed = 0, has_xf0 = 0;
    automatic string s_xref = "";
    int xref[$];
    sd = tb_seed_from_plusarg();
    void'($value$plusargs("NRUN=%d", nrun));
    void'($value$plusargs("NFMIN=%d", nfmin));
    void'($value$plusargs("NFMAX=%d", nfmax));
    void'($value$plusargs("PSTOP=%d", pstop));
    void'($value$plusargs("PMFE=%d", pmfe));
    void'($value$plusargs("PZ=%d", pz));
    void'($value$plusargs("NF0=%d", nf0));
    void'($value$plusargs("NEEDSTALL=%d", needstall));
    void'($value$plusargs("WDOG=%d", wdog));
    void'($value$plusargs("CHS=%s", s_ch));
    void'($value$plusargs("ITS=%s", s_it));
    void'($value$plusargs("ETS=%s", s_et));
    has_xseed = $value$plusargs("XSEED=%d", xseed);
    has_xf0 = $value$plusargs("XF0=%d", xf0);
    void'($value$plusargs("XREF=%s", s_xref));
    parse_list(s_xref, xref);
    parse_list(s_ch, chsel);
    parse_list(s_it, its);
    parse_list(s_et, ets);
    g = gd_open($sformatf("../../model/code/qc_%s.txt", CODE_NAME));
    if (g == null) $fatal(1, "DPI_OPEN cannot open the QC table of code %s", CODE_NAME);
    if (gd_info(g, G_N) != N || gd_info(g, G_K) != K) $fatal(1, "TB_CFG golden code size differs");
    foreach (pg[i]) begin
      automatic chandle h = gd_ch_open(tlc, 30, 3000, al[i], pg[i], 15, 2.0, lv[i], 2, W_CH, 3.0, 15);
      if (h == null) $fatal(1, "TB_GOLDEN gd_ch_open page %0d levels %0d", pg[i], lv[i]);
      chs.push_back(h);
    end
    u = new[K]; cw = new[N]; q = new[N]; llr = new[N]; hard = new[N];
    $display("tb_fer_loop: code %s N %0d K %0d G %0d DW %0d | seed %0d nrun %0d nfmax %0d chs %s its %s ets %s pstop %0d pmfe %0d pz %0d nf0 %0d needstall %0d wdog %0d",
             CODE_NAME, N, K, G, DW, sd, nrun, nfmax, s_ch, s_it, s_et, pstop, pmfe, pz, nf0, needstall, wdog);
    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    for (int r = 0; r < nrun; r++) begin
      automatic int ci = chsel[r % chsel.size()], it = its[r % its.size()], e = ets[r % ets.size()];
      automatic int n = (nf0 && r == 0) ? 0 : $urandom_range(nfmin, nfmax);
      automatic int mfe = ($urandom_range(99) < pmfe) ? $urandom_range(1, 3) : 0;
      automatic int z = $urandom_range(99) < pz, dostop = $urandom_range(99) < pstop;
      automatic longint unsigned sdv = has_xseed ? xseed : {$urandom, $urandom};
      automatic longint unsigned fv = ($urandom_range(4) == 0) ? 64'hFFFF_FFFF_FFFF_FFFF - $urandom_range(3)
                                                               : 64'($urandom_range(1000000));
      if (has_xf0) fv = xf0;
      // golden decoder configuration of the run (the IP1 build: (6, 7, 8), NMS 12/16, EXACT)
      if (gd_cfg(g, W_CH, ldpc_pkg::W_M, ldpc_pkg::W_A, DF_NMS, ldpc_pkg::NMS_NUM, it, e, DF_AUPD_EXACT) != 0)
        $fatal(1, "TB_GOLDEN gd_cfg iters %0d et %0d", it, e);
      load_channel(ci);
      itmax <= 6'(it);
      et    <= 2'(e);
      @(posedge clk);
      start  <= 1'b1;
      seed   <= sdv;
      f0     <= fv;
      nfr    <= 32'(n);
      max_fe <= 32'(mfe);
      zero   <= z[0];
      @(posedge clk);
      // the DUT sampled start_i at this posedge
      r_seed = sdv; r_f0 = fv; r_nfr = n; r_mfe = mfe; r_zero = z; r_ch = ci; r_idx = 0;
      m_fr = 0; m_fe = 0; m_fei = 0; m_ud = 0; m_ok = 0; m_be = 0; m_it = 0; m_itm = 0; m_stop = 0;
      sp_min = -1; sp_max = 0;
      it_run = 0;
      r_open = 1; r_done = 0; ns_stop = -1; ns_hit = -1; hs_s0 = hs_s; pend_busy = 1; t_start = cyc; last_prog = cyc; st_ce = 0; st_enc = 0;
      start  <= 1'b0;
      seed   <= {$urandom, $urandom};
      f0     <= {$urandom, $urandom};
      nfr    <= $urandom;
      max_fe <= $urandom;
      $display("RUN %0d: channel %0d (page %0d levels %0d alpha %.2f npt %0d) iter_max %0d et %0d nfr %0d max_fe %0d zero %0d stop %0d f0 %0h",
               r, ci, pg[ci], lv[ci], al[ci], gd_ch_info(chs[ci], CH_NPT), it, e, n, mfe, z, dostop, fv);
      if (dostop && n > 0) begin
        repeat ($urandom_range(1, 3000 * n)) begin
          @(posedge clk);
          if (r_done) break;
        end
        if (!r_done) begin
          stop <= 1'b1;               // a pulse in the run's last cycle is legal too (ignored when busy_o drops)
          @(posedge clk);
          stop <= 1'b0;
        end
      end
      // wait for done_o (the monitor's watchdog covers this wait)
      @(negedge clk);
      while (!r_done) @(negedge clk);
      r_open = 0;
      // checks at the end of the run
      if (c_fr === 32'(m_fr) && c_fe === 32'(m_fe) && c_fei === 32'(m_fei) && c_ud === 32'(m_ud) && c_ok === 32'(m_ok) &&
          c_be === 48'(m_be) && c_it === 40'(m_it) && c_itm === 6'(m_itm)) c_cnt.pass();
      else c_cnt.fail($sformatf("run %0d: counters fr %0d fe %0d fei %0d ud %0d ok %0d be %0d it %0d itm %0d, fer.c %0d %0d %0d %0d %0d %0d %0d %0d",
                                r, c_fr, c_fe, c_fei, c_ud, c_ok, c_be, c_it, c_itm, m_fr, m_fe, m_fei, m_ud, m_ok, m_be,
                                m_it, m_itm));
      // native model/build/fer counters of the same configuration (run 0, +XREF = frames, fe, fe_info, undet, fe_ok,
      // be_info, iters, itmax_ok taken from its output line)
      if (r == 0 && xref.size() == 8) begin
        if (c_fr == xref[0] && c_fe == xref[1] && c_fei == xref[2] && c_ud == xref[3] && c_ok == xref[4] &&
            c_be == xref[5] && c_it == xref[6] && c_itm == xref[7]) c_cnt.pass();
        else c_cnt.fail($sformatf("run 0: counters %0d %0d %0d %0d %0d %0d %0d %0d, native fer %s", c_fr, c_fe, c_fei,
                                  c_ud, c_ok, c_be, c_it, c_itm, s_xref));
        $display("XREF native fer counters %s, DUT %0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d", s_xref, c_fr, c_fe, c_fei, c_ud, c_ok,
                 c_be, c_it, c_itm);
      end
      if (c_rg === 0) c_cnt.pass(); else c_cnt.fail($sformatf("run %0d: cnt_range_o %0d", r, c_rg));
      // cyc_o = busy cycles = start + 1 .. the cycle before done_o
      if (cyc_o === 48'(t_done - t_start - 1)) c_cnt.pass();
      else c_cnt.fail($sformatf("run %0d: cyc_o %0d, busy cycles %0d", r, cyc_o, t_done - t_start - 1));
      // frames sent to IP5 = frame results; after a stop pulse or hit_o at most 2 more frames start (dp_gen rule)
      if (hs_s - hs_s0 == r_idx) c_proto.pass();
      else c_proto.fail($sformatf("run %0d: %0d states sent, %0d frame results", r, hs_s - hs_s0, r_idx));
      if (ns_stop >= 0) begin
        if (hs_s <= ns_stop + 2) c_proto.pass();
        else c_proto.fail($sformatf("run %0d: %0d frames sent after the stop pulse", r, hs_s - ns_stop));
      end
      if (ns_hit >= 0) begin
        if (hs_s <= ns_hit + 2) c_proto.pass();
        else c_proto.fail($sformatf("run %0d: %0d frames sent after hit_o (max_fe)", r, hs_s - ns_hit));
      end
      if (busy === 1'b0) c_proto.pass(); else c_proto.fail($sformatf("run %0d: busy_o 1 with done_o", r));
      if (!dostop && mfe == 0) begin
        if (r_idx == n) c_proto.pass();
        else c_proto.fail($sformatf("run %0d: %0d frames processed, nfr %0d", r, r_idx, n));
      end else if (longint'(r_idx) >= m_fr && r_idx <= n) c_proto.pass();
      else c_proto.fail($sformatf("run %0d: %0d frames processed, %0d counted, nfr %0d", r, r_idx, m_fr, n));
      if (mfe != 0 && !dostop) begin
        // without stop the run must end exactly at nfr or at the max_fe frame
        if (m_fr == n || m_fe == mfe) c_proto.pass();
        else c_proto.fail($sformatf("run %0d: counted %0d frames, fe %0d, nfr %0d max_fe %0d", r, m_fr, m_fe, n, mfe));
      end
      $display("RUN %0d done: drained after stop/hit %0d, processed %0d counted %0d fe %0d fe_info %0d undet %0d ok %0d be %0d iters %0d itmax_ok %0d",
               r, r_idx - m_fr, r_idx, m_fr, m_fe, m_fei, m_ud, m_ok, m_be, m_it, m_itm);
      $display("MEAS run %0d: cycles %0d (cyc_o %0d), first result at %0d, result spacing min %0d max %0d avg %.1f, avg iterations %.2f, IP5 out stall %0d, IP3 in stall %0d",
               r, cyc - t_start, cyc_o, t_fr_first - t_start, sp_min, sp_max,
               (r_idx > 1) ? real'(t_fr_last - t_fr_first) / (r_idx - 1) : 0.0, (r_idx > 0) ? real'(it_run) / r_idx : 0.0,
               st_ce, st_enc);
      st_ce_all += st_ce;
      st_enc_all += st_enc;
      repeat ($urandom_range(1, 5)) @(negedge clk);
      if (busy !== 1'b0 || done !== 1'b0) c_proto.fail($sformatf("run %0d: busy_o %b done_o %b after the end", r, busy, done));
    end
    $display("STATS runs %0d, frames %0d (frame errors %0d, decoder failures %0d, undetected %0d, ok %0d), iterations %0d, IP5 out stall cycles %0d, IP3 in stall cycles %0d, cycles %0d",
             nrun, n_frames_all, n_fe_all, n_fail_all, n_undet_all, n_ok_all, it_all, st_ce_all, st_enc_all, cyc);
    if (needstall) begin
      if (st_ce_all > 0) c_stall.pass(); else c_stall.fail("no IP5 output stall cycle (decoder never the bottleneck)");
    end
    begin
      automatic tb_checker l[$] = '{c_frm, c_cnt, c_proto, c_gold};
      if (needstall) l.push_back(c_stall);
      void'(tb_final_report(l));
    end
    foreach (chs[i]) gd_ch_close(chs[i]);
    gd_close(g);
    $finish;
  end
endmodule
