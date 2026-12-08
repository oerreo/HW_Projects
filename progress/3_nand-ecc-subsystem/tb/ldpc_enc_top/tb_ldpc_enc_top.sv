// tb_ldpc_enc_top: ldpc_enc_top (rtl/l3/ldpc_enc_top.sv, N4-10). System-level self-checking TB, same method as
// tb_ldpc_dec_top (IP1): the PS side is the AXI4-Lite master BFM (tb/common/axil_bfm), DDR is the AXI slave memory
// model (tb/common/axi_mem_slave, random stalls and latencies, RRESP / BRESP error windows). Golden: gd_encode,
// gd_pack_bits, gd_syndrome, gd_hash through DPI.
//
// One call (ip3_arch.md 5.5): the TB writes NCW information images at IN_ADDR (codeword k at IN_ADDR + IS k,
// gd_pack_bits of the K information bits), fills the output area (with 64-byte guards on both sides) with a random
// pattern, programs IN_ADDR / OUT_ADDR / NCW, writes CTRL = 0x11 and polls STATUS until busy = 0. Checks:
//   memory   every byte of [OUT_ADDR - 64, OUT_ADDR + OS NCW + 64) (clipped to [0, 2^32)): image bytes of codeword k
//            = gd_pack_bits(gd_encode(u_k), N) at OUT_ADDR + OS k + i (i < OB); every other byte (guards, stride
//            padding OB .. OS-1) unchanged; the RTL image of every codeword unpacked has gd_syndrome 0
//   AXI      every AR burst inside [IN_ADDR, IN_ADDR + IS NCW), R beats = IS NCW / 8; every AW burst inside one
//            codeword image [OUT_ADDR + OS k, OUT_ADDR + OS k + 8 ceil(OB / 8)), W beats = NCW ceil(OB / 8); no traffic
//            for a rejected call
//   CSR      STATUS (busy 0, done_sticky 1, err_any), ERR (exactly the expected causes, then W1C), CYCLES = e - s and
//            CYCLES_HI (s = cycle of the CTRL write strobe, e = cycle of the last B handshake; dut.call_end must pulse
//            exactly at e), RD_STALL = cycles in s+1..e with the CSR busy, the core ready for an information beat,
//            none offered, and fewer than IS NCW / 8 beats taken; WR_STALL = cycles with a core output beat not
//            taken; OPS, NCW_DONE, read-back of IN_ADDR / OUT_ADDR / NCW, ID, CONFIG, CODE_ID, CODE_HASH (gd_hash of the
//            int16 LE shift table from the golden), undefined registers (IP1's STAT_ADDR, ITER_MAX, FLAGS) read 0,
//            irq_o = done_sticky
// Information vectors per codeword: random (density 1/2, 1/16, 15/16), all zero, all one, a single bit (first / last
// bit of the vector included), column boundary pair.
// Error calls (+ERRS=1, in the middle): BAD_DESC for each condition alone (NCW 0, NCW 65536, IN / OUT range 8 bytes
// past 2^32, t8: OUT + OB NCW fits but OUT + OS NCW does not), MISALIGN of each address, both at once: STATUS busy 0
// / done 0, ERR exactly that, CYCLES = 2, OPS unchanged, NCW_DONE 0, no AXI traffic. BAD_OP (op 0, 2, 15) while idle.
// Every multi-call run: START_BUSY writes during calls (also with a bad op), RRESP / BRESP error windows (data still
// used, results still golden), descriptor junk writes during calls, buffers at the 2^32 edge.
// +MEAS=1 adds measurement calls without stalls (NCW 1, 16, 64): CYCLES / NCW are
// printed with the spacing of the codeword write completions (ip3_arch.md 4.4, not checked here).
// Plusargs: +SEED +NCALL +NCWS=a,b,.. +NCWMAX +PROF (0 none, 1 moderate, 2 heavy AXI stalls / latency and AXI-Lite
// gaps) +ERRS +MEAS +CODE_DIR.
`timescale 1ns / 1ps
module tb_ldpc_enc_top #(
  parameter int OFD = 2,
  parameter int RG  = (ldpc_code_pkg::Z >= 128 && ldpc_code_pkg::MB % (ldpc_code_pkg::Z / 64) == 0)
                      ? ldpc_code_pkg::Z / 64 : 1
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import ldpc_code_pkg::CODE_NAME, ldpc_code_pkg::MB, ldpc_code_pkg::NB, ldpc_code_pkg::Z, ldpc_code_pkg::N,
         ldpc_code_pkg::K, ldpc_code_pkg::LZ;

  localparam int ADDR_W = 12, IDW = 6;
  localparam longint unsigned TOP = 64'h1_0000_0000;
  localparam int IS = K / 8, OB = N / 8, OS = (OB + 7) / 8 * 8, OBW = (OB + 7) / 8, GUARD = 64;
  localparam int A_ID = 'h00, A_CONFIG = 'h04, A_CTRL = 'h08, A_STATUS = 'h0C, A_ERR = 'h10, A_CYCLES = 'h14,
                 A_RDST = 'h18, A_WRST = 'h1C, A_OPS = 'h20, A_CODEID = 'h24, A_HASH = 'h28, A_CYCHI = 'h2C,
                 A_IN = 'h40, A_OUT = 'h44, A_NCW = 'h4C, A_NDONE = 'h74;
  localparam int E_START_BUSY = 0, E_BAD_OP = 1, E_BAD_DESC = 2, E_MISALIGN = 3, E_RD_RESP = 4, E_WR_RESP = 5;

  tb_checker c_mem = new("memory"), c_syn = new("rtl_syndrome"), c_reg = new("registers"), c_axi = new("axi"),
             c_cyc = new("cycles"), c_err = new("errors"), c_prog = new("progress");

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

  ldpc_enc_top #(.FCLK_MHZ(100), .ADDR_W(ADDR_W), .IDW(IDW), .OFD(OFD), .RG(RG)) dut (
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
  // golden
  // ---------------------------------------------------------------------------------------------
  chandle g;

  class cw_c;
    byte u[];       // information bits
    byte ui[];      // information image (IS bytes)
    byte img[];     // golden codeword image (OB bytes)
  endclass

  class call_c;
    longint unsigned in_a, out_a, ncw;
    cw_c cws[$];
    bit [5:0] exp_err;
    string tag;
  endclass

  // ---------------------------------------------------------------------------------------------
  // monitor (negedge): call window s+1 .. e, AXI ranges
  // ---------------------------------------------------------------------------------------------
  longint unsigned cyc = 0;
  call_c   cur;
  bit      expect_call = 0, in_call = 0;
  longint  s_cyc = -1, e_probe = -1, last_b = -1;
  int      n_rdst = 0, n_wrst = 0, n_inb = 0, n_ar = 0, n_rbeat = 0, n_aw = 0, n_wbeat = 0;
  int      tot_ar = 0, tot_aw = 0;
  longint  b_t[$], wd_t[$];
  int      n_calls_ok = 0, n_calls_rej = 0, n_cw_total = 0, n_badop = 0, n_busyw = 0;

  always @(negedge clk) if (rst_n) begin
    cyc++;
    if (dut.reg_we && dut.reg_wa[7:0] == 8'(A_CTRL) && dut.reg_wd[0] && dut.reg_wd[7:4] == 4'd1 && expect_call) begin
      expect_call = 0;
      in_call = 1;
      s_cyc = cyc; e_probe = -1; last_b = -1;
      n_rdst = 0; n_wrst = 0; n_inb = 0; n_ar = 0; n_rbeat = 0; n_aw = 0; n_wbeat = 0;
      b_t.delete();
      wd_t.delete();
    end else if (in_call) begin
      if (dut.u_csr.busy_o && dut.u_core.in_ready_o && !dut.u_core.in_valid_i && n_inb < IS * int'(cur.ncw) / 8)
        n_rdst++;
      if (dut.u_core.out_valid_o && !dut.u_core.out_ready_i) n_wrst++;
      if (dut.u_core.in_ready_o && dut.u_core.in_valid_i) n_inb++;
      if (bvalid && bready) begin last_b = cyc; b_t.push_back(cyc); end
      if (dut.wr_done) wd_t.push_back(cyc);
      if (dut.call_end) begin
        if (e_probe >= 0) c_cyc.fail($sformatf("second call_end in call %s", cur.tag));
        e_probe = cyc;
        in_call = 0;
      end
    end
    if (arvalid && arready) begin
      automatic longint unsigned a = araddr, b = a + 8 * (longint'(arlen) + 1);
      tot_ar++;
      n_ar++;
      if (cur == null || a < cur.in_a || b > cur.in_a + longint'(IS) * cur.ncw)
        c_axi.fail($sformatf("AR 0x%0h len %0d outside the input area (call %s)", a, arlen, cur == null ? "-" : cur.tag));
      else c_axi.pass();
    end
    if (rvalid && rready) n_rbeat++;
    if (awvalid && awready) begin
      automatic longint unsigned a = awaddr, b = a + 8 * (longint'(awlen) + 1);
      automatic bit ok = 0;
      tot_aw++;
      n_aw++;
      if (cur != null && a >= cur.out_a) begin
        automatic longint unsigned k = (a - cur.out_a) / OS, base = cur.out_a + OS * k;
        if (k < cur.ncw && b <= base + 8 * OBW) ok = 1;
      end
      if (ok) c_axi.pass();
      else c_axi.fail($sformatf("AW 0x%0h len %0d outside a codeword image (call %s)", a, awlen, cur == null ? "-" : cur.tag));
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
  // vectors
  // ---------------------------------------------------------------------------------------------
  int prof = 0, meas = 0;

  function automatic cw_c make_cw(int kind);
    cw_c w = new;
    byte cw[];
    w.u = new[K];
    case (kind)
      1: foreach (w.u[i]) w.u[i] = 0;
      2: foreach (w.u[i]) w.u[i] = 1;
      3: begin
        int p = $urandom_range(3) == 0 ? 0 : $urandom_range(3) == 0 ? K - 1 : $urandom_range(K - 1);
        foreach (w.u[i]) w.u[i] = 0;
        w.u[p] = 1;
      end
      4: begin
        int c = $urandom_range(NB - MB - 2);
        foreach (w.u[i]) w.u[i] = 0;
        w.u[c * Z + Z - 1] = 1;
        w.u[(c + 1) * Z] = 1;
      end
      default: begin
        int d = $urandom_range(2), th;
        th = (d == 0) ? 32768 : (d == 1) ? 4096 : 61440;
        foreach (w.u[i]) w.u[i] = ($urandom_range(65535) < th) ? 1 : 0;
      end
    endcase
    w.ui = new[IS];
    if (gd_pack_bits(w.u, K, w.ui) != 0) $fatal(1, "TB_GOLDEN gd_pack_bits (information)");
    cw = new[N];
    if (gd_encode(g, w.u, cw) != 0) $fatal(1, "TB_GOLDEN gd_encode");
    w.img = new[OB];
    if (gd_pack_bits(cw, N, w.img) != 0) $fatal(1, "TB_GOLDEN gd_pack_bits (codeword)");
    return w;
  endfunction

  function automatic longint unsigned place(int win, longint unsigned len);
    longint unsigned base = longint'(win) << 24;
    longint unsigned room = (64'h100_0000 - len - 2 * GUARD) / 8;
    return base + GUARD + 8 * longint'($urandom_range(0, int'(room > 100000 ? 100000 : room)));
  endfunction

  // ---------------------------------------------------------------------------------------------
  // memory preparation and image check
  // ---------------------------------------------------------------------------------------------
  byte unsigned pat [longint unsigned];

  function automatic void fill_area(longint unsigned a, longint unsigned len);
    longint unsigned lo = (a >= GUARD) ? a - GUARD : 0, hi = a + len + GUARD;
    if (hi > TOP) hi = TOP;
    for (longint unsigned x = lo; x < hi; x++) begin
      byte unsigned v = byte'($urandom);
      pat[x] = v;
      mem.bd_write8(x, v);
    end
  endfunction

  function automatic void check_out(call_c c);
    longint unsigned a = c.out_a, len = longint'(OS) * c.ncw;
    longint unsigned lo = (a >= GUARD) ? a - GUARD : 0, hi = a + len + GUARD;
    int nbad = 0;
    byte rcw[];
    rcw = new[N];
    if (hi > TOP) hi = TOP;
    for (longint unsigned x = lo; x < hi; x++) begin
      byte unsigned got = mem.bd_read8(x), exp = pat[x];
      bit img = 0;
      if (x >= a && x < a + len) begin
        automatic int k = int'((x - a) / OS), i = int'((x - a) % OS);
        if (i < OB) begin
          exp = byte'(c.cws[k].img[i]);
          img = 1;
          for (int j = 0; j < 8; j++) if (8 * i + j < N) rcw[8 * i + j] = byte'(got[j]);
          if (i == OB - 1) begin
            automatic int w = gd_syndrome(g, rcw);
            if (w == 0) c_syn.pass();
            else c_syn.fail($sformatf("call %s codeword %0d: RTL image has syndrome weight %0d", c.tag, k, w));
          end
        end
      end
      if (got === exp) c_mem.pass();
      else begin
        nbad++;
        if (nbad <= 4)
          c_mem.fail($sformatf("call %s out byte 0x%0h (offset %0d): 0x%02h, expected 0x%02h (%s)", c.tag, x,
                               longint'(x) - longint'(a), got, exp, img ? "image" : "guard"));
        else c_mem.fail("");
      end
      pat.delete(x);
    end
  endfunction

  // ---------------------------------------------------------------------------------------------
  // one call
  // ---------------------------------------------------------------------------------------------
  logic [31:0] r_ops = 0;
  int          ncall_done = 0;

  task automatic prog_desc(call_c c);
    int ord[3] = '{0, 1, 2};
    ord.shuffle();
    foreach (ord[i])
      case (ord[i])
        0: wr(A_IN, 32'(c.in_a));
        1: wr(A_OUT, 32'(c.out_a));
        default: wr(A_NCW, 32'(c.ncw));
      endcase
  endtask

  task automatic run_call(call_c c, bit junk_writes, bit busy_ctrl, int rd_errw, bit wr_err);
    logic [31:0] st;
    longint t0;
    foreach (c.cws[k]) for (int i = 0; i < IS; i++) mem.bd_write8(c.in_a + longint'(IS) * k + i, byte'(c.cws[k].ui[i]));
    fill_area(c.out_a, longint'(OS) * c.ncw);
    mem.inj_clear();
    c.exp_err = 0;
    if (rd_errw) begin
      longint unsigned lo = c.in_a + 8 * longint'($urandom_range(0, int'(longint'(IS) * c.ncw / 8 - 1)));
      mem.inj_rd_err(lo, lo + 8 * rd_errw, $urandom_range(1) ? 2'b10 : 2'b11);
      c.exp_err[E_RD_RESP] = 1;
    end
    if (wr_err) begin
      longint unsigned lo = c.out_a + longint'(OS) * $urandom_range(0, int'(c.ncw) - 1);
      mem.inj_wr_err(lo, lo + 8, $urandom_range(1) ? 2'b10 : 2'b11);
      c.exp_err[E_WR_RESP] = 1;
    end
    prog_desc(c);
    cur = c;
    expect_call = 1;
    wr(A_CTRL, 32'h11);
    if (expect_call) begin c_prog.fail($sformatf("call %s: CTRL strobe not seen", c.tag)); expect_call = 0; end
    t0 = cyc;
    if (busy_ctrl) begin
      logic [31:0] v = $urandom_range(1) ? 32'h11 : 32'h21;
      wr(A_CTRL, v);
      c.exp_err[E_START_BUSY] = 1;
      if (v[7:4] != 1) c.exp_err[E_BAD_OP] = 1;
      n_busyw++;
    end
    if (junk_writes) begin
      wr(A_IN, $urandom); wr(A_NCW, $urandom); wr(A_OUT, $urandom);
    end
    do begin
      repeat ($urandom_range(0, prof == 0 ? 20 : 200)) @(posedge clk);
      rd(A_STATUS, st);
      if (cyc - t0 > 200000 + c.ncw * 4000) begin
        c_prog.fail($sformatf("call %s: timeout after %0d cycles", c.tag, cyc - t0));
        break;
      end
    end while (st[0]);
    repeat (2) @(posedge clk);
    cur = null;
    if (st === {29'd0, c.exp_err != 0, 1'b1, 1'b0}) c_reg.pass();
    else c_reg.fail($sformatf("call %s: STATUS 0x%08h, expected done 1 err_any %b", c.tag, st, c.exp_err != 0));
    rd_chk(A_ERR, 32'(c.exp_err), $sformatf("call %s ERR", c.tag));
    if (irq === 1'b1) c_reg.pass(); else c_reg.fail($sformatf("call %s: irq_o %b after the call", c.tag, irq));
    if (e_probe == last_b && last_b > s_cyc) c_cyc.pass();
    else c_cyc.fail($sformatf("call %s: call_end at %0d, expected the last B at %0d (s %0d)", c.tag, e_probe, last_b,
                              s_cyc));
    rd_chk(A_CYCLES, 32'(last_b - s_cyc), $sformatf("call %s CYCLES", c.tag));
    rd_chk(A_CYCHI, 32'((last_b - s_cyc) >> 32), $sformatf("call %s CYCLES_HI", c.tag));
    rd_chk(A_RDST, n_rdst, $sformatf("call %s RD_STALL", c.tag));
    rd_chk(A_WRST, n_wrst, $sformatf("call %s WR_STALL", c.tag));
    rd_chk(A_OPS, r_ops + 1, $sformatf("call %s OPS", c.tag));
    r_ops++;
    rd_chk(A_NDONE, 32'(c.ncw), $sformatf("call %s NCW_DONE", c.tag));
    if (!junk_writes) begin
      rd_chk(A_IN, 32'(c.in_a), "IN_ADDR read-back");
      rd_chk(A_OUT, 32'(c.out_a), "OUT_ADDR read-back");
      rd_chk(A_NCW, 32'(c.ncw), "NCW read-back");
    end
    if (n_rbeat == IS * int'(c.ncw) / 8) c_axi.pass();
    else c_axi.fail($sformatf("call %s: %0d R beats, expected %0d", c.tag, n_rbeat, IS * c.ncw / 8));
    if (n_wbeat == int'(c.ncw) * OBW) c_axi.pass();
    else c_axi.fail($sformatf("call %s: %0d W beats, expected %0d", c.tag, n_wbeat, c.ncw * OBW));
    if (wd_t.size() == int'(c.ncw)) c_prog.pass();
    else c_prog.fail($sformatf("call %s: %0d codeword write completions, expected %0d", c.tag, wd_t.size(), c.ncw));
    check_out(c);
    if (c.exp_err != 0) begin
      wr(A_ERR, 32'h3F);
      rd_chk(A_ERR, 0, "ERR after W1C");
      rd_chk(A_STATUS, 32'h2, "STATUS after W1C");
    end
    $display("CALL %s: ncw %0d | CYCLES %0d (%.1f / cw) | RD_STALL %0d WR_STALL %0d | AR %0d AW %0d B %0d | err 0x%02h",
             c.tag, c.ncw, last_b - s_cyc, real'(last_b - s_cyc) / c.ncw, n_rdst, n_wrst, n_ar, n_aw, b_t.size(),
             c.exp_err);
    n_calls_ok++;
    n_cw_total += int'(c.ncw);
    ncall_done++;
  endtask

  task automatic run_bad(call_c c);
    logic [31:0] st, e;
    int ar0 = tot_ar, aw0 = tot_aw;
    longint t0;
    prog_desc(c);
    cur = c;
    expect_call = 1;
    wr(A_CTRL, 32'h11);
    t0 = cyc;
    do rd(A_STATUS, st); while (st[0] && cyc - t0 < 10000);
    repeat (20) @(posedge clk);
    cur = null;
    if (st === {29'd0, 1'b1, 1'b0, 1'b0}) c_err.pass();
    else c_err.fail($sformatf("rejected call %s: STATUS 0x%08h (expected err_any, done 0, busy 0)", c.tag, st));
    rd(A_ERR, e);
    if (e === 32'(c.exp_err)) c_err.pass();
    else c_err.fail($sformatf("rejected call %s: ERR 0x%02h, expected 0x%02h", c.tag, e, c.exp_err));
    rd_chk(A_CYCLES, 2, $sformatf("rejected %s CYCLES (C_CHK)", c.tag));
    rd_chk(A_OPS, r_ops, $sformatf("rejected %s OPS", c.tag));
    rd_chk(A_NDONE, 0, $sformatf("rejected %s NCW_DONE", c.tag));
    if (tot_ar == ar0 && tot_aw == aw0 && e_probe < 0) c_err.pass();
    else c_err.fail($sformatf("rejected call %s: AXI traffic (AR %0d AW %0d) or call_end (%0d)", c.tag, tot_ar - ar0,
                              tot_aw - aw0, e_probe));
    if (irq === 1'b0) c_err.pass(); else c_err.fail($sformatf("rejected call %s: irq_o still 1", c.tag));
    if (!in_call) c_err.fail($sformatf("rejected call %s: CTRL strobe not seen", c.tag));
    in_call = 0;
    wr(A_ERR, 32'h3F);
    rd_chk(A_STATUS, 0, "STATUS after W1C of a rejected call");
    n_calls_rej++;
  endtask

  // ---------------------------------------------------------------------------------------------
  // call construction
  // ---------------------------------------------------------------------------------------------
  int ncws[$];
  int ncwmax = 4;

  task automatic build_call(call_c c, int ncw, int idx);
    int w[2];
    c.ncw = ncw;
    w[0] = $urandom_range(1, 120); w[1] = $urandom_range(121, 250);
    w.shuffle();
    c.in_a  = place(w[0], longint'(IS) * ncw);
    c.out_a = place(w[1], longint'(OS) * ncw);
    for (int k = 0; k < ncw; k++) begin
      automatic int u = $urandom_range(99);
      c.cws.push_back(make_cw(u < 60 ? 0 : u < 68 ? 1 : u < 76 ? 2 : u < 90 ? 3 : 4));
    end
    c.tag = $sformatf("%0d", idx);
  endtask

  task automatic error_calls();
    call_c b;
    for (int i = 0; i < 10; i++) begin
      b = new;
      b.ncw = 3;
      b.in_a = 64'h1000_0000; b.out_a = 64'h2000_0000;
      b.exp_err = 6'b000100;
      case (i)
        0: begin b.ncw = 0; b.tag = "ncw0"; end
        1: begin b.ncw = 65536; b.tag = "ncw65536"; end
        2: begin b.in_a = TOP - longint'(IS) * b.ncw + 8; b.tag = "in_2^32+8"; end
        3: begin b.out_a = TOP - longint'(OS) * b.ncw + 8; b.tag = "out_2^32+8"; end
        4: begin b.in_a += 4; b.exp_err = 6'b001000; b.tag = "mis_in"; end
        5: begin b.out_a += 1; b.exp_err = 6'b001000; b.tag = "mis_out"; end
        6: begin b.ncw = 0; b.out_a += 6; b.exp_err = 6'b001100; b.tag = "ncw0+mis_out"; end
        7: begin b.ncw = 32'hFFFF_FFFF; b.tag = "ncw_ffffffff"; end
        8: begin b.in_a = 64'hFFFF_FFF8; b.tag = "in_top"; end
        default: begin
          // t8: OUT + OB * NCW fits, OUT + OS * NCW does not (OS > OB); other codes: OUT range one stride past
          if (OS != OB) begin b.out_a = TOP - (longint'(OB) * b.ncw + 7) / 8 * 8; b.tag = "out_OB_fits_OS_not"; end
          else begin b.out_a = TOP - longint'(OS) * (b.ncw - 1); b.tag = "out_one_stride_past"; end
        end
      endcase
      run_bad(b);
    end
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
    void'($value$plusargs("CODE_DIR=%s", dir));
    begin
      automatic string t = "";
      for (int i = 0; i <= ncws_s.len(); i++)
        if (i == ncws_s.len() || ncws_s[i] == ",") begin if (t.len()) ncws.push_back(t.atoi()); t = ""; end
        else t = {t, string'(ncws_s[i])};
    end
    g = gd_open($sformatf("%s/qc_%s.txt", dir, CODE_NAME));
    if (g == null) $fatal(1, "DPI_OPEN cannot open the QC table of code %s", CODE_NAME);
    $display("tb_ldpc_enc_top: code %s N %0d K %0d Z %0d IS %0d OB %0d OS %0d OFD %0d RG %0d | seed %0d calls %0d ncws %s ncwmax %0d prof %0d errs %0d meas %0d",
             CODE_NAME, N, K, Z, IS, OB, OS, OFD, RG, seed, ncall, ncws_s, ncwmax, prof, errs, meas);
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
    begin
      byte tb[];
      int unsigned h;
      tb = new[2 * MB * NB];
      for (int r = 0; r < MB; r++) for (int c2 = 0; c2 < NB; c2++) begin
        automatic int s = gd_shift(g, r, c2);
        tb[2 * (r * NB + c2)] = byte'(s); tb[2 * (r * NB + c2) + 1] = byte'(s >> 8);
      end
      h = gd_hash(tb, 2 * MB * NB);
      rd_chk(A_ID, 32'h4C45_0001, "ID");
      rd_chk(A_CONFIG, {8'd0, 4'(LZ), 12'd0, 8'd100}, "CONFIG");
      rd_chk(A_CODEID, {16'd0, 8'(NB), 8'(MB)}, "CODE_ID");
      rd_chk(A_HASH, h, "CODE_HASH (golden shift table)");
      rd_chk(A_STATUS, 0, "STATUS reset"); rd_chk(A_ERR, 0, "ERR reset"); rd_chk(A_CYCLES, 0, "CYCLES reset");
      rd_chk(A_OPS, 0, "OPS reset"); rd_chk(A_NCW, 0, "NCW reset"); rd_chk(A_IN, 0, "IN_ADDR reset");
      rd_chk(A_OUT, 0, "OUT_ADDR reset"); rd_chk(A_NDONE, 0, "NCW_DONE reset");
      rd_chk('h48, 0, "undefined 0x48 (IP1 STAT_ADDR)"); rd_chk('h50, 0, "undefined 0x50 (IP1 ITER_MAX)");
      rd_chk('h54, 0, "undefined 0x54 (IP1 FLAGS)"); rd_chk('h100, 0, "undefined 0x100");
      wr('h48, 32'hFFFF_FFFF); rd_chk('h48, 0, "undefined 0x48 after a write");
      if (irq === 1'b0) c_reg.pass(); else c_reg.fail("irq_o after reset");
    end
    for (int ci = 0; ci < ncall; ci++) begin
      automatic call_c c = new;
      automatic int ncw = (ci < ncws.size()) ? ncws[ci] : $urandom_range(1, ncwmax);
      build_call(c, ncw, ci);
      if (ci % 5 == 3) begin
        if ($urandom_range(1)) c.in_a = TOP - longint'(IS) * c.ncw;
        else c.out_a = TOP - longint'(OS) * c.ncw;
        c.tag = {c.tag, "_edge"};
      end
      run_call(c, ci % 3 == 1, ci % 4 == 2, (ci % 6 == 4) ? $urandom_range(1, 40) : 0, ci % 6 == 5);
      if (errs && ci == ncall / 2) error_calls();
    end
    if (errs && ncall < 2) error_calls();
    if (meas) begin
      automatic int mn[3] = '{1, 16, 64};
      mem.cfg_stall(0, 0, 0, 0, 0); mem.cfg_lat(1, 1, 1, 1); bfm.maxd = 0;
      prof = 0;
      foreach (mn[m]) begin
        automatic call_c c = new;
        build_call(c, mn[m], 0);
        c.tag = $sformatf("meas_ncw%0d", mn[m]);
        run_call(c, 0, 0, 0, 0);
        if (wd_t.size() > 1)
          $display("MEAS ncw %0d: CYCLES %0d (%.2f / cw), codeword write completion spacing (last - first) / (ncw - 1) = %.2f",
                   mn[m], last_b - s_cyc, real'(last_b - s_cyc) / mn[m], real'(wd_t[wd_t.size() - 1] - wd_t[0]) / (wd_t.size() - 1));
        else $display("MEAS ncw %0d: CYCLES %0d", mn[m], last_b - s_cyc);
      end
    end
    mem.check_idle();
    mem.report();
    mem.report_stall();
    if (ncall_done == ncall + (meas ? 3 : 0)) c_prog.pass(); else c_prog.fail("not all calls run");
    $display("STATS calls %0d (rejected %0d, BAD_OP %0d, START_BUSY writes %0d), codewords %0d (%0d bits), AR %0d AW %0d, cycles %0d",
             n_calls_ok, n_calls_rej, n_badop, n_busyw, n_cw_total, longint'(n_cw_total) * N, tot_ar, tot_aw, cyc);
    begin
      automatic tb_checker l[$] = '{c_mem, c_syn, c_reg, c_axi, c_cyc, c_prog};
      if (errs) l.push_back(c_err);
      void'(tb_final_report(l));
    end
    gd_close(g);
    $finish;
  end

endmodule
