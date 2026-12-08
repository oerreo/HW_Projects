// tb_ldpc_dec_top: ldpc_dec_top (rtl/l3/ldpc_dec_top.sv, N4-8). System-level self-checking TB: the PS side is the
// AXI4-Lite master BFM (tb/common/axil_bfm), DDR is the AXI slave memory model (tb/common/axi_mem_slave, random
// stalls and latencies, RRESP / BRESP error windows). The golden is the C decoder through DPI (gd_decode with the
// call's ITER_MAX / ET mode, gd_hchg, gd_pack_bits, gd_status, gd_llr_sat_vec, gd_hash).
//
// One call (ip1_arch.md 8.5): the TB writes NCW codewords of int8 LLRs at IN_ADDR (codeword k at IN_ADDR + N k),
// fills the output and status areas (with 64-byte guards on both sides) with a random pattern, programs the
// descriptor registers, writes CTRL = 0x11 and polls STATUS until busy = 0. Checks after the call:
//   memory   every byte of [OUT_ADDR - 64, OUT_ADDR + OS NCW + 64) and [STAT_ADDR - 64, STAT_ADDR + 8 NCW + 64)
//            (clipped to [0, 2^32)): image bytes of codeword k = golden gd_pack_bits(hard, N or K (out_info)) at
//            OUT_ADDR + OS k + i (i < OB), status record = gd_status(iters, ok, nunsat, hchg, llr_sat) at
//            STAT_ADDR + 8 k; every other byte (guards, stride padding OB..OS-1, disabled outputs) unchanged
//   golden   a codeword with an out-of-range byte (|x| > 2^(W_CH-1) - 1 or -128) is decoded by the golden after
//            the golden saturation gd_llr_sat_vec, and its llr_sat bit must be 1 (8.3: the saturation rule is
//            checked through the results; the golden itself only takes in-range LLRs)
//   AXI      every AR burst inside [IN_ADDR, IN_ADDR + N NCW), R beats = N NCW / 8; every AW burst inside an
//            enabled output area, W beats = NCW (ceil(OB/8) out_en + 1 stat_en); no traffic for a rejected call
//   CSR      STATUS (busy 0, done_sticky 1, err_any), ERR (exactly the expected causes, then W1C to 0),
//            CYCLES = e - s and CYCLES_HI = 0 (s = cycle of the CTRL write strobe, e = cycle of the last B
//            handshake of the call when an output is on, else the last core cw_done + 2 = the cycle out_pack
//            releases the last half; dut.call_end must pulse exactly at e), RD_STALL = cycles of s+1..e with the
//            core's in_wait_o while fewer than NCW halves were loaded, WR_STALL = cycles with hd_wait_o, OPS,
//            NCW_DONE, LAST_ST0/1 (last codeword), SUM_ITERS, NFAIL, MAX_ITERS, NSUSP (HCHG_TH), SUM_HCHG,
//            read-back of the descriptor registers, ID, CONFIG, CODE_ID, CODE_HASH (gd_hash of the int16 LE shift
//            table from the golden), irq_o = done_sticky
// Error calls (+ERRS=1, between normal calls): BAD_DESC for each condition alone (NCW 0, NCW 65536, ITER_MAX 0,
// ITER_MAX 64, et 3, IN / OUT / STAT range 8 bytes past 2^32, OUT with out_info stride), MISALIGN of each used
// address, both at once; each: STATUS busy 0 / done 0, ERR exactly that, CYCLES = 2, OPS and results unchanged /
// cleared, no AXI traffic. Accepted edges: a buffer ending exactly at 2^32, a range overflow of a disabled output.
// BAD_OP (op 0, 2, 15) while idle: only ERR.BAD_OP. START_BUSY: CTRL writes during a call (also with a bad op).
// RD_RESP / WR_RESP: error windows (SLVERR / DECERR) inside the input / output area of a call: ERR bit set, data
// still used, all results still golden. LLR_RANGE: calls with out-of-range bytes.
// Descriptor registers are rewritten with junk during calls (the latched descriptor must be used).
// Frames (per codeword): random LLR (wrong-sign probability 0..3 %, 1 % erasures), error-free +-CHMAX, noisy
// (20 % wrong signs: ok = 0 at the cap; only when ITER_MAX <= +NOISYMAX), out-of-range bytes at random positions
// (first / last byte of the codeword included), all bytes out of range. Per call: NCW from +NCWS (list, then
// random 1..+NCWMAX), ITER_MAX from {1, 2, 3, 5, 8, 20, 63} (63 only for cheap frames), ET mode 0/1/2, flags
// out_en / stat_en / out_info cycling through all 8 combinations, HCHG_TH random.
// +MEAS=1 adds measurement calls (memory without stalls): NCW 16 error-free ET-A, NCW 16 frames of golden
// iteration count 5 (ET-A), NCW 16 noisy no-ET cap 4, NCW 16 noisy ET-A cap 5: CYCLES / NCW and the core cw_done
// spacing are printed
// (compared with ip1_arch.md 6.5 in the report, not checked here).
// N4-11 input formats (ip2_arch.md): with +FMTMIX=p, p percent of the calls use FLAGS.fmt 1 (read region 4 bit x 16)
// or 2 (grid region 6 bit x 10), the others fmt 0, so index calls and int8 calls alternate in one run. Before every
// such call the TB programs the LLR table (all 64 entries, random order, random bits above [7:0]; the TB keeps the
// stored table as golden saturation gd_llr_sat of the written byte and reads every entry back). Table kinds:
//   chan    golden channel (gd_ch_open: TLC fit 30 days 3000 P/E, page / levels / alpha from a list; fmt 1 only with
//           <= 16 read regions): table = gd_ch_llr(q) (fmt 2) or gd_ch_lut(r) (fmt 1); each codeword = gd_frame
//           (seed, stream): DDR cells = q or gd_ch_reg(q), golden LLR = the frame's llr (golden llr_map), which the
//           golden decoder gd_decode takes; checker gold: table[cell] == golden LLR for every cell
//   rnd     random table in [-CHMAX, CHMAX], some written out of range (stored saturated: ERR.LLR_RANGE expected);
//           cells chosen per codeword bit among the entries of the right sign (wrong-sign probability 0..3 %, noisy
//           20 %), golden LLR = stored table[cell]
// DDR: codeword k at IN_ADDR + N_B k, N_B = 8 ceil(N / K), unused lanes of the last beat and fmt 2 bits [63:60]
// random (ignored by the IP). AR range and R beat count use N_B. Error calls add fmt 3 (BAD_DESC) and the input
// length 8 bytes past 2^32 for fmt 1 and 2; edge calls put fmt 1 / 2 input buffers exactly at 2^32. Some index calls
// write a table entry right after CTRL: ignored (results stay golden, read-back unchanged), ERR.LUT_BUSY.
// +MEAS=1 adds two error-free measurement calls with fmt 1 and fmt 2 (16 codewords, random hard table).
// Plusargs: +SEED +NCALL +NCWS=a,b,.. +NCWMAX +PROF (0 none, 1 moderate, 2 heavy AXI stalls / latency and
// AXI-Lite gaps) +ERRS +MEAS +NOISY (percent) +NOISYMAX +CODE_DIR +FMTMIX (percent, default 0) +PCHAN (percent of
// index calls with a channel table, default 50).
`timescale 1ns / 1ps
module tb_ldpc_dec_top #(
  parameter int P       = ldpc_code_pkg::Z,
  parameter int SH_PIPE = ldpc_pkg::SH_PIPE,
  parameter int ET_LAT  = ldpc_pkg::ET_LAT,
  parameter int QD      = ldpc_pkg::QD
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import tb_frame_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::MB, ldpc_code_pkg::NB, ldpc_code_pkg::Z, ldpc_code_pkg::N,
         ldpc_code_pkg::K, ldpc_code_pkg::LZ;

  localparam int ADDR_W = 12, IDW = 6;
  localparam int W_CH = ldpc_pkg::W_CH, W_M = ldpc_pkg::W_M, W_A = ldpc_pkg::W_A, NMS_NUM = ldpc_pkg::NMS_NUM;
  localparam bit AUPD = ldpc_pkg::AUPD;
  localparam int CHMAX = 2 ** (W_CH - 1) - 1;
  localparam longint unsigned TOP = 64'h1_0000_0000;
  localparam int OB_F = N / 8, OB_I = K / 8, OS_F = (OB_F + 7) / 8 * 8, OS_I = (OB_I + 7) / 8 * 8, GUARD = 64;
  localparam int A_ID = 'h00, A_CONFIG = 'h04, A_CTRL = 'h08, A_STATUS = 'h0C, A_ERR = 'h10, A_CYCLES = 'h14,
                 A_RDST = 'h18, A_WRST = 'h1C, A_OPS = 'h20, A_CODEID = 'h24, A_HASH = 'h28, A_CYCHI = 'h2C,
                 A_IN = 'h40, A_OUT = 'h44, A_STAT = 'h48, A_NCW = 'h4C, A_ITMAX = 'h50, A_FLAGS = 'h54,
                 A_HTH = 'h58, A_LST0 = 'h60, A_LST1 = 'h64, A_SUMIT = 'h68, A_NFAIL = 'h6C, A_MAXIT = 'h70,
                 A_NDONE = 'h74, A_NSUSP = 'h78, A_SUMH = 'h7C, A_LUT = 'h100;
  localparam int E_START_BUSY = 0, E_BAD_OP = 1, E_BAD_DESC = 2, E_MISALIGN = 3, E_RD_RESP = 4, E_WR_RESP = 5,
                 E_LLR_RANGE = 6, E_LUT_BUSY = 7;

  tb_checker c_mem = new("memory"), c_reg = new("registers"), c_axi = new("axi"), c_cyc = new("cycles"),
             c_err = new("errors"), c_prog = new("progress"), c_gold = new("gold");

  // ---------------------------------------------------------------------------------------------
  // DUT, BFM, memory
  // ---------------------------------------------------------------------------------------------
  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic [ADDR_W-1:0] s_awaddr, s_araddr;
  logic [2:0]        s_awprot, s_arprot;
  logic              s_awvalid, s_awready, s_wvalid, s_wready, s_bvalid, s_bready, s_arvalid, s_arready;
  logic              s_rvalid, s_rready;
  logic [31:0]       s_wdata, s_rdata;
  logic [3:0]        s_wstrb;
  logic [1:0]        s_bresp, s_rresp;

  logic [IDW-1:0]    arid, awid, rid, bid;
  logic [31:0]       araddr, awaddr;
  logic [7:0]        arlen, awlen;
  logic [2:0]        arsize, awsize, arprot, awprot;
  logic [1:0]        arburst, awburst, rresp, bresp;
  logic              arlock, awlock, arvalid, arready, rlast, rvalid, rready, awvalid, awready;
  logic              wlast, wvalid, wready, bvalid, bready, irq;
  logic [3:0]        arcache, awcache, arqos, awqos;
  logic [63:0]       rdata, wdata;
  logic [7:0]        wstrb;

  ldpc_dec_top #(.FCLK_MHZ(100), .P(P), .SH_PIPE(SH_PIPE), .QD(QD), .ET_LAT(ET_LAT), .ADDR_W(ADDR_W),
                 .IDW(IDW)) dut (
    .clk, .rst_n,
    .s_axi_awaddr_i (s_awaddr), .s_axi_awprot_i (s_awprot), .s_axi_awvalid_i (s_awvalid),
    .s_axi_awready_o (s_awready), .s_axi_wdata_i (s_wdata), .s_axi_wstrb_i (s_wstrb), .s_axi_wvalid_i (s_wvalid),
    .s_axi_wready_o (s_wready), .s_axi_bresp_o (s_bresp), .s_axi_bvalid_o (s_bvalid), .s_axi_bready_i (s_bready),
    .s_axi_araddr_i (s_araddr), .s_axi_arprot_i (s_arprot), .s_axi_arvalid_i (s_arvalid),
    .s_axi_arready_o (s_arready), .s_axi_rdata_o (s_rdata), .s_axi_rresp_o (s_rresp), .s_axi_rvalid_o (s_rvalid),
    .s_axi_rready_i (s_rready),
    .m_axi_arid_o (arid), .m_axi_araddr_o (araddr), .m_axi_arlen_o (arlen), .m_axi_arsize_o (arsize),
    .m_axi_arburst_o (arburst), .m_axi_arlock_o (arlock), .m_axi_arcache_o (arcache), .m_axi_arprot_o (arprot),
    .m_axi_arqos_o (arqos), .m_axi_arvalid_o (arvalid), .m_axi_arready_i (arready),
    .m_axi_rid_i (rid), .m_axi_rdata_i (rdata), .m_axi_rresp_i (rresp), .m_axi_rlast_i (rlast),
    .m_axi_rvalid_i (rvalid), .m_axi_rready_o (rready),
    .m_axi_awid_o (awid), .m_axi_awaddr_o (awaddr), .m_axi_awlen_o (awlen), .m_axi_awsize_o (awsize),
    .m_axi_awburst_o (awburst), .m_axi_awlock_o (awlock), .m_axi_awcache_o (awcache), .m_axi_awprot_o (awprot),
    .m_axi_awqos_o (awqos), .m_axi_awvalid_o (awvalid), .m_axi_awready_i (awready),
    .m_axi_wdata_o (wdata), .m_axi_wstrb_o (wstrb), .m_axi_wlast_o (wlast), .m_axi_wvalid_o (wvalid),
    .m_axi_wready_i (wready), .m_axi_bid_i (bid), .m_axi_bresp_i (bresp), .m_axi_bvalid_i (bvalid),
    .m_axi_bready_o (bready),
    .irq_o (irq));

  axil_bfm #(.ADDR_W(ADDR_W)) bfm (
    .clk, .rst_n,
    .awaddr (s_awaddr), .awprot (s_awprot), .awvalid (s_awvalid), .awready (s_awready),
    .wdata (s_wdata), .wstrb (s_wstrb), .wvalid (s_wvalid), .wready (s_wready),
    .bresp (s_bresp), .bvalid (s_bvalid), .bready (s_bready),
    .araddr (s_araddr), .arprot (s_arprot), .arvalid (s_arvalid), .arready (s_arready),
    .rdata (s_rdata), .rresp (s_rresp), .rvalid (s_rvalid), .rready (s_rready));

  axi_mem_slave #(.DW(64), .AW(32), .IDW(IDW), .MAX_LEN(15), .NAME("ddr")) mem (
    .clk, .rst_n,
    .awid_i (awid), .awaddr_i (awaddr), .awlen_i (awlen), .awsize_i (awsize), .awburst_i (awburst),
    .awvalid_i (awvalid), .awready_o (awready),
    .wdata_i (wdata), .wstrb_i (wstrb), .wlast_i (wlast), .wvalid_i (wvalid), .wready_o (wready),
    .bid_o (bid), .bresp_o (bresp), .bvalid_o (bvalid), .bready_i (bready),
    .arid_i (arid), .araddr_i (araddr), .arlen_i (arlen), .arsize_i (arsize), .arburst_i (arburst),
    .arvalid_i (arvalid), .arready_o (arready),
    .rid_o (rid), .rdata_o (rdata), .rresp_o (rresp), .rlast_o (rlast), .rvalid_o (rvalid), .rready_i (rready));

  // ---------------------------------------------------------------------------------------------
  // golden context
  // ---------------------------------------------------------------------------------------------
  chandle g;

  class cw_c;
    byte l[];                      // int8 LLRs (fmt 0: the DDR bytes; fmt 1 / 2: the golden LLR of each cell)
    int  idx[];                    // fmt 1 / 2: DDR cell values (read / grid region)
    int  iters, ok, synd, hchg, sat;
    byte hard[];
    byte img[];
    int unsigned w0, w1;
  endclass

  // ---------------------------------------------------------------------------------------------
  // call description
  // ---------------------------------------------------------------------------------------------
  class call_c;
    longint unsigned in_a, out_a, stat_a, ncw, itmax, hth;
    int  et, oe, se, oi;
    int  fmt = 0;                  // input format (N4-11)
    int  chan = -1;                // channel of the table (-1: random table)
    bit  lut_prog = 0;             // program the table before the call
    int  lut_w[64];                // bytes written to the table (int8)
    int  lut[64];                  // stored table (golden saturation of lut_w)
    bit  lut_oor = 0;              // some written byte out of range
    bit  lut_busy = 0;             // write a table entry right after CTRL (ignored, ERR.LUT_BUSY)
    cw_c cws[$];
    // expectations
    bit  exp_start = 1;
    bit [7:0] exp_err;
    string tag;
  endclass

  function automatic int ob_of(int oi); return oi ? OB_I : OB_F; endfunction
  function automatic int os_of(int oi); return oi ? OS_I : OS_F; endfunction
  function automatic int kof(int f); return f == 1 ? 16 : f == 2 ? 10 : 8; endfunction
  function automatic int bpcw(int f); return (N + kof(f) - 1) / kof(f); endfunction   // input beats per codeword
  function automatic longint unsigned nb_of(int f); return 8 * longint'(bpcw(f)); endfunction

  // ---------------------------------------------------------------------------------------------
  // monitor (negedge): call window s+1 .. e, AXI ranges
  // ---------------------------------------------------------------------------------------------
  longint unsigned cyc = 0;
  call_c   cur;                    // call whose window is being monitored (null between calls)
  bit      expect_call = 0;        // the next CTRL strobe with start / op 1 is the call's s
  bit      in_call = 0;
  longint  s_cyc = -1, e_probe = -1, last_b = -1, last_cwd = -1;
  int      n_inwait = 0, n_hdwait = 0, n_rdy = 0, n_ar = 0, n_rbeat = 0, n_aw = 0, n_wbeat = 0, n_cwd = 0;
  int      tot_ar = 0, tot_aw = 0, max_satf = 0;
  longint  cwd_t[$];
  int      n_calls_ok = 0, n_calls_rej = 0, n_cw_total = 0, n_badop = 0, n_busyw = 0;

  always @(negedge clk) if (rst_n) begin
    cyc++;
    // CTRL strobe of an expected call
    if (dut.reg_we && dut.reg_wa[7:0] == 8'(A_CTRL) && dut.reg_wd[0] && dut.reg_wd[7:4] == 4'd1 && expect_call) begin
      expect_call = 0;
      in_call = 1;
      s_cyc = cyc; e_probe = -1; last_b = -1; last_cwd = -1;
      n_inwait = 0; n_hdwait = 0; n_rdy = 0; n_ar = 0; n_rbeat = 0; n_aw = 0; n_wbeat = 0; n_cwd = 0;
      cwd_t.delete();
    end else if (in_call) begin
      if (dut.u_core.in_wait_o && n_rdy < cur.ncw) n_inwait++;
      if (dut.u_core.hd_wait_o) n_hdwait++;
      if (dut.u_ld.rdy_o) n_rdy++;
      if (dut.u_core.cw_done_o) begin last_cwd = cyc; cwd_t.push_back(cyc); n_cwd++; end
      if (bvalid && bready) last_b = cyc;
      if (dut.call_end) begin
        if (e_probe >= 0) c_cyc.fail($sformatf("second call_end in call %s", cur.tag));
        e_probe = cyc;
        in_call = 0;
      end
    end
    if (int'(dut.u_satf.level_o) > max_satf) max_satf = int'(dut.u_satf.level_o);
    // AXI requests
    if (arvalid && arready) begin
      automatic longint unsigned a = araddr, b = a + 8 * (longint'(arlen) + 1);
      tot_ar++;
      n_ar++;
      if (cur == null || a < cur.in_a || b > cur.in_a + nb_of(cur.fmt) * cur.ncw)
        c_axi.fail($sformatf("AR 0x%0h len %0d outside the input area (call %s)", a, arlen, cur == null ? "-" : cur.tag));
      else c_axi.pass();
    end
    if (rvalid && rready) n_rbeat++;
    if (awvalid && awready) begin
      automatic longint unsigned a = awaddr, b = a + 8 * (longint'(awlen) + 1);
      automatic bit ok = 0;
      tot_aw++;
      n_aw++;
      if (cur != null) begin
        if (cur.oe && a >= cur.out_a && b <= cur.out_a + longint'(os_of(cur.oi)) * cur.ncw) ok = 1;
        if (cur.se && a >= cur.stat_a && b <= cur.stat_a + 8 * cur.ncw) ok = 1;
      end
      if (ok) c_axi.pass();
      else c_axi.fail($sformatf("AW 0x%0h len %0d outside the enabled output areas (call %s)", a, awlen, cur == null ? "-" : cur.tag));
    end
    if (wvalid && wready) n_wbeat++;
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
  task automatic rd_chk(int a, logic [31:0] e, string what);
    logic [31:0] d;
    rd(a, d);
    if (d === e) c_reg.pass();
    else c_reg.fail($sformatf("%s: register 0x%02h = 0x%08h, expected 0x%08h", what, a, d, e));
  endtask

  // ---------------------------------------------------------------------------------------------
  // frames
  // ---------------------------------------------------------------------------------------------
  int noisy_pct = 5, noisy_max = 8, prof = 0;
  int filt_nw = 1;

  function automatic byte oor_val();
    int v = $urandom_range(CHMAX + 1, 127);
    case ($urandom_range(5))
      0: return -128;
      1: return byte'(CHMAX + 1);
      2: return byte'(-(CHMAX + 1));
      3: return 127;
      default: return byte'($urandom_range(1) ? v : -v);
    endcase
  endfunction

  // frame with golden iteration count n (ET-A, cap 20): |LLR| 1..CHMAX, nw wrong signs (adapted)
  task automatic filt_frame(int n, ref byte l[]);
    int tries = 0;
    fr_cfg(g, W_CH, W_M, W_A, NMS_NUM, 20, 1, AUPD);
    forever begin
      byte cw[], h[];
      int it, sy, ok;
      fr_cw(g, cw);
      l = new[N]; h = new[N];
      foreach (l[i]) l[i] = byte'((cw[i] ? -1 : 1) * $urandom_range(1, CHMAX));
      for (int e = 0; e < filt_nw; e++) begin int p = $urandom_range(N - 1); l[p] = -l[p]; end
      ok = gd_decode(g, l, h, it, sy);
      tries++;
      if (ok == 1 && it == n) break;
      if (ok == 1 && it < n) filt_nw++;
      else if (filt_nw > 0) filt_nw--;
      if (tries > 50000) $fatal(1, "TB_CFG no frame with %0d iterations", n);
    end
  endtask

  // kind: 0 random, 1 error-free, 2 noisy, 3 some out-of-range bytes, 4 all out of range, 5 filtered (n = arg)
  task automatic make_frame(int kind, int arg, ref byte l[]);
    byte cw[];
    case (kind)
      1: begin fr_cw(g, cw); l = new[N]; hard_llr(cw, CHMAX, l); end
      2: fr_rnd(g, CHMAX, 200, l);
      3: begin
        int ne = $urandom_range(1, 20);
        fr_rnd(g, CHMAX, $urandom_range(0, 20), l);
        for (int i = 0; i < ne; i++) begin
          int p = (i == 0 && $urandom_range(1)) ? 0 : (i == 1 && $urandom_range(1)) ? N - 1 : $urandom_range(N - 1);
          l[p] = oor_val();
        end
      end
      4: begin
        fr_cw(g, cw); l = new[N];
        foreach (l[i]) begin
          byte v = oor_val();
          if (v == -128) l[i] = cw[i] ? -128 : 127;
          else l[i] = byte'((cw[i] ? -1 : 1) * ((v < 0) ? -int'(v) : int'(v)));
        end
      end
      5: filt_frame(arg, l);
      default: fr_rnd(g, CHMAX, $urandom_range(0, 30), l);
    endcase
  endtask

  // ---------------------------------------------------------------------------------------------
  // input formats 1 / 2 (N4-11): channels, table, frames
  // ---------------------------------------------------------------------------------------------
  chandle ch [$];
  int     ch_nreg [$], ch_npt [$];
  int     fmtmix = 0, pchan = 50;
  int     hw_lut [64];                     // table stored in the DUT (model)
  longint unsigned fr_stream = 0;
  int     n_idx_calls [3], n_chan_calls = 0, n_lutbusy = 0, n_lutoor = 0;

  // table of call c: chan -> golden entries (others random), else random in range with some out-of-range bytes
  function automatic void make_lut(call_c c);
    c.lut_oor = 0;
    for (int i = 0; i < 64; i++) begin
      int x = int'($urandom_range(2 * CHMAX)) - CHMAX;
      if (c.chan < 0 && $urandom_range(19) == 0) begin
        x = int'(oor_val());
        c.lut_oor = 1;
      end
      if (c.chan >= 0) begin
        if (c.fmt == 2 && i <= ch_npt[c.chan]) x = gd_ch_llr(ch[c.chan], i);
        if (c.fmt == 1 && i < ch_nreg[c.chan]) x = gd_ch_lut(ch[c.chan], i);
      end
      c.lut_w[i] = x;
      c.lut[i]   = gd_llr_sat(x, W_CH);
    end
    // a random table needs entries of both signs among the used ones
    if (c.chan < 0) begin
      c.lut[0] = CHMAX; c.lut_w[0] = CHMAX;
      c.lut[1] = -1;    c.lut_w[1] = -1;
    end
  endfunction

  // one codeword of an index call: DDR cells w.idx and golden LLRs w.l
  task automatic make_idx_frame(call_c c, int pf_pm, cw_c w);
    int m = (c.fmt == 1) ? 16 : 64;
    w.idx = new[N];
    w.l   = new[N];
    if (c.chan >= 0) begin
      byte u[], cw[], q[], l[];
      u = new[K]; cw = new[N]; q = new[N]; l = new[N];
      if (gd_frame(g, ch[c.chan], 64'h5EED_0000 + 64'(c.chan), fr_stream++, 0, u, cw, q, l) != 0)
        $fatal(1, "TB_GOLDEN gd_frame");
      foreach (w.idx[j]) begin
        w.idx[j] = (c.fmt == 2) ? int'(q[j]) : gd_ch_reg(ch[c.chan], int'(q[j]));
        w.l[j]   = l[j];
        if (c.lut[w.idx[j]] == int'(l[j])) c_gold.pass();
        else c_gold.fail($sformatf("fmt %0d cell %0d: q %0d index %0d table %0d golden LLR %0d", c.fmt, j, q[j],
                                   w.idx[j], c.lut[w.idx[j]], l[j]));
      end
    end else begin
      byte cw[];
      int pos[$], neg[$];
      for (int i = 0; i < m; i++) if (c.lut[i] > 0) pos.push_back(i); else if (c.lut[i] < 0) neg.push_back(i);
      fr_cw(g, cw);
      foreach (w.idx[j]) begin
        bit wrong = $urandom_range(999) < pf_pm;
        if (pf_pm > 0 && $urandom_range(99) == 0) w.idx[j] = $urandom_range(m - 1);
        else if ((cw[j] != 0) != wrong) w.idx[j] = neg[$urandom_range(neg.size() - 1)];
        else w.idx[j] = pos[$urandom_range(pos.size() - 1)];
        w.l[j] = byte'(c.lut[w.idx[j]]);
      end
    end
  endtask

  // DDR image of a codeword in the call's format (beats of 8 bytes, unused lanes random)
  function automatic void put_input(call_c c, int k);
    longint unsigned a = c.in_a + nb_of(c.fmt) * k;
    if (c.fmt == 0) begin
      for (int i = 0; i < N; i++) mem.bd_write8(a + i, byte'(c.cws[k].l[i]));
    end else begin
      int kk = kof(c.fmt), wd = (c.fmt == 1) ? 4 : 6;
      for (int b = 0; b < bpcw(c.fmt); b++) begin
        logic [63:0] d = {$urandom, $urandom};
        for (int l = 0; l < kk && b * kk + l < N; l++) begin
          logic [7:0] x = 8'(c.cws[k].idx[b * kk + l]);
          for (int t = 0; t < wd; t++) d[wd * l + t] = x[t];
        end
        for (int i = 0; i < 8; i++) mem.bd_write8(a + 8 * b + i, d[8*i +: 8]);
      end
    end
  endfunction

  // program the table (all entries, random order, junk above [7:0]) and read every entry back
  task automatic prog_lut(call_c c);
    int ord[64];
    foreach (ord[i]) ord[i] = i;
    ord.shuffle();
    foreach (ord[i]) begin
      wr(A_LUT + 4 * ord[i], {8'($urandom), 16'($urandom), 8'(c.lut_w[ord[i]])});
      hw_lut[ord[i]] = c.lut[ord[i]];
    end
    for (int i = 0; i < 64; i++) rd_chk(A_LUT + 4 * i, 32'(hw_lut[i]), $sformatf("LUT[%0d] read-back", i));
    if (c.lut_oor) n_lutoor++;
  endtask

  function automatic void golden(call_c c, cw_c w);
    byte ls[];
    int it, sy, nsat;
    ls = new[N];
    w.hard = new[N];
    nsat = gd_llr_sat_vec(w.l, N, W_CH, ls);
    if (nsat < 0) $fatal(1, "TB_GOLDEN gd_llr_sat_vec");
    w.sat = nsat > 0;
    fr_cfg(g, W_CH, W_M, W_A, NMS_NUM, int'(c.itmax), c.et, AUPD);
    w.ok = gd_decode(g, ls, w.hard, it, sy);
    if (w.ok < 0) $fatal(1, "TB_GOLDEN gd_decode");
    w.iters = it; w.synd = sy; w.hchg = gd_hchg(g);
    w.img = new[ob_of(c.oi)];
    if (gd_pack_bits(w.hard, c.oi ? K : N, w.img) != 0) $fatal(1, "TB_GOLDEN gd_pack_bits");
    gd_status(w.iters, w.ok, w.synd, w.hchg, w.sat, w.w0, w.w1);
  endfunction

  // ---------------------------------------------------------------------------------------------
  // address allocation: 16 MiB windows, distinct per call area; optional 2^32 edge
  // ---------------------------------------------------------------------------------------------
  function automatic longint unsigned place(int win, longint unsigned len);
    longint unsigned base = longint'(win) << 24;
    longint unsigned room = (64'h100_0000 - len - 2 * GUARD) / 8;
    return base + GUARD + 8 * longint'($urandom_range(0, int'(room > 100000 ? 100000 : room)));
  endfunction

  // ---------------------------------------------------------------------------------------------
  // memory preparation and image check
  // ---------------------------------------------------------------------------------------------
  byte unsigned pat [longint unsigned];   // guard / background pattern of the output areas

  function automatic void fill_area(longint unsigned a, longint unsigned len);
    longint unsigned lo = (a >= GUARD) ? a - GUARD : 0, hi = a + len + GUARD;
    if (hi > TOP) hi = TOP;
    for (longint unsigned x = lo; x < hi; x++) begin
      byte unsigned v = byte'($urandom);
      pat[x] = v;
      mem.bd_write8(x, v);
    end
  endfunction

  function automatic void check_area(call_c c, bit is_out);
    longint unsigned a = is_out ? c.out_a : c.stat_a;
    longint unsigned len = is_out ? longint'(os_of(c.oi)) * c.ncw : 8 * c.ncw;
    longint unsigned lo = (a >= GUARD) ? a - GUARD : 0, hi = a + len + GUARD;
    int nbad = 0, nimg = 0;
    if (hi > TOP) hi = TOP;
    for (longint unsigned x = lo; x < hi; x++) begin
      byte unsigned got = mem.bd_read8(x), exp;
      bit img = 0;
      exp = pat[x];
      if (x >= a && x < a + len) begin
        longint unsigned o = x - a;
        if (is_out && c.oe) begin
          int k = int'(o / os_of(c.oi)), i = int'(o % os_of(c.oi));
          if (i < ob_of(c.oi)) begin exp = byte'(c.cws[k].img[i]); img = 1; end
        end else if (!is_out && c.se) begin
          int k = int'(o / 8), i = int'(o % 8);
          exp = (i < 4) ? c.cws[k].w0[8*i +: 8] : c.cws[k].w1[8*(i-4) +: 8];
          img = 1;
        end
      end
      if (got === exp) begin c_mem.pass(); nimg += img; end
      else begin
        nbad++;
        if (nbad <= 4)
          c_mem.fail($sformatf("call %s %s byte 0x%0h (offset %0d): 0x%02h, expected 0x%02h (%s)", c.tag,
                               is_out ? "out" : "stat", x, longint'(x) - longint'(a), got, exp, img ? "image" : "guard"));
        else c_mem.fail("");
      end
      pat.delete(x);
    end
  endfunction

  // ---------------------------------------------------------------------------------------------
  // one call
  // ---------------------------------------------------------------------------------------------
  logic [31:0] r_ops = 0;          // OPS before the call
  int          ncall_done = 0;
  int          meas = 0;

  // descriptor programming (random order, all registers)
  task automatic prog_desc(call_c c);
    int ord[7] = '{0, 1, 2, 3, 4, 5, 6};
    ord.shuffle();
    foreach (ord[i])
      case (ord[i])
        0: wr(A_IN, 32'(c.in_a));
        1: wr(A_OUT, 32'(c.out_a));
        2: wr(A_STAT, 32'(c.stat_a));
        3: wr(A_NCW, 32'(c.ncw));
        4: wr(A_ITMAX, 32'(c.itmax));
        5: wr(A_FLAGS, {25'd0, 2'(c.fmt), 1'(c.oi), 1'(c.se), 1'(c.oe), 2'(c.et)});
        default: wr(A_HTH, 32'(c.hth));
      endcase
  endtask

  task automatic run_call(call_c c, bit junk_writes, bit busy_ctrl, int rd_errw, int wr_errw);
    logic [31:0] st;
    longint t0;
    int sumit = 0, nfail = 0, maxit = 0, nsusp = 0, polls = 0, lb_e = -1;
    longint unsigned sumh = 0;
    bit any_sat = 0;
    // memory: input, output / status background
    foreach (c.cws[k]) put_input(c, k);
    fill_area(c.out_a, longint'(os_of(c.oi)) * c.ncw);
    fill_area(c.stat_a, 8 * c.ncw);
    mem.inj_clear();
    c.exp_err = 0;
    if (rd_errw) begin
      longint unsigned lo = c.in_a + 8 * longint'($urandom_range(0, int'(nb_of(c.fmt) * c.ncw / 8 - 1)));
      mem.inj_rd_err(lo, lo + 8 * rd_errw, $urandom_range(1) ? 2'b10 : 2'b11);
      c.exp_err[E_RD_RESP] = 1;
    end
    if (wr_errw && (c.oe || c.se)) begin
      longint unsigned lo = c.oe ? c.out_a + longint'(os_of(c.oi)) * $urandom_range(0, int'(c.ncw) - 1)
                                 : c.stat_a + 8 * longint'($urandom_range(0, int'(c.ncw) - 1));
      mem.inj_wr_err(lo, lo + 8, $urandom_range(1) ? 2'b10 : 2'b11);
      c.exp_err[E_WR_RESP] = 1;
    end
    foreach (c.cws[k]) begin
      any_sat |= c.cws[k].sat;
      sumit += c.cws[k].iters;
      nfail += !c.cws[k].ok;
      if (c.cws[k].iters > maxit) maxit = c.cws[k].iters;
      nsusp += c.cws[k].ok && longint'(c.cws[k].hchg) >= c.hth;
      sumh += c.cws[k].hchg;
    end
    if (sumh > 64'hFFFF_FFFF) sumh = 64'hFFFF_FFFF;
    if (any_sat) c.exp_err[E_LLR_RANGE] = 1;
    if (c.lut_prog) begin
      prog_lut(c);
      if (c.lut_oor) c.exp_err[E_LLR_RANGE] = 1;
    end
    prog_desc(c);
    cur = c;
    expect_call = 1;
    wr(A_CTRL, 32'h11);
    if (expect_call) begin c_prog.fail($sformatf("call %s: CTRL strobe not seen", c.tag)); expect_call = 0; end
    // during the call: junk descriptor writes, CTRL while busy, STATUS polling
    t0 = cyc;
    // table write right after the start (the call is still in its check or reading): ignored, ERR.LUT_BUSY
    if (c.lut_busy) begin
      automatic int e = $urandom_range(63);
      lb_e = e;
      wr(A_LUT + 4 * e, $urandom);
      c.exp_err[E_LUT_BUSY] = 1;
      n_lutbusy++;
      c.lut_busy = 0;
      c.tag = $sformatf("%s_lutbusy%0d", c.tag, e);
    end
    // CTRL while busy right after the start (the call cannot end within a few AXI-Lite writes: it reads N NCW bytes)
    if (busy_ctrl) begin
      logic [31:0] v = $urandom_range(1) ? 32'h11 : 32'h21;
      wr(A_CTRL, v);
      c.exp_err[E_START_BUSY] = 1;
      if (v[7:4] != 1) c.exp_err[E_BAD_OP] = 1;
      n_busyw++;
    end
    if (junk_writes) begin
      wr(A_IN, $urandom); wr(A_NCW, $urandom); wr(A_FLAGS, $urandom); wr(A_ITMAX, $urandom); wr(A_HTH, $urandom);
      wr(A_OUT, $urandom); wr(A_STAT, $urandom);
    end
    do begin
      repeat ($urandom_range(0, prof == 0 ? 20 : 200)) @(posedge clk);
      rd(A_STATUS, st);
      polls++;
      // generous bound: (iterations + 2) x 700 x D cycles of decoding and 8 cycles per input beat per codeword
      if (cyc - t0 > 200000 + c.ncw * ((c.itmax + 2) * 700 * (Z / P) + N)) begin
        c_prog.fail($sformatf("call %s: timeout after %0d cycles", c.tag, cyc - t0));
        break;
      end
    end while (st[0]);
    repeat (2) @(posedge clk);
    cur = null;
    // ---- status, error and counters
    if (st === {29'd0, c.exp_err != 0, 1'b1, 1'b0}) c_reg.pass();
    else c_reg.fail($sformatf("call %s: STATUS 0x%08h, expected done 1 err_any %b", c.tag, st, c.exp_err != 0));
    rd_chk(A_ERR, 32'(c.exp_err), $sformatf("call %s ERR", c.tag));
    if (irq === 1'b1) c_reg.pass(); else c_reg.fail($sformatf("call %s: irq_o %b after the call", c.tag, irq));
    // end cycle: last B (an output on) or last core cw_done + 2 (out_pack releases the last half)
    begin
      longint e_ind = (c.oe || c.se) ? last_b : last_cwd + 2;
      if (e_probe == e_ind && e_ind > s_cyc) c_cyc.pass();
      else c_cyc.fail($sformatf("call %s: call_end at %0d, expected %0d (s %0d, last B %0d, last cw_done %0d)", c.tag,
                                e_probe, e_ind, s_cyc, last_b, last_cwd));
      rd_chk(A_CYCLES, 32'(e_ind - s_cyc), $sformatf("call %s CYCLES", c.tag));
      rd_chk(A_CYCHI, 32'((e_ind - s_cyc) >> 32), $sformatf("call %s CYCLES_HI", c.tag));
    end
    rd_chk(A_RDST, n_inwait, $sformatf("call %s RD_STALL", c.tag));
    rd_chk(A_WRST, n_hdwait, $sformatf("call %s WR_STALL", c.tag));
    rd_chk(A_OPS, r_ops + 1, $sformatf("call %s OPS", c.tag));
    r_ops++;
    rd_chk(A_NDONE, 32'(c.ncw), $sformatf("call %s NCW_DONE", c.tag));
    rd_chk(A_LST0, c.cws[c.ncw - 1].w0, $sformatf("call %s LAST_ST0", c.tag));
    rd_chk(A_LST1, c.cws[c.ncw - 1].w1, $sformatf("call %s LAST_ST1", c.tag));
    rd_chk(A_SUMIT, sumit, $sformatf("call %s SUM_ITERS", c.tag));
    rd_chk(A_NFAIL, nfail, $sformatf("call %s NFAIL", c.tag));
    rd_chk(A_MAXIT, maxit, $sformatf("call %s MAX_ITERS", c.tag));
    rd_chk(A_NSUSP, nsusp, $sformatf("call %s NSUSP", c.tag));
    rd_chk(A_SUMH, 32'(sumh), $sformatf("call %s SUM_HCHG", c.tag));
    if (!junk_writes) begin
      rd_chk(A_IN, 32'(c.in_a), "IN_ADDR read-back");
      rd_chk(A_NCW, 32'(c.ncw), "NCW read-back");
      rd_chk(A_FLAGS, {25'd0, 2'(c.fmt), 1'(c.oi), 1'(c.se), 1'(c.oe), 2'(c.et)}, "FLAGS read-back");
    end
    // the table is unchanged by an ignored write during the call
    for (int i = 0; i < 64; i += 9) rd_chk(A_LUT + 4 * i, 32'(hw_lut[i]), $sformatf("call %s LUT[%0d] after the call", c.tag, i));
    if (lb_e >= 0) rd_chk(A_LUT + 4 * lb_e, 32'(hw_lut[lb_e]), $sformatf("call %s LUT[%0d] after the ignored write", c.tag, lb_e));
    // ---- AXI counts
    if (n_rbeat == bpcw(c.fmt) * int'(c.ncw)) c_axi.pass();
    else c_axi.fail($sformatf("call %s: %0d R beats, expected %0d", c.tag, n_rbeat, bpcw(c.fmt) * int'(c.ncw)));
    if (n_wbeat == int'(c.ncw) * ((c.oe ? (ob_of(c.oi) + 7) / 8 : 0) + (c.se ? 1 : 0))) c_axi.pass();
    else c_axi.fail($sformatf("call %s: %0d W beats", c.tag, n_wbeat));
    if (n_cwd == int'(c.ncw)) c_prog.pass(); else c_prog.fail($sformatf("call %s: %0d core cw_done", c.tag, n_cwd));
    // ---- memory
    check_area(c, 1);
    check_area(c, 0);
    // ---- clear ERR
    if (c.exp_err != 0) begin
      wr(A_ERR, 32'hFF);
      rd_chk(A_ERR, 0, "ERR after W1C");
      rd_chk(A_STATUS, 32'h2, "STATUS after W1C");
    end
    // ---- report
    begin
      longint sp = 0, sp_min = -1, sp_max = 0;
      for (int k = 1; k < cwd_t.size(); k++) begin
        longint d2 = cwd_t[k] - cwd_t[k-1];
        sp += d2;
        if (sp_min < 0 || d2 < sp_min) sp_min = d2;
        if (d2 > sp_max) sp_max = d2;
      end
      $display("CALL %s: fmt %0d chan %0d ncw %0d itmax %0d et %0d oe %0d se %0d oi %0d | CYCLES %0d (%.1f / cw) cw_done spacing mean %.1f min %0d max %0d | RD_STALL %0d WR_STALL %0d | ok %0d/%0d iters %0d sat %0d err 0x%02h",
               c.tag, c.fmt, c.chan, c.ncw, c.itmax, c.et, c.oe, c.se, c.oi, e_probe - s_cyc, real'(e_probe - s_cyc) / c.ncw,
               cwd_t.size() > 1 ? real'(sp) / (cwd_t.size() - 1) : 0.0, sp_min, sp_max, n_inwait, n_hdwait,
               int'(c.ncw) - nfail, c.ncw, sumit, any_sat, c.exp_err);
    end
    n_calls_ok++;
    n_idx_calls[c.fmt]++;
    n_cw_total += int'(c.ncw);
    ncall_done++;
  endtask

  // rejected call (descriptor check): exp_err holds BAD_DESC / MISALIGN
  task automatic run_bad(call_c c);
    logic [31:0] st;
    int ar0 = tot_ar, aw0 = tot_aw;
    prog_desc(c);
    cur = c;
    expect_call = 1;
    wr(A_CTRL, 32'h11);
    begin
      automatic longint t0 = cyc;
      do rd(A_STATUS, st); while (st[0] && cyc - t0 < 10000);
    end
    repeat (20) @(posedge clk);
    cur = null;
    if (st === {29'd0, 1'b1, 1'b0, 1'b0}) c_err.pass();
    else c_err.fail($sformatf("rejected call %s: STATUS 0x%08h (expected err_any, done 0, busy 0)", c.tag, st));
    begin
      logic [31:0] e;
      rd(A_ERR, e);
      if (e === 32'(c.exp_err)) c_err.pass();
      else c_err.fail($sformatf("rejected call %s: ERR 0x%02h, expected 0x%02h", c.tag, e, c.exp_err));
    end
    rd_chk(A_CYCLES, 2, $sformatf("rejected %s CYCLES (C_CHK)", c.tag));
    rd_chk(A_OPS, r_ops, $sformatf("rejected %s OPS", c.tag));
    rd_chk(A_NDONE, 0, $sformatf("rejected %s NCW_DONE", c.tag));
    rd_chk(A_SUMIT, 0, $sformatf("rejected %s SUM_ITERS", c.tag));
    if (tot_ar == ar0 && tot_aw == aw0 && e_probe < 0) c_err.pass();
    else c_err.fail($sformatf("rejected call %s: AXI traffic (AR %0d AW %0d) or call_end (%0d)", c.tag, tot_ar - ar0,
                              tot_aw - aw0, e_probe));
    if (irq === 1'b0) c_err.pass(); else c_err.fail($sformatf("rejected call %s: irq_o still 1", c.tag));
    if (!in_call) c_err.fail($sformatf("rejected call %s: CTRL strobe not seen", c.tag));
    in_call = 0;
    wr(A_ERR, 32'hFF);
    rd_chk(A_STATUS, 0, "STATUS after W1C of a rejected call");
    n_calls_rej++;
  endtask

  // ---------------------------------------------------------------------------------------------
  // call construction
  // ---------------------------------------------------------------------------------------------
  int ncws[$];
  int ncwmax = 4;
  int itmax_set[7] = '{1, 2, 3, 5, 8, 20, 63};

  task automatic build_call(call_c c, int ncw, int idx, int mix, int fmt_force = -1);
    int w[3];
    bit oor;
    c.ncw = ncw;
    // input format (N4-11): no extra random draws without +FMTMIX (the int8-only runs keep their stimulus)
    if (fmt_force >= 0) c.fmt = fmt_force;
    else if (fmtmix > 0 && idx < 3) c.fmt = (idx + 1) % 3;   // first calls: fmt 1, 2, 0 (every format occurs)
    else if (fmtmix > 0) c.fmt = ($urandom_range(99) < fmtmix) ? 1 + $urandom_range(1) : 0;
    if (c.fmt != 0) begin
      c.lut_prog = 1;
      c.chan = -1;
      if (fmt_force < 0 && $urandom_range(99) < pchan) begin
        do c.chan = $urandom_range(ch.size() - 1); while (c.fmt == 1 && ch_nreg[c.chan] > 16);
        n_chan_calls++;
      end
      make_lut(c);
    end else if (fmtmix > 0 && $urandom_range(3) == 0) begin
      c.lut_prog = 1;              // an int8 call may reprogram the table too (it does not use it)
      make_lut(c);
    end
    c.et = $urandom_range(2);
    c.itmax = itmax_set[$urandom_range(6)];
    c.oe = idx[0]; c.se = idx[1]; c.oi = idx[2];
    if (idx % 8 == 0) begin c.oe = 1; c.se = 1; end
    c.hth = ($urandom_range(3) == 0) ? 0 : $urandom_range(0, 3 * N);
    // three distinct windows
    w[0] = $urandom_range(1, 80); w[1] = $urandom_range(81, 160); w[2] = $urandom_range(161, 250);
    w.shuffle();
    c.in_a   = place(w[0], nb_of(c.fmt) * ncw);
    c.out_a  = place(w[1], longint'(OS_F) * ncw);
    c.stat_a = place(w[2], 8 * ncw);
    oor = $urandom_range(1);          // half of the calls without out-of-range bytes
    for (int k = 0; k < ncw; k++) begin
      cw_c x = new;
      int u = $urandom_range(99), kind;
      if (mix == 1) kind = 1;                      // error-free
      else if (mix == 2) kind = 5;                 // filtered (n = 5)
      else if (mix >= 3) kind = 2;                 // noisy
      else if (u < 45) kind = 0;
      else if (u < 65) kind = 1;
      else if (u < 65 + noisy_pct && c.itmax <= noisy_max) kind = 2;
      else if (u < 85) kind = oor ? 3 : 0;
      else kind = oor ? 4 : 1;
      if (c.fmt != 0) make_idx_frame(c, kind == 1 ? 0 : kind == 2 ? 200 : $urandom_range(0, 30), x);
      else make_frame(kind, 5, x.l);
      golden(c, x);
      c.cws.push_back(x);
    end
    c.tag = $sformatf("%0d", idx);
  endtask

  task automatic error_calls();
    call_c b;
    // BAD_DESC causes alone, MISALIGN of each used address, both
    for (int i = 0; i < 17; i++) begin
      b = new;
      b.ncw = 3; b.itmax = 5; b.et = 1; b.oe = 1; b.se = 1; b.oi = 0; b.hth = 0;
      b.in_a = 64'h1000_0000; b.out_a = 64'h2000_0000; b.stat_a = 64'h3000_0000;
      b.exp_err = 7'b0000100;
      case (i)
        0: begin b.ncw = 0; b.tag = "ncw0"; end
        1: begin b.ncw = 65536; b.tag = "ncw65536"; end
        2: begin b.itmax = 0; b.tag = "itmax0"; end
        3: begin b.itmax = 64; b.tag = "itmax64"; end
        4: begin b.et = 3; b.tag = "et3"; end
        5: begin b.in_a = TOP - longint'(N) * b.ncw + 8; b.tag = "in_2^32+8"; end
        6: begin b.out_a = TOP - longint'(OS_F) * b.ncw + 8; b.tag = "out_2^32+8"; end
        7: begin b.oi = 1; b.out_a = TOP - longint'(OS_I) * b.ncw + 8; b.tag = "out_info_2^32+8"; end
        8: begin b.stat_a = TOP - 8 * b.ncw + 8; b.tag = "stat_2^32+8"; end
        9: begin b.in_a += 4; b.exp_err = 7'b0001000; b.tag = "mis_in"; end
        10: begin b.out_a += 1; b.exp_err = 7'b0001000; b.tag = "mis_out"; end
        11: begin b.stat_a += 2; b.exp_err = 7'b0001000; b.tag = "mis_stat"; end
        12: begin b.ncw = 0; b.stat_a += 6; b.exp_err = 7'b0001100; b.tag = "ncw0+mis_stat"; end
        13: begin b.fmt = 3; b.tag = "fmt3"; end
        14: begin b.fmt = 1; b.in_a = TOP - nb_of(1) * b.ncw + 8; b.tag = "in_f1_2^32+8"; end
        15: begin b.fmt = 2; b.in_a = TOP - nb_of(2) * b.ncw + 8; b.tag = "in_f2_2^32+8"; end
        default: begin
          // t8 only differs: OUT + OB * NCW fits, OUT + OS * NCW does not (OS > OB); else an out-of-range ITER_MAX
          // aligned OUT with OUT + OB * NCW <= 2^32 < OUT + OS * NCW
          if (OS_F != OB_F) begin b.out_a = TOP - (longint'(OB_F) * b.ncw + 7) / 8 * 8; b.tag = "out_OB_fits_OS_not"; end
          else begin b.itmax = 32'hFFFF_FFFF; b.tag = "itmax_ffffffff"; end
        end
      endcase
      run_bad(b);
    end
    // BAD_OP while idle: nothing but ERR.BAD_OP
    for (int i = 0; i < 3; i++) begin
      automatic logic [31:0] v[3] = '{32'h01, 32'h21, 32'hF1};
      logic [31:0] st0;
      rd(A_STATUS, st0);
      wr(A_CTRL, v[i]);
      rd_chk(A_ERR, 32'h2, $sformatf("BAD_OP 0x%02h", v[i]));
      rd_chk(A_STATUS, {29'd0, 1'b1, st0[1], 1'b0}, "STATUS after BAD_OP (done_sticky unchanged)");
      rd_chk(A_OPS, r_ops, "OPS after BAD_OP");
      wr(A_ERR, 32'h2);
      n_badop++;
    end
  endtask

  // ---------------------------------------------------------------------------------------------
  // main
  // ---------------------------------------------------------------------------------------------
  initial begin
    automatic string dir = "../../model/code", ncws_s = "";
    automatic int ncall = 4, errs = 0, seed;
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("NCALL=%d", ncall));
    void'($value$plusargs("NCWS=%s", ncws_s));
    void'($value$plusargs("NCWMAX=%d", ncwmax));
    void'($value$plusargs("PROF=%d", prof));
    void'($value$plusargs("ERRS=%d", errs));
    void'($value$plusargs("MEAS=%d", meas));
    void'($value$plusargs("NOISY=%d", noisy_pct));
    void'($value$plusargs("NOISYMAX=%d", noisy_max));
    void'($value$plusargs("CODE_DIR=%s", dir));
    void'($value$plusargs("FMTMIX=%d", fmtmix));
    void'($value$plusargs("PCHAN=%d", pchan));
    begin
      automatic string t = "";
      for (int i = 0; i <= ncws_s.len(); i++)
        if (i == ncws_s.len() || ncws_s[i] == ",") begin if (t.len()) ncws.push_back(t.atoi()); t = ""; end
        else t = {t, string'(ncws_s[i])};
    end
    g = fr_open(dir);
    // channels for the index formats (fmt 1 needs <= 16 read regions; page 2 levels 7 has 29)
    if (fmtmix > 0 || meas) begin
      automatic int  pg[6] = '{0, 0, 1, 2, 2, 1};
      automatic int  lv[6] = '{7, 3, 7, 3, 7, 1};
      automatic real al[6] = '{2.0, 1.6, 1.5, 1.4, 1.5, 1.2};   // raw BER about 3e-3 .. 1.3e-2
      foreach (pg[i]) begin
        automatic chandle h = gd_ch_open("../../data/params/tlc_cui2021.txt", 30, 3000, al[i], pg[i], 15, 2.0, lv[i], 2,
                                         W_CH, 3.0, CHMAX < 15 ? CHMAX : 15);
        if (h == null) $fatal(1, "TB_GOLDEN gd_ch_open page %0d levels %0d", pg[i], lv[i]);
        ch.push_back(h);
        ch_nreg.push_back(gd_ch_info(h, CH_NREG));
        ch_npt.push_back(gd_ch_info(h, CH_NPT));
      end
    end
    $display("tb_ldpc_dec_top: code %s N %0d K %0d Z %0d P %0d SH_PIPE %0d ET_LAT %0d QD %0d | seed %0d calls %0d ncws %s ncwmax %0d prof %0d errs %0d meas %0d noisy %0d%% (itmax <= %0d)",
             CODE_NAME, N, K, Z, P, SH_PIPE, ET_LAT, QD, seed, ncall, ncws_s, ncwmax, prof, errs, meas, noisy_pct, noisy_max);
    case (prof)
      0: begin mem.cfg_stall(0, 0, 0, 0, 0); mem.cfg_lat(1, 1, 1, 1); bfm.maxd = 0; end
      1: begin mem.cfg_stall(10, 10, 10, 10, 10); mem.cfg_lat(1, 12, 1, 12); bfm.maxd = 2; end
      default: begin mem.cfg_stall(40, 40, 40, 40, 40); mem.cfg_lat(1, 40, 1, 40); bfm.maxd = 4; end
    endcase
    repeat (3) @(posedge clk);
    #2 rst_n = 1'b0;
    repeat (2) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    repeat (5) @(posedge clk);
    // ---- constants and reset values
    begin
      byte tb[];
      int unsigned h;
      tb = new[2 * MB * NB];
      for (int r = 0; r < MB; r++) for (int c2 = 0; c2 < NB; c2++) begin
        automatic int s = gd_shift(g, r, c2);
        tb[2 * (r * NB + c2)] = byte'(s); tb[2 * (r * NB + c2) + 1] = byte'(s >> 8);
      end
      h = gd_hash(tb, 2 * MB * NB);
      rd_chk(A_ID, 32'h4C44_0002, "ID");
      rd_chk(A_CONFIG, {2'b01, 1'b1, 1'(AUPD), 4'($clog2(P)), 4'(LZ), 4'(W_A), 4'(W_M), 4'(W_CH), 8'd100}, "CONFIG");
      rd_chk(A_CODEID, {11'd0, 5'(NMS_NUM), 8'(NB), 8'(MB)}, "CODE_ID");
      rd_chk(A_HASH, h, "CODE_HASH (golden shift table)");
      rd_chk(A_STATUS, 0, "STATUS reset"); rd_chk(A_ERR, 0, "ERR reset"); rd_chk(A_CYCLES, 0, "CYCLES reset");
      rd_chk(A_OPS, 0, "OPS reset"); rd_chk(A_ITMAX, 20, "ITER_MAX reset"); rd_chk(A_FLAGS, 32'h0D, "FLAGS reset");
      rd_chk(A_HTH, 4096, "HCHG_TH reset"); rd_chk(A_NCW, 0, "NCW reset"); rd_chk(A_IN, 0, "IN_ADDR reset");
      rd_chk(A_SUMH, 0, "SUM_HCHG reset"); rd_chk('h30, 0, "undefined 0x30"); rd_chk('h200, 0, "undefined 0x200");
      rd_chk(A_LUT, 0, "LUT[0] reset"); rd_chk(A_LUT + 4 * 63, 0, "LUT[63] reset");
      if (irq === 1'b0) c_reg.pass(); else c_reg.fail("irq_o after reset");
    end
    // ---- normal calls (error calls in the middle)
    for (int ci = 0; ci < ncall; ci++) begin
      automatic call_c c = new;
      automatic int ncw = (ci < ncws.size()) ? ncws[ci] : $urandom_range(1, ncwmax);
      build_call(c, ncw, ci, 0);
      // a buffer at the 2^32 edge in some calls
      if (ci % 5 == 3) begin
        case ($urandom_range(2))
          0: c.in_a = TOP - nb_of(c.fmt) * c.ncw;
          1: if (c.oe) c.out_a = TOP - longint'(os_of(c.oi)) * c.ncw;
          default: if (c.se) c.stat_a = TOP - 8 * c.ncw;
        endcase
        c.tag = {c.tag, "_edge"};
      end
      // a range overflow of a disabled output is ignored
      if (ci % 7 == 5 && !c.oe) begin c.out_a = 64'hFFFF_FFF8; c.tag = {c.tag, "_outovf_off"}; end
      if (fmtmix > 0 && ci % 4 == 0) c.lut_busy = 1;   // exclusive with the CTRL-while-busy write (ci % 4 == 2)
      run_call(c, ci % 3 == 1, ci % 4 == 2, (ci % 6 == 4) ? $urandom_range(1, 40) : 0, (ci % 6 == 5) ? 1 : 0);
      if (errs && ci == ncall / 2) error_calls();
    end
    if (errs && ncall < 2) error_calls();
    // ---- measurement calls (no memory stalls)
    if (meas) begin
      mem.cfg_stall(0, 0, 0, 0, 0); mem.cfg_lat(1, 1, 1, 1); bfm.maxd = 0;
      prof = 0;
      for (int m = 1; m <= 6; m++) begin
        automatic call_c c = new;
        if (m >= 5) build_call(c, 16, 0, 1, m - 4);     // error-free, fmt 1 / 2, random hard table
        else build_call(c, 16, 0, m, 0);
        c.oe = 1; c.se = 1; c.oi = 0;
        if (m == 1) begin c.et = 1; c.itmax = 20; c.tag = "meas_errfree_etA"; end
        if (m == 2) begin c.et = 1; c.itmax = 20; c.tag = "meas_n5_etA"; end
        if (m == 3) begin c.et = 0; c.itmax = 4; c.tag = "meas_noisy_cap4_noET"; end
        if (m == 4) begin c.et = 1; c.itmax = 5; c.tag = "meas_noisy_cap5_etA"; end
        if (m == 5) begin c.et = 1; c.itmax = 20; c.tag = "meas_errfree_etA_fmt1"; end
        if (m == 6) begin c.et = 1; c.itmax = 20; c.tag = "meas_errfree_etA_fmt2"; end
        // recompute the golden with the final configuration
        foreach (c.cws[k]) golden(c, c.cws[k]);
        run_call(c, 0, 0, 0, 0);
      end
    end
    mem.check_idle();
    mem.report();
    mem.report_stall();
    if (ncall_done == ncall + (meas ? 6 : 0)) c_prog.pass(); else c_prog.fail("not all calls run");
    if (fmtmix > 0 && (n_idx_calls[1] == 0 || n_idx_calls[2] == 0 || n_idx_calls[0] == 0))
      c_prog.fail($sformatf("FMTMIX: calls per format %0d %0d %0d", n_idx_calls[0], n_idx_calls[1], n_idx_calls[2]));
    else c_prog.pass();
    $display("STATS calls %0d (rejected %0d, BAD_OP %0d, START_BUSY writes %0d), codewords %0d, AR %0d AW %0d, sat FIFO max level %0d, cycles %0d",
             n_calls_ok, n_calls_rej, n_badop, n_busyw, n_cw_total, tot_ar, tot_aw, max_satf, cyc);
    $display("STATS formats: calls fmt0 %0d fmt1 %0d fmt2 %0d, channel tables %0d, table out-of-range writes %0d, LUT_BUSY writes %0d",
             n_idx_calls[0], n_idx_calls[1], n_idx_calls[2], n_chan_calls, n_lutoor, n_lutbusy);
    begin
      automatic tb_checker l[$] = '{c_mem, c_reg, c_axi, c_cyc, c_prog};
      if (errs) l.push_back(c_err);     // rejected calls only with +ERRS=1
      if (n_chan_calls > 0) l.push_back(c_gold);
      void'(tb_final_report(l));
    end
    gd_close(g);
    $finish;
  end

endmodule
