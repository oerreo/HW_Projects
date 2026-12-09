// tb_fer_top: fer_top (rtl/l3/fer_top.sv, N4-14) driven only through AXI4-Lite (tb/common/axil_bfm), against the frame
// loop of model/tools/fer.c run through DPI (the golden of tb_fer_loop), docs/spec/fer_arch.md 10.
//
// Golden per run (as tb_fer_loop): TLC channel h (gd_ch_open; page, sense levels, alpha from a list), decoder g
// (gd_cfg: (6, 7, 8), NMS 12/16, ITER_MAX, ET, EXACT). Frame i = gd_frame(g, h, seed, f0 + i, zero) -> gd_decode;
// nerr / nei counted by the TB from cw and hard; fer.c counters and stop rule.
// PS sequence of one run, all through the BFM (fer_arch.md 10.3):
//   TAB[s][j] for all 8 x 63 entries (gd_ch_T; j >= npt random; skipped in some runs that reuse the previous channel:
//   the table stays), CH_CFG (npt, ob), SOF (state_of), LUT[q] = gd_ch_llr(h, q) as int8 (q > npt: random, some out
//   of range -> read back saturated, ERR.LLR_RANGE), SEED, F0, NFR, MAX_FE, FLAGS (et, zero), ITER_MAX (reserved bits
//   written random); read back of every configuration register and of LUT entries; ERR checked and cleared (W1C);
//   optional rejected start first (+PBAD: ITER_MAX 0 / 64 / 2^32 - 1 or et 3 -> STATUS 0x4, ERR = BAD_CFG exactly,
//   no start, counters unchanged); CTRL = 1.
//   While the run is busy (background thread): optional CTRL stop (+PSTOP), optional writes that must be ignored
//   (+PJUNK: configuration registers, LUT, TAB with random values, CTRL start; stop and these writes only while at
//   least 3 frame results are still to come, so that they surely land while busy), pair reads (BE, ITERS, CYC: LO then
//   HI must equal the 64-bit value in the LO read strobe cycle; values never decrease within a run). After the stop
//   strobe at most 2 more frames are sent to IP5 (dp_gen rule); frames sent = frame results.
//   End: polling STATUS until busy = 0 (then done_sticky must be 1) or waiting for irq_o (+PIRQ percent of the runs).
//   Then STATUS (busy 0, done_sticky 1, err_any), ERR = exactly the expected causes (START_BUSY / CFG_BUSY / TAB_BUSY /
//   LUT_BUSY of the ignored writes), all counters (FRAMES, FE, FE_INFO, UNDET, OK, ITMAX_OK, BE pair, ITERS pair)
//   against the golden model, RANGE = 0, CYC pair = busy cycles, RUNS, read back of the configuration (= the run's
//   values: the busy writes left no trace), W1C of ERR, irq ack by a CTRL write while idle (0 or stop) in some runs
//   (irq_o 0 after it), else the next start must clear irq_o.
// Frame level (through the hierarchy, u_loop.fr_*): every frame result against the golden frame, as tb_fer_loop.
// Write-side mirror (monitor at the CSR write strobe): expected ERR bits, expected stored values, expected start_o
// (a start strobe while not busy with a legal configuration); an unexpected start_o fails.
// Watchdog: no frame result and no handshake on the loop's internal streams for +WDOG cycles while a run is open and
// not done (from start_o until done_o, including the time with nothing left to send) ends the simulation (TB_TIMEOUT).
// Plusargs: +SEED +NRUN +NFMIN +NFMAX +CHS +ITS +ETS +PSTOP +PMFE +PZ +NF0 +PIRQ +PJUNK +PBAD +MAXD +WDOG +AWAIT.
`timescale 1ns / 1ps
module tb_fer_top #(
  parameter int G   = 10,
  parameter int DW  = 16,
  parameter int SFD = 4,
  parameter int P   = ldpc_code_pkg::Z   // decoder lanes (P < Z: the reduced build option of fpga/sys)
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::N, ldpc_code_pkg::K, ldpc_code_pkg::MB, ldpc_code_pkg::NB,
         ldpc_code_pkg::LZ, ldpc_code_pkg::CODE_HASH;

  localparam int ADDR_W = 12, W_CH = ldpc_pkg::W_CH, NEW = $clog2(K + 1), CHMAX = (1 << (W_CH - 1)) - 1;
  localparam int A_ID = 'h00, A_CONFIG = 'h04, A_CTRL = 'h08, A_STATUS = 'h0C, A_ERR = 'h10, A_RUNS = 'h14,
                 A_CODEID = 'h24, A_HASH = 'h28, A_SEEDL = 'h40, A_SEEDH = 'h44, A_F0L = 'h48, A_F0H = 'h4C,
                 A_NFR = 'h50, A_MFE = 'h54, A_ITMAX = 'h58, A_FLAGS = 'h5C, A_CHCFG = 'h60, A_SOF = 'h64,
                 A_FRAMES = 'h80, A_FE = 'h84, A_FEI = 'h88, A_UNDET = 'h8C, A_OK = 'h90, A_ITMOK = 'h94,
                 A_RANGE = 'h98, A_BEL = 'hA0, A_BEH = 'hA4, A_ITL = 'hA8, A_ITH = 'hAC, A_CYL = 'hB0, A_CYH = 'hB4,
                 A_LUT = 'h100, A_TAB = 'h800;
  localparam int E_START_BUSY = 0, E_BAD_CFG = 1, E_CFG_BUSY = 2, E_TAB_BUSY = 3, E_LUT_BUSY = 4, E_LLR_RANGE = 5;
  int cfgs[] = '{A_SEEDL, A_SEEDH, A_F0L, A_F0H, A_NFR, A_MFE, A_ITMAX, A_FLAGS, A_CHCFG, A_SOF};

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic [ADDR_W-1:0] awaddr, araddr;
  logic [2:0]        awprot, arprot;
  logic              awvalid, awready, wvalid, wready, bvalid, bready, arvalid, arready, rvalid, rready, irq;
  logic [31:0]       wdata, rdata;
  logic [3:0]        wstrb;
  logic [1:0]        bresp, rresp;

  fer_top #(.ADDR_W(ADDR_W), .G(G), .DW(DW), .SFD(SFD), .P(P)) dut (
    .clk, .rst_n,
    .s_axi_awaddr_i (awaddr), .s_axi_awprot_i (awprot), .s_axi_awvalid_i (awvalid), .s_axi_awready_o (awready),
    .s_axi_wdata_i (wdata), .s_axi_wstrb_i (wstrb), .s_axi_wvalid_i (wvalid), .s_axi_wready_o (wready),
    .s_axi_bresp_o (bresp), .s_axi_bvalid_o (bvalid), .s_axi_bready_i (bready),
    .s_axi_araddr_i (araddr), .s_axi_arprot_i (arprot), .s_axi_arvalid_i (arvalid), .s_axi_arready_o (arready),
    .s_axi_rdata_o (rdata), .s_axi_rresp_o (rresp), .s_axi_rvalid_o (rvalid), .s_axi_rready_i (rready),
    .irq_o (irq));
  axil_bfm #(.ADDR_W(ADDR_W)) bfm (
    .clk, .rst_n, .awaddr, .awprot, .awvalid, .awready, .wdata, .wstrb, .wvalid, .wready, .bresp, .bvalid, .bready,
    .araddr, .arprot, .arvalid, .arready, .rdata, .rresp, .rvalid, .rready);

  tb_checker c_frm = new("frames"), c_cnt = new("counters"), c_reg = new("registers"), c_proto = new("protocol"),
             c_gold = new("golden_self");
  chandle g;
  chandle chs[$];

  // ---- run under test
  bit              r_open = 0, r_done = 0;
  longint          t_start, t_done;
  longint unsigned r_seed, r_f0;
  int              r_nfr, r_mfe, r_zero, r_ch, r_idx;
  bit              stop_sent = 0;
  longint m_fr, m_fe, m_fei, m_ud, m_ok, m_be, m_it;
  int     m_itm;
  bit     m_stop;
  longint cyc = 0, last_prog = 0, wdog = 100000;
  int     await_max = 300;             // background actions: random gap 1 .. +AWAIT cycles
  int     n_frames_all = 0, n_fe_all = 0, n_fail_all = 0, n_undet_all = 0, n_runs_done = 0;
  longint n_junk = 0, n_pairs = 0, n_bad = 0, n_irq = 0, n_poll = 0, n_stop = 0;
  byte u[], cw[], q[], llr[], hard[];

  // ---- write-side mirror (expected register state)
  bit [5:0]        x_err = 0;
  longint unsigned x_cfg[int];
  int              x_lut[64];
  int              x_start = 0;           // expected start_o strobes not yet seen
  longint unsigned snap_be, snap_it, snap_cy;
  bit              irq_chk = 0;
  longint          hs_s = 0, hs_s0 = 0, ns_stop = -1;   // IP5 state handshakes (frames sent): total, at start, at the stop strobe

  function automatic longint unsigned x_store(int a, logic [31:0] d);
    case (a)
      A_FLAGS: return d[2:0];
      A_CHCFG: return {d[9:8], 2'b00, d[5:0]};
      A_SOF:   return d[23:0];
      default: return d;
    endcase
  endfunction

  function automatic int sat(int x);
    return (x > CHMAX) ? CHMAX : (x < -CHMAX) ? -CHMAX : x;
  endfunction

  function automatic void golden_frame(int i, output int nei, output int nerr, output int ok, output int iters,
                                       output int synd);
    if (gd_frame(g, chs[r_ch], r_seed, r_f0 + longint'(i), r_zero, u, cw, q, llr) != 0) $fatal(1, "TB_GOLDEN gd_frame");
    ok = gd_decode(g, llr, hard, iters, synd);
    if (ok < 0) $fatal(1, "TB_GOLDEN gd_decode");
    nei = 0;
    nerr = 0;
    for (int j = 0; j < N; j++) if (hard[j] != cw[j]) begin nerr++; if (j < K) nei++; end
    if ((synd == 0) == (gd_syndrome(g, hard) == 0)) c_gold.pass();
    else c_gold.fail($sformatf("frame %0d: synd %0d, gd_syndrome %0d", i, synd, gd_syndrome(g, hard)));
  endfunction

  // ---------------------------------------------------------------------------------------------
  // monitor (negedge)
  // ---------------------------------------------------------------------------------------------
  always @(negedge clk) if (rst_n) begin
    cyc++;
    // progress: frame results and the loop's internal streams
    if (dut.u_loop.fr_valid_o === 1'b1 || dut.u_loop.done_o === 1'b1 ||
        (dut.u_loop.m_valid && dut.u_loop.m_ready) || (dut.u_loop.e_valid && dut.u_loop.e_ready) ||
        (dut.u_loop.c_valid && dut.u_loop.c_ready) || (dut.u_loop.lg_valid && dut.u_loop.lg_ready) ||
        dut.u_loop.llr_we || (dut.u_loop.wd_valid && dut.u_loop.wd_ready)) last_prog = cyc;
    if (r_open && !r_done && cyc - last_prog > wdog) begin
      c_proto.fail($sformatf("TB_TIMEOUT cycle %0d: run open, no frame result or stream handshake for %0d cycles (busy %b, %0d results)",
                             cyc, wdog, dut.u_loop.busy_o, r_idx));
      void'(tb_final_report('{c_frm, c_cnt, c_reg, c_proto, c_gold}));
      $finish;
    end

    hs_s += (dut.u_loop.s_valid && dut.u_loop.s_ready);
    if (dut.u_csr.stop_o === 1'b1) begin
      if (!r_open || r_done || ns_stop >= 0) c_proto.fail($sformatf("cycle %0d: unexpected stop_o", cyc));
      ns_stop = hs_s;
    end
    // ---- CSR write strobe: mirror of the write rules
    if (dut.u_csr.wr_en_i === 1'b1) begin
      automatic int a = int'(dut.u_csr.wr_addr_i);
      automatic logic [31:0] d = dut.u_csr.wr_data_i;
      automatic bit busy = dut.u_csr.busy_i;
      if (a < 256) begin
        automatic int r = a & 'hFC;
        if (r == A_CTRL && d[0]) begin
          if (busy) x_err[E_START_BUSY] = 1;
          else if (x_cfg[A_ITMAX] >= 1 && x_cfg[A_ITMAX] <= 63 && x_cfg[A_FLAGS][1:0] != 3) x_start++;
          else x_err[E_BAD_CFG] = 1;
        end
        if (r == A_ERR) x_err &= ~d[5:0];
        if (r >= A_SEEDL && r <= A_SOF) begin
          if (busy) x_err[E_CFG_BUSY] = 1;
          else x_cfg[r] = x_store(r, d);
        end
      end else if (a < 'h200) begin
        automatic logic signed [7:0] lx = d[7:0];
        if (busy) x_err[E_LUT_BUSY] = 1;
        else begin
          x_lut[(a >> 2) & 63] = sat(int'(lx));
          if (lx > CHMAX || lx < -CHMAX) x_err[E_LLR_RANGE] = 1;
        end
      end else if (a >= A_TAB && ((a >> 2) & 63) != 63 && busy) x_err[E_TAB_BUSY] = 1;
    end
    // pair snapshots in the LO read strobe cycle
    if (dut.u_csr.rd_en_i === 1'b1) begin
      automatic int a = int'(dut.u_csr.rd_addr_i) & 'hFFC;
      if (a == A_BEL) snap_be = dut.u_loop.cnt_be_o;
      if (a == A_ITL) snap_it = dut.u_loop.cnt_iters_o;
      if (a == A_CYL) snap_cy = dut.u_loop.cyc_o;
    end

    // ---- start / done (irq_o: done_sticky cleared by the start write, 0 in s + 1; a run ends at s + 2 at the earliest)
    if (irq_chk) begin
      if (irq === 1'b0) c_reg.pass(); else c_reg.fail($sformatf("cycle %0d: irq_o 1 in the cycle after start_o", cyc));
      irq_chk = 0;
    end
    if (dut.u_csr.start_o === 1'b1) begin
      irq_chk = 1;
      if (x_start == 0 || r_open) c_proto.fail($sformatf("cycle %0d: unexpected start_o (open run %b)", cyc, r_open));
      else begin
        x_start--;
        r_open = 1; r_done = 0; r_idx = 0; t_start = cyc; last_prog = cyc; hs_s0 = hs_s; ns_stop = -1;
        m_fr = 0; m_fe = 0; m_fei = 0; m_ud = 0; m_ok = 0; m_be = 0; m_it = 0; m_itm = 0; m_stop = 0;
        c_proto.pass();
      end
    end
    if (dut.u_loop.done_o === 1'b1) begin
      if (!r_open || r_done) c_proto.fail($sformatf("cycle %0d: done_o outside a run or twice", cyc));
      r_done = 1;
      t_done = cyc;
    end
    // ---- frame results
    if (dut.u_loop.fr_valid_o === 1'b1) begin
      if (!r_open) c_frm.fail($sformatf("cycle %0d: frame result outside a run", cyc));
      else begin
        automatic int nei, nerr, ok, iters, synd;
        automatic bit cnt = !m_stop;
        golden_frame(r_idx, nei, nerr, ok, iters, synd);
        if (dut.u_loop.fr_idx_o === 32'(r_idx) && dut.u_loop.fr_nei_o === NEW'(nei) && dut.u_loop.fr_ok_o === ok[0] &&
            dut.u_loop.fr_iters_o === 6'(iters) && dut.u_loop.fr_nunsat_o === 11'(synd) &&
            dut.u_loop.fr_fe_o === (nerr != 0) && dut.u_loop.fr_cnt_o === cnt) c_frm.pass();
        else c_frm.fail($sformatf("frame %0d: idx %0d nei %0d ok %b iters %0d nunsat %0d fe %b cnt %b, golden nei %0d (nerr %0d) ok %0d iters %0d synd %0d cnt %b",
                                  r_idx, dut.u_loop.fr_idx_o, dut.u_loop.fr_nei_o, dut.u_loop.fr_ok_o, dut.u_loop.fr_iters_o,
                                  dut.u_loop.fr_nunsat_o, dut.u_loop.fr_fe_o, dut.u_loop.fr_cnt_o, nei, nerr, ok, iters,
                                  synd, cnt));
        if (cnt) begin
          m_fr++; m_fe += (nerr != 0); m_fei += (nei != 0); m_ud += (ok && nerr != 0); m_ok += ok; m_be += nei;
          m_it += iters;
          if (ok && iters > m_itm) m_itm = iters;
          if (m_fr == r_nfr || (r_mfe != 0 && m_fe >= r_mfe)) m_stop = 1;
        end
        n_frames_all++; n_fe_all += (nerr != 0); n_fail_all += !ok; n_undet_all += (ok && nerr != 0);
        r_idx++;
      end
    end
  end

  // ---------------------------------------------------------------------------------------------
  // register access helpers
  // ---------------------------------------------------------------------------------------------
  task automatic wr(int a, logic [31:0] d);
    bfm.write0(ADDR_W'(a), d);
  endtask
  task automatic rd(int a, output logic [31:0] d);
    bfm.read(ADDR_W'(a), d);
  endtask
  task automatic rd_chk(int a, logic [31:0] e, string what, tb_checker c);
    logic [31:0] d;
    rd(a, d);
    if (d === e) c.pass(); else c.fail($sformatf("%s (0x%0h): read 0x%08h, expected 0x%08h", what, a, d, e));
  endtask
  // LO then HI of a pair; returns the 64-bit value read and checks it against the value in the LO strobe cycle
  task automatic rd_pair(int a_lo, output longint unsigned v);
    logic [31:0] lo, hi;
    longint unsigned s;
    rd(a_lo, lo);
    s = (a_lo == A_BEL) ? snap_be : (a_lo == A_ITL) ? snap_it : snap_cy;
    rd(a_lo + 4, hi);
    v = {hi, lo};
    if (v == s) c_reg.pass();
    else c_reg.fail($sformatf("pair 0x%0h: read %0d (hi %h lo %h), value in the LO read cycle %0d", a_lo, v, hi, lo, s));
    n_pairs++;
  endtask

  // ---------------------------------------------------------------------------------------------
  // set-up of a run (idle)
  // ---------------------------------------------------------------------------------------------
  task automatic load_channel(int ci, bit tab);
    chandle h = chs[ci];
    int     np = gd_ch_info(h, CH_NPT), ob = gd_ch_info(h, CH_OTHER_BITS);
    logic [23:0] sof = '0;
    if (tab)
      for (int s = 0; s < 8; s++)
        for (int j = 0; j < 63; j++) wr(A_TAB + 4 * (64 * s + j), (j < np) ? 32'(gd_ch_T(h, s, j)) : $urandom);
    for (int b = 0; b < 2; b++)
      for (int i = 0; i < 4; i++) sof[3 * (4 * b + i) +: 3] = 3'(gd_ch_state(h, b, 32'(i) << 30));
    wr(A_CHCFG, {16'($urandom), 6'($urandom), 2'(ob), 2'($urandom), 6'(np)});   // reserved bits random
    wr(A_SOF, {8'($urandom), sof});
    for (int k = 0; k < 64; k++) begin
      automatic int v = (k <= np) ? gd_ch_llr(h, k) : $urandom_range(2 * CHMAX) - CHMAX;
      if (k > np && $urandom_range(9) == 0)
        v = $urandom_range(1) ? CHMAX + 1 + $urandom_range(127 - CHMAX - 1) : -CHMAX - 1 - $urandom_range(128 - CHMAX - 1);
      if (k <= np && (v > CHMAX || v < -CHMAX)) $fatal(1, "TB_GOLDEN LUT entry %0d = %0d out of range", k, v);
      wr(A_LUT + 4 * k, {24'($urandom), 8'(v)});                                  // [31:8] ignored
    end
  endtask

  task automatic check_readback(string when);
    foreach (cfgs[i]) rd_chk(cfgs[i], 32'(x_cfg[cfgs[i]]), {when, " cfg read back"}, c_reg);
    for (int k = 0; k < 64; k += 1 + $urandom_range(6)) rd_chk(A_LUT + 4 * k, 32'(x_lut[k]), {when, " LUT read back"}, c_reg);
    rd_chk(A_TAB + 4 * $urandom_range(511), 0, {when, " TAB reads 0"}, c_reg);
  endtask

  // ---------------------------------------------------------------------------------------------
  // background actions while the run is busy
  // ---------------------------------------------------------------------------------------------
  // A write meant to land while busy is issued only when the run surely outlasts it: no stop / max_fe end pending and at
  // least 3 frame results still to come (each frame result takes tens of cycles at least, a BFM write < 30 cycles).
  // Otherwise a CTRL write could land after the end (clearing done_sticky or starting a run) and a configuration, LUT
  // or TAB write would really be stored.
  function automatic bit safe();
    return !stop_sent && !m_stop && r_idx + 3 < r_nfr;
  endfunction

  task automatic busy_actions(bit dostop, bit junk, int n);
    int nact = junk ? $urandom_range(3, 8) : 0;
    bit stopped = 0;
    longint unsigned pv_be = 0, pv_it = 0, pv_cy = 0, v;
    int npair = $urandom_range(1, 4);
    while (!r_done && (nact > 0 || (dostop && !stopped) || npair > 0)) begin
      repeat ($urandom_range(1, await_max)) begin
        @(negedge clk);
        if (r_done) break;
      end
      if (r_done) break;
      if (npair > 0 && $urandom_range(2) == 0) begin
        rd_pair(A_BEL, v); if (v >= pv_be) c_reg.pass(); else c_reg.fail("BE decreased"); pv_be = v;
        rd_pair(A_ITL, v); if (v >= pv_it) c_reg.pass(); else c_reg.fail("ITERS decreased"); pv_it = v;
        rd_pair(A_CYL, v); if (v >= pv_cy) c_reg.pass(); else c_reg.fail("CYC decreased"); pv_cy = v;
        npair--;
      end else if (nact > 0 && safe()) begin
        case ($urandom_range(3))
          0: wr(cfgs[$urandom_range(cfgs.size() - 1)], $urandom);
          1: wr(A_LUT + 4 * $urandom_range(63), $urandom);
          2: wr(A_TAB + 4 * $urandom_range(511), $urandom);
          default: wr(A_CTRL, 32'h1 | ($urandom & 32'hFFFF_FFFC));
        endcase
        n_junk++;
        nact--;
      end else if (dostop && !stopped && safe()) begin
        wr(A_CTRL, 32'h2);
        stop_sent = 1;
        stopped = 1;
        n_stop++;
      end
    end
  endtask

  int its[$], ets[$], chsel[$];
  function automatic void parse_list(string s, ref int l[$]);
    string t = "";
    for (int i = 0; i <= s.len(); i++)
      if (i == s.len() || s[i] == ",") begin if (t.len()) l.push_back(t.atoi()); t = ""; end
      else t = {t, string'(s[i])};
  endfunction

  initial begin
    automatic int nrun = 4, nfmin = 1, nfmax = 8, pstop = 20, pmfe = 20, pz = 10, nf0 = 0, pirq = 50, pjunk = 50,
                  pbad = 30, maxd = 2, sd, prev_ch = -1;
    automatic string s_ch = "0,1,2,3", s_it = "20", s_et = "1";
    automatic string tlc = "../../data/params/tlc_cui2021.txt";
    automatic int  pg[9] = '{0, 1, 2, 0, 2, 1, 2, 1, 2};
    automatic int  lv[9] = '{1, 1, 3, 7, 7, 1, 1, 1, 7};
    automatic real al[9] = '{2.6, 2.2, 1.6, 2.15, 1.5, 1.2, 3.4, 1.5, 1.65};
    automatic longint unsigned runs = 0;
    logic [31:0] d;
    sd = tb_seed_from_plusarg();
    void'($value$plusargs("NRUN=%d", nrun));
    void'($value$plusargs("NFMIN=%d", nfmin));
    void'($value$plusargs("NFMAX=%d", nfmax));
    void'($value$plusargs("PSTOP=%d", pstop));
    void'($value$plusargs("PMFE=%d", pmfe));
    void'($value$plusargs("PZ=%d", pz));
    void'($value$plusargs("NF0=%d", nf0));
    void'($value$plusargs("PIRQ=%d", pirq));
    void'($value$plusargs("PJUNK=%d", pjunk));
    void'($value$plusargs("PBAD=%d", pbad));
    void'($value$plusargs("MAXD=%d", maxd));
    void'($value$plusargs("WDOG=%d", wdog));
    void'($value$plusargs("AWAIT=%d", await_max));
    void'($value$plusargs("CHS=%s", s_ch));
    void'($value$plusargs("ITS=%s", s_it));
    void'($value$plusargs("ETS=%s", s_et));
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
    foreach (cfgs[i]) x_cfg[cfgs[i]] = 0;
    x_cfg[A_ITMAX] = 20;
    x_cfg[A_FLAGS] = 1;
    foreach (x_lut[i]) x_lut[i] = 0;
    $display("tb_fer_top: code %s N %0d K %0d G %0d DW %0d SFD %0d | seed %0d nrun %0d nf %0d..%0d chs %s its %s ets %s pstop %0d pmfe %0d pz %0d pirq %0d pjunk %0d pbad %0d maxd %0d",
             CODE_NAME, N, K, G, DW, SFD, sd, nrun, nfmin, nfmax, s_ch, s_it, s_et, pstop, pmfe, pz, pirq, pjunk, pbad,
             maxd);
    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    bfm.maxd = maxd;

    // ---- reset values and constants
    rd_chk(A_ID, 32'h4645_0001, "ID", c_reg);
    rd_chk(A_CONFIG, {8'd0, 4'(LZ), 4'd0, 4'(G), 4'(W_CH), 8'd100}, "CONFIG", c_reg);
    rd_chk(A_CODEID, {16'd0, 8'(NB), 8'(MB)}, "CODE_ID", c_reg);
    rd_chk(A_HASH, CODE_HASH, "CODE_HASH", c_reg);
    rd_chk(A_STATUS, 0, "STATUS after reset", c_reg);
    rd_chk(A_ERR, 0, "ERR after reset", c_reg);
    rd_chk(A_RUNS, 0, "RUNS after reset", c_reg);
    rd_chk(A_CTRL, 0, "CTRL reads 0", c_reg);
    rd_chk('h1C, 0, "undefined register", c_reg);
    rd_chk('h300, 0, "undefined address", c_reg);
    check_readback("reset");
    if (irq === 1'b0) c_reg.pass(); else c_reg.fail("irq_o after reset");

    for (int r = 0; r < nrun; r++) begin
      automatic int ci = chsel[r % chsel.size()], it = its[r % its.size()], e = ets[r % ets.size()];
      automatic int n = (nf0 && r == 0) ? 0 : $urandom_range(nfmin, nfmax);
      automatic int mfe = ($urandom_range(99) < pmfe) ? $urandom_range(1, 3) : 0;
      automatic int z = $urandom_range(99) < pz, dostop = $urandom_range(99) < pstop;
      automatic bit use_irq = $urandom_range(99) < pirq, junk = $urandom_range(99) < pjunk;
      automatic bit bad = $urandom_range(99) < pbad, tab = (ci != prev_ch) || $urandom_range(1);
      automatic longint unsigned sdv = {$urandom, $urandom};
      automatic longint unsigned fv = ($urandom_range(4) == 0) ? 64'hFFFF_FFFF_FFFF_FFFF - $urandom_range(3)
                                                               : 64'($urandom_range(1000000));
      automatic bit [5:0] e_err;
      automatic longint unsigned v;
      if (gd_cfg(g, W_CH, ldpc_pkg::W_M, ldpc_pkg::W_A, DF_NMS, ldpc_pkg::NMS_NUM, it, e, DF_AUPD_EXACT) != 0)
        $fatal(1, "TB_GOLDEN gd_cfg iters %0d et %0d", it, e);
      $display("RUN %0d: channel %0d (page %0d levels %0d alpha %.2f npt %0d) iter_max %0d et %0d nfr %0d max_fe %0d zero %0d stop %0d irq %0d junk %0d bad %0d table %0d f0 %0h",
               r, ci, pg[ci], lv[ci], al[ci], gd_ch_info(chs[ci], CH_NPT), it, e, n, mfe, z, dostop, use_irq, junk, bad,
               tab, fv);
      // ---- set-up (idle)
      load_channel(ci, tab);
      prev_ch = ci;
      wr(A_SEEDL, sdv[31:0]);
      wr(A_SEEDH, sdv[63:32]);
      wr(A_F0L, fv[31:0]);
      wr(A_F0H, fv[63:32]);
      wr(A_NFR, 32'(n));
      wr(A_MFE, 32'(mfe));
      wr(A_FLAGS, {29'($urandom), 1'(z), 2'(e)});
      wr(A_ITMAX, 32'(it));
      check_readback("set-up");
      rd_chk(A_ERR, 32'(x_err), "ERR after set-up", c_reg);
      wr(A_ERR, 32'h3F);
      rd_chk(A_ERR, 0, "ERR after W1C", c_reg);
      // ---- rejected start (bad configuration)
      if (bad) begin
        automatic logic [31:0] fr_before;
        rd(A_FRAMES, fr_before);
        case ($urandom_range(3))
          0: wr(A_ITMAX, 0);
          1: wr(A_ITMAX, 64);
          2: wr(A_ITMAX, 32'hFFFF_FFFF);
          default: wr(A_FLAGS, {29'd0, 1'(z), 2'd3});
        endcase
        wr(A_CTRL, 32'h1);
        rd_chk(A_STATUS, 32'h4, "STATUS after a rejected start", c_reg);
        rd_chk(A_ERR, 32'h1 << E_BAD_CFG, "ERR after a rejected start", c_reg);
        rd_chk(A_FRAMES, fr_before, "FRAMES after a rejected start", c_reg);
        if (irq === 1'b0) c_reg.pass(); else c_reg.fail("irq_o after a rejected start");
        wr(A_ITMAX, 32'(it));
        wr(A_FLAGS, {29'd0, 1'(z), 2'(e)});
        wr(A_ERR, 32'h3F);
        n_bad++;
      end
      // ---- start
      r_seed = sdv; r_f0 = fv; r_nfr = n; r_mfe = mfe; r_zero = z; r_ch = ci; stop_sent = 0;
      wr(A_CTRL, 32'h1);
      if (!r_open) c_proto.fail($sformatf("run %0d: no start after the CTRL write", r));
      // ---- busy: background actions and the wait for the end (polling or irq; the watchdog covers both)
      fork
        busy_actions(dostop, junk, n);
        if (use_irq) begin
          while (!r_done) @(negedge clk);
          repeat (4) @(negedge clk);
          if (irq === 1'b1) c_reg.pass(); else c_reg.fail($sformatf("run %0d: irq_o 0 three cycles after done_o", r));
          n_irq++;
        end else begin
          do begin
            rd(A_STATUS, d);
            n_poll++;
          end while (d[0] === 1'b1);
          if (d[1] === 1'b1 && r_done) c_reg.pass();
          else c_reg.fail($sformatf("run %0d: STATUS 0x%0h with busy 0 (done_o seen %b)", r, d, r_done));
        end
      join
      runs++;
      r_open = 0;
      // ---- results
      e_err = x_err;
      rd_chk(A_STATUS, {29'd0, e_err != 0, 2'b10}, $sformatf("run %0d STATUS", r), c_reg);
      rd_chk(A_ERR, 32'(e_err), $sformatf("run %0d ERR", r), c_reg);
      rd_chk(A_RUNS, 32'(runs), $sformatf("run %0d RUNS", r), c_reg);
      rd_chk(A_FRAMES, 32'(m_fr), $sformatf("run %0d FRAMES", r), c_cnt);
      rd_chk(A_FE, 32'(m_fe), $sformatf("run %0d FE", r), c_cnt);
      rd_chk(A_FEI, 32'(m_fei), $sformatf("run %0d FE_INFO", r), c_cnt);
      rd_chk(A_UNDET, 32'(m_ud), $sformatf("run %0d UNDET", r), c_cnt);
      rd_chk(A_OK, 32'(m_ok), $sformatf("run %0d OK", r), c_cnt);
      rd_chk(A_ITMOK, 32'(m_itm), $sformatf("run %0d ITMAX_OK", r), c_cnt);
      rd_chk(A_RANGE, 0, $sformatf("run %0d RANGE", r), c_cnt);
      rd_pair(A_BEL, v);
      if (v == 64'(m_be)) c_cnt.pass(); else c_cnt.fail($sformatf("run %0d BE %0d, fer.c %0d", r, v, m_be));
      rd_pair(A_ITL, v);
      if (v == 64'(m_it)) c_cnt.pass(); else c_cnt.fail($sformatf("run %0d ITERS %0d, fer.c %0d", r, v, m_it));
      rd_pair(A_CYL, v);
      if (v == 64'(t_done - t_start - 1)) c_cnt.pass();
      else c_cnt.fail($sformatf("run %0d CYC %0d, busy cycles %0d", r, v, t_done - t_start - 1));
      // frames processed
      if (!stop_sent && mfe == 0) begin
        if (r_idx == n) c_proto.pass(); else c_proto.fail($sformatf("run %0d: %0d frames processed, nfr %0d", r, r_idx, n));
      end else if (longint'(r_idx) >= m_fr && r_idx <= n) c_proto.pass();
      else c_proto.fail($sformatf("run %0d: %0d frames processed, %0d counted, nfr %0d", r, r_idx, m_fr, n));
      if (mfe != 0 && !stop_sent) begin
        if (m_fr == n || m_fe == mfe) c_proto.pass();
        else c_proto.fail($sformatf("run %0d: counted %0d frames, fe %0d, nfr %0d max_fe %0d", r, m_fr, m_fe, n, mfe));
      end
      // frames sent to IP5 = frame results; after the stop strobe at most 2 more frames start (dp_gen rule, fer_arch.md 2.2)
      if (hs_s - hs_s0 == r_idx) c_proto.pass();
      else c_proto.fail($sformatf("run %0d: %0d states sent, %0d frame results", r, hs_s - hs_s0, r_idx));
      if (stop_sent) begin
        if (ns_stop >= 0 && hs_s <= ns_stop + 2) c_proto.pass();
        else c_proto.fail($sformatf("run %0d: stop strobe at %0d frames sent, %0d frames sent in all", r, ns_stop - hs_s0,
                                    hs_s - hs_s0));
      end
      check_readback($sformatf("run %0d end", r));
      if (r_seed == {x_cfg[A_SEEDH][31:0], x_cfg[A_SEEDL][31:0]} && r_f0 == {x_cfg[A_F0H][31:0], x_cfg[A_F0L][31:0]} &&
          r_nfr == int'(x_cfg[A_NFR]) && r_mfe == int'(x_cfg[A_MFE]) && it == int'(x_cfg[A_ITMAX]) &&
          e == int'(x_cfg[A_FLAGS][1:0]) && z == int'(x_cfg[A_FLAGS][2])) c_reg.pass();
      else c_reg.fail($sformatf("run %0d: configuration changed during the run", r));
      wr(A_ERR, 32'(e_err) | ($urandom & 32'hFFFF_FFC0));
      rd_chk(A_ERR, 0, $sformatf("run %0d ERR after W1C", r), c_reg);
      if (irq === 1'b1) c_reg.pass(); else c_reg.fail($sformatf("run %0d: irq_o 0 before the ack", r));
      if ($urandom_range(1)) begin
        wr(A_CTRL, $urandom_range(1) ? 32'h0 : 32'h2);    // ack: CTRL write while idle (a stop while idle is ignored)
        if (irq === 1'b0) c_reg.pass(); else c_reg.fail($sformatf("run %0d: irq_o 1 after the ack", r));
        rd_chk(A_STATUS, 0, $sformatf("run %0d STATUS after the ack", r), c_reg);
      end
      if (x_start != 0) c_proto.fail($sformatf("run %0d: %0d expected starts not seen", r, x_start));
      n_runs_done++;
      $display("RUN %0d done: processed %0d counted %0d fe %0d fe_info %0d undet %0d ok %0d be %0d iters %0d itmax_ok %0d cycles %0d err 0x%0h stop %0d",
               r, r_idx, m_fr, m_fe, m_fei, m_ud, m_ok, m_be, m_it, m_itm, t_done - t_start - 1, e_err, stop_sent);
    end
    $display("STATS runs %0d, frames %0d (frame errors %0d, decoder failures %0d, undetected %0d), ignored busy writes %0d, stops %0d, pair reads %0d, rejected starts %0d, irq waits %0d, STATUS polls %0d, AXI writes %0d reads %0d, cycles %0d",
             n_runs_done, n_frames_all, n_fe_all, n_fail_all, n_undet_all, n_junk, n_stop, n_pairs, n_bad, n_irq,
             n_poll, bfm.n_wr, bfm.n_rd, cyc);
    void'(tb_final_report('{c_frm, c_cnt, c_reg, c_proto, c_gold}));
    foreach (chs[i]) gd_ch_close(chs[i]);
    gd_close(g);
    $finish;
  end
endmodule
