// tb_sys_a: RTL system testbench of board build A (docs/spec/system.md 9.2): ldpc_dec_top (IP1 + IP2) and
// ldpc_enc_top (IP3) driven by the board's own C program.
//
// The system program fpga/sys/sw/sys_a.c (with the drivers drv.c) runs unchanged inside the imported DPI-C
// context task tb_c_main (tb/sys_com/sys_tb.c). Its hal (tb/sys_com/hal_dpi.c) turns every register access
// into one AXI4-Lite transaction of an axil_bfm through the exported tasks below (simulation time passes),
// and the DMA memory of the program is the DDR image of the cache model fpga/sys/test/hal_cache.c, which is
// also the store of the two AXI memory models (axi_mem_slave EXT_STORE = 1: HP0 = decoder, HP1 = encoder).
// So the driver source that goes to the board is what drives the RTL here, including cache maintenance
// (a missing flush or invalidate gives wrong data, hal_cache.h).
//
// Address decode (stands in for the block design's AXI interconnect on GP0, ipregs.h): the C side passes the
// board address; segment (addr - 0x43C0_0000) >> 16 = 0 -> decoder BFM, 1 -> encoder BFM, low 12 bits to the
// BFM. Anything else is TB_ADDR. Interrupts: sv_irq(0) = decoder irq_o, sv_irq(1) = encoder irq_o.
//
// Checks of this side (besides the program's own golden compare, which the C side reports):
//   - program result: rc, mismatches, errors as expected (+EXP_RC, +EXP_MIS, +EXP_ERR, default 0; -1 means
//     "more than 0", -2 "any": negative runs), at least +MIN_CW codewords and +MIN_CALLS IP calls compared
//   - starts seen on the bus (CTRL writes with bit 0) per IP = irq rising edges per IP (every call ended) and
//     their sum = the calls the program reports
//   - AXI protocol checks of both memory models (tags, check_idle at the end), no beat outside the DMA region
//     (AXI_EXT)
//   - watchdog (TB_TIMEOUT): no progress for +WDOG cycles (default 60000). Progress = an HP beat or handshake
//     of either port, a decoder cw_done, an encoder codeword beat, an irq edge, or an AXI4-Lite transaction
//     other than a STATUS read. A program that only polls STATUS (or waits for an irq level) on an IP that
//     makes no progress therefore fails, as does a hang anywhere else.
// Negative runs: +SYS_FAULT (hal_cache.h: noflush, noinval, flipdec) must be caught by the program;
// +HANG=1 stops the HP0 read responses from the start (the decoder never finishes): with +EXP_TIMEOUT=1 the
// watchdog must fire (then TB_RESULT PASS, otherwise FAIL), with a large +WDOG the program's own wait limit
// must report it (+EXP_ERR=-1); bus and idle checks are skipped in hang runs.
// Memory model timing: +PROF=0 none, 1: 20 % stall on every channel, R latency 1..30, B 1..20; 2: 50 %,
// R 1..60, B 1..40; 3: HP0 as 1, HP1 as 2. +MAXD: random VALID/READY delay of the AXI4-Lite BFMs.
// Program settings: plusargs with the hal_env keys (SYS_CODE, SA_*, SYS_XCH, SYS_TLC, SYS_FAULT, ...).
`timescale 1ns / 1ps
module tb_sys_a #(
  parameter int P = ldpc_code_pkg::Z
);
  import tb_util_pkg::*;

  localparam int ADDR_W = 12, IDW = 6;
  localparam int unsigned GP0 = 32'h43C0_0000;

  tb_checker c_prog = new("program"), c_bus = new("bus"), c_axi = new("axi");

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  // ---------------------------------------------------------------------------------------------
  // wires
  // ---------------------------------------------------------------------------------------------
`define AXIL_WIRES(p) \
  logic [ADDR_W-1:0] p``_awaddr, p``_araddr; \
  logic [2:0]        p``_awprot, p``_arprot; \
  logic              p``_awvalid, p``_awready, p``_wvalid, p``_wready, p``_bvalid, p``_bready; \
  logic              p``_arvalid, p``_arready, p``_rvalid, p``_rready; \
  logic [31:0]       p``_wdata, p``_rdata; \
  logic [3:0]        p``_wstrb; \
  logic [1:0]        p``_bresp, p``_rresp;
`define AXIM_WIRES(p) \
  logic [IDW-1:0] p``_arid, p``_awid, p``_rid, p``_bid; \
  logic [31:0]    p``_araddr, p``_awaddr; \
  logic [7:0]     p``_arlen, p``_awlen; \
  logic [2:0]     p``_arsize, p``_awsize, p``_arprot, p``_awprot; \
  logic [1:0]     p``_arburst, p``_awburst, p``_rresp, p``_bresp; \
  logic           p``_arlock, p``_awlock, p``_arvalid, p``_arready, p``_rlast, p``_rvalid, p``_rready; \
  logic           p``_awvalid, p``_awready, p``_wlast, p``_wvalid, p``_wready, p``_bvalid, p``_bready; \
  logic [3:0]     p``_arcache, p``_awcache, p``_arqos, p``_awqos; \
  logic [63:0]    p``_rdata, p``_wdata; \
  logic [7:0]     p``_wstrb;
  `AXIL_WIRES(sd)
  `AXIL_WIRES(se)
  `AXIM_WIRES(h0)
  `AXIM_WIRES(h1)
  logic irq_d, irq_e;

`define AXIL_PORTS(p) \
    .s_axi_awaddr_i (p``_awaddr), .s_axi_awprot_i (p``_awprot), .s_axi_awvalid_i (p``_awvalid), \
    .s_axi_awready_o (p``_awready), .s_axi_wdata_i (p``_wdata), .s_axi_wstrb_i (p``_wstrb), \
    .s_axi_wvalid_i (p``_wvalid), .s_axi_wready_o (p``_wready), .s_axi_bresp_o (p``_bresp), \
    .s_axi_bvalid_o (p``_bvalid), .s_axi_bready_i (p``_bready), .s_axi_araddr_i (p``_araddr), \
    .s_axi_arprot_i (p``_arprot), .s_axi_arvalid_i (p``_arvalid), .s_axi_arready_o (p``_arready), \
    .s_axi_rdata_o (p``_rdata), .s_axi_rresp_o (p``_rresp), .s_axi_rvalid_o (p``_rvalid), .s_axi_rready_i (p``_rready)
`define AXIM_PORTS(p) \
    .m_axi_arid_o (p``_arid), .m_axi_araddr_o (p``_araddr), .m_axi_arlen_o (p``_arlen), \
    .m_axi_arsize_o (p``_arsize), .m_axi_arburst_o (p``_arburst), .m_axi_arlock_o (p``_arlock), \
    .m_axi_arcache_o (p``_arcache), .m_axi_arprot_o (p``_arprot), .m_axi_arqos_o (p``_arqos), \
    .m_axi_arvalid_o (p``_arvalid), .m_axi_arready_i (p``_arready), .m_axi_rid_i (p``_rid), \
    .m_axi_rdata_i (p``_rdata), .m_axi_rresp_i (p``_rresp), .m_axi_rlast_i (p``_rlast), \
    .m_axi_rvalid_i (p``_rvalid), .m_axi_rready_o (p``_rready), .m_axi_awid_o (p``_awid), \
    .m_axi_awaddr_o (p``_awaddr), .m_axi_awlen_o (p``_awlen), .m_axi_awsize_o (p``_awsize), \
    .m_axi_awburst_o (p``_awburst), .m_axi_awlock_o (p``_awlock), .m_axi_awcache_o (p``_awcache), \
    .m_axi_awprot_o (p``_awprot), .m_axi_awqos_o (p``_awqos), .m_axi_awvalid_o (p``_awvalid), \
    .m_axi_awready_i (p``_awready), .m_axi_wdata_o (p``_wdata), .m_axi_wstrb_o (p``_wstrb), \
    .m_axi_wlast_o (p``_wlast), .m_axi_wvalid_o (p``_wvalid), .m_axi_wready_i (p``_wready), \
    .m_axi_bid_i (p``_bid), .m_axi_bresp_i (p``_bresp), .m_axi_bvalid_i (p``_bvalid), .m_axi_bready_o (p``_bready)
`define BFM_PORTS(p) \
    .awaddr (p``_awaddr), .awprot (p``_awprot), .awvalid (p``_awvalid), .awready (p``_awready), \
    .wdata (p``_wdata), .wstrb (p``_wstrb), .wvalid (p``_wvalid), .wready (p``_wready), \
    .bresp (p``_bresp), .bvalid (p``_bvalid), .bready (p``_bready), \
    .araddr (p``_araddr), .arprot (p``_arprot), .arvalid (p``_arvalid), .arready (p``_arready), \
    .rdata (p``_rdata), .rresp (p``_rresp), .rvalid (p``_rvalid), .rready (p``_rready)
`define MEM_PORTS(p) \
    .awid_i (p``_awid), .awaddr_i (p``_awaddr), .awlen_i (p``_awlen), .awsize_i (p``_awsize), \
    .awburst_i (p``_awburst), .awvalid_i (p``_awvalid), .awready_o (p``_awready), \
    .wdata_i (p``_wdata), .wstrb_i (p``_wstrb), .wlast_i (p``_wlast), .wvalid_i (p``_wvalid), \
    .wready_o (p``_wready), .bid_o (p``_bid), .bresp_o (p``_bresp), .bvalid_o (p``_bvalid), \
    .bready_i (p``_bready), .arid_i (p``_arid), .araddr_i (p``_araddr), .arlen_i (p``_arlen), \
    .arsize_i (p``_arsize), .arburst_i (p``_arburst), .arvalid_i (p``_arvalid), .arready_o (p``_arready), \
    .rid_o (p``_rid), .rdata_o (p``_rdata), .rresp_o (p``_rresp), .rlast_o (p``_rlast), \
    .rvalid_o (p``_rvalid), .rready_i (p``_rready)

  // ---------------------------------------------------------------------------------------------
  // DUT: the two PL tops of build A, BFMs, HP memory models
  // ---------------------------------------------------------------------------------------------
  ldpc_dec_top #(.FCLK_MHZ(100), .P(P), .ADDR_W(ADDR_W), .IDW(IDW)) u_dec (
    .clk, .rst_n, `AXIL_PORTS(sd), `AXIM_PORTS(h0), .irq_o (irq_d));
  ldpc_enc_top #(.FCLK_MHZ(100), .ADDR_W(ADDR_W), .IDW(IDW)) u_enc (
    .clk, .rst_n, `AXIL_PORTS(se), `AXIM_PORTS(h1), .irq_o (irq_e));

  axil_bfm #(.ADDR_W(ADDR_W)) bfm_d (.clk, .rst_n, `BFM_PORTS(sd));
  axil_bfm #(.ADDR_W(ADDR_W)) bfm_e (.clk, .rst_n, `BFM_PORTS(se));

  axi_mem_slave #(.DW(64), .AW(32), .IDW(IDW), .MAX_LEN(15), .EXT_STORE(1'b1), .NAME("hp0")) hp0 (
    .clk, .rst_n, `MEM_PORTS(h0));
  axi_mem_slave #(.DW(64), .AW(32), .IDW(IDW), .MAX_LEN(15), .EXT_STORE(1'b1), .NAME("hp1")) hp1 (
    .clk, .rst_n, `MEM_PORTS(h1));

  // ---------------------------------------------------------------------------------------------
  // DPI: the C program and its hal
  // ---------------------------------------------------------------------------------------------
  import "DPI-C" context task tb_c_main(input int prog, output int rc, output int cw, output int mism,
                                         output int errs, output int calls);
  export "DPI-C" task sv_axil_wr;
  export "DPI-C" task sv_axil_rd;
  export "DPI-C" task sv_wait;
  export "DPI-C" function sv_cycles;
  export "DPI-C" function sv_irq;
  export "DPI-C" function sv_plusarg;
  export "DPI-C" function sv_line;

  longint unsigned cyc = 0, last_prog = 0;
  longint unsigned n_start[2] = '{0, 0}, n_irq[2] = '{0, 0}, n_wr = 0, n_rd = 0, n_poll = 0;
  int wdog = 60000;
  bit exp_timeout = 1'b0, hang = 1'b0;

  function automatic int seg_of(int unsigned a, output logic [ADDR_W-1:0] off);
    int unsigned o = a - GP0;
    off = o[ADDR_W-1:0];
    if (a < GP0 || (o >> 16) > 1) return -1;
    return int'(o >> 16);
  endfunction

  task automatic sv_axil_wr(input int unsigned a, input int unsigned d);
    logic [ADDR_W-1:0] off;
    longint unsigned t;
    int s = seg_of(a, off);
    if (s == 0) bfm_d.write(off, d, t);
    else if (s == 1) bfm_e.write(off, d, t);
    else c_bus.fail($sformatf("TB_ADDR write to 0x%08h outside the build A map", a));
    if (s >= 0) begin
      if (off == 'h08 && d[0]) n_start[s]++;
      c_bus.pass();
    end
    n_wr++;
    last_prog = cyc;
  endtask

  task automatic sv_axil_rd(input int unsigned a, output int unsigned d);
    logic [ADDR_W-1:0] off;
    logic [31:0] v = '0;
    int s = seg_of(a, off);
    if (s == 0) bfm_d.read(off, v);
    else if (s == 1) bfm_e.read(off, v);
    else c_bus.fail($sformatf("TB_ADDR read of 0x%08h outside the build A map", a));
    d = v;
    n_rd++;
    if (s >= 0 && off == 'h0C) n_poll++;   // STATUS: not progress
    else last_prog = cyc;
  endtask

  task sv_wait(input int unsigned n);
    repeat (n) @(posedge clk);
  endtask

  function longint sv_cycles();
    return longint'(cyc);
  endfunction

  function int sv_irq(input int k);
    return k == 0 ? int'(irq_d === 1'b1) : int'(irq_e === 1'b1);
  endfunction

  function int sv_plusarg(input string k, output string v);
    return $value$plusargs({k, "=%s"}, v);
  endfunction

  function void sv_line(input string s);
    $display("%s", s);
  endfunction

  // ---------------------------------------------------------------------------------------------
  // monitor (negedge): cycle count, progress, irq edges, watchdog
  // ---------------------------------------------------------------------------------------------
  logic irq_d_q = 1'b0, irq_e_q = 1'b0;
  bit   running = 1'b0;
  always @(negedge clk) if (rst_n) begin
    cyc++;
    if ((h0_rvalid && h0_rready) || (h0_wvalid && h0_wready) || (h0_bvalid && h0_bready) ||
        (h0_arvalid && h0_arready) || (h0_awvalid && h0_awready) ||
        (h1_rvalid && h1_rready) || (h1_wvalid && h1_wready) || (h1_bvalid && h1_bready) ||
        (h1_arvalid && h1_arready) || (h1_awvalid && h1_awready) ||
        u_dec.cw_done === 1'b1 || (u_enc.cw_valid && u_enc.cw_ready) ||
        irq_d !== irq_d_q || irq_e !== irq_e_q) last_prog = cyc;
    if (irq_d === 1'b1 && irq_d_q !== 1'b1) n_irq[0]++;
    if (irq_e === 1'b1 && irq_e_q !== 1'b1) n_irq[1]++;
    irq_d_q <= irq_d;
    irq_e_q <= irq_e;
    if (running && cyc - last_prog > longint'(wdog)) begin
      if (exp_timeout) begin
        $display("TB_TIMEOUT (expected) cycle %0d: no progress for %0d cycles (STATUS polls %0d, dec busy %b)", cyc,
                 wdog, n_poll, u_dec.u_csr.busy_o);
        c_prog.pass();
        c_bus.pass();
        c_axi.pass();
      end else begin
        $error("TB_TIMEOUT cycle %0d: no progress for %0d cycles (STATUS polls %0d, dec busy %b, enc busy %b)",
               cyc, wdog, n_poll, u_dec.u_csr.busy_o, u_enc.u_csr.busy_o);
      end
      void'(tb_final_report('{c_prog, c_bus, c_axi}));
      $finish;
    end
  end

  // expected program counter: e >= 0 exact, -1 more than 0, -2 any
  function automatic void chk_exp(string what, int got, int e);
    if (e == -2 || (e == -1 && got > 0) || (e >= 0 && got == e)) c_prog.pass();
    else c_prog.fail($sformatf("program %s %0d, expected %s", what, got, e == -1 ? "> 0" : $sformatf("%0d", e)));
  endfunction

  // ---------------------------------------------------------------------------------------------
  // main
  // ---------------------------------------------------------------------------------------------
  initial begin
    automatic int rc, ncw, nmis, nerr, ncalls, prof = 0, maxd = 0, exp_rc = 0, exp_mis = 0, exp_err = 0, min_cw = 1,
        min_calls = 1;
    void'(tb_seed_from_plusarg());
    void'($value$plusargs("PROF=%d", prof));
    void'($value$plusargs("MAXD=%d", maxd));
    void'($value$plusargs("WDOG=%d", wdog));
    void'($value$plusargs("EXP_RC=%d", exp_rc));
    void'($value$plusargs("EXP_MIS=%d", exp_mis));
    void'($value$plusargs("EXP_ERR=%d", exp_err));
    void'($value$plusargs("MIN_CW=%d", min_cw));
    void'($value$plusargs("MIN_CALLS=%d", min_calls));
    exp_timeout = $test$plusargs("EXP_TIMEOUT=1");
    hang = $test$plusargs("HANG=1");
    $display("tb_sys_a: code %s P %0d | prof %0d maxd %0d wdog %0d expect rc %0d mis %0d err %0d min cw %0d calls %0d",
             ldpc_code_pkg::CODE_NAME, P, prof, maxd, wdog, exp_rc, exp_mis, exp_err, min_cw, min_calls);
    case (prof)
      1: begin hp0.cfg_stall(20, 20, 20, 20, 20); hp0.cfg_lat(1, 30, 1, 20);
               hp1.cfg_stall(20, 20, 20, 20, 20); hp1.cfg_lat(1, 30, 1, 20); end
      2: begin hp0.cfg_stall(50, 50, 50, 50, 50); hp0.cfg_lat(1, 60, 1, 40);
               hp1.cfg_stall(50, 50, 50, 50, 50); hp1.cfg_lat(1, 60, 1, 40); end
      3: begin hp0.cfg_stall(20, 20, 20, 20, 20); hp0.cfg_lat(1, 30, 1, 20);
               hp1.cfg_stall(50, 50, 50, 50, 50); hp1.cfg_lat(1, 60, 1, 40); end
      default: ;
    endcase
    if (hang) hp0.inj_hang(1'b1, 1'b0);
    bfm_d.maxd = maxd;
    bfm_e.maxd = maxd;
    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    repeat (2) @(posedge clk);
    running = 1'b1;
    last_prog = cyc;
    tb_c_main(0, rc, ncw, nmis, nerr, ncalls);
    running = 1'b0;
    repeat (20) @(posedge clk);
    // ---- program result
    if (exp_timeout) c_prog.fail("the watchdog was expected to fire (+EXP_TIMEOUT=1) but the program ended");
    chk_exp("rc", rc, exp_rc);
    chk_exp("mismatches", nmis, exp_mis);
    chk_exp("errors", nerr, exp_err);
    if (ncw >= min_cw) c_prog.pass(); else c_prog.fail($sformatf("program compared %0d codewords < %0d", ncw, min_cw));
    if (ncalls >= min_calls) c_prog.pass(); else c_prog.fail($sformatf("program IP calls %0d < %0d", ncalls, min_calls));
    // ---- bus: starts = ends, = the program's calls
    if (!hang) begin
      for (int s = 0; s < 2; s++)
        if (n_start[s] == n_irq[s]) c_bus.pass();
        else c_bus.fail($sformatf("%s: %0d starts on the bus, %0d irq rising edges", s ? "enc" : "dec", n_start[s], n_irq[s]));
      if (exp_err != 0 || n_start[0] + n_start[1] == longint'(ncalls)) c_bus.pass();
      else c_bus.fail($sformatf("starts on the bus %0d + %0d, program calls %0d", n_start[0], n_start[1], ncalls));
      // ---- AXI memory models
      hp0.check_idle();
      hp1.check_idle();
    end
    hp0.report();
    hp1.report();
    hp0.report_stall();
    hp1.report_stall();
    if (hp0.n_viol == 0 && hp1.n_viol == 0) c_axi.pass();
    else c_axi.fail($sformatf("AXI violations hp0 %0d hp1 %0d", hp0.n_viol, hp1.n_viol));
    $display("SYSTB program rc %0d cw %0d mismatches %0d errors %0d calls %0d | bus wr %0d rd %0d (STATUS %0d) starts dec %0d enc %0d irq dec %0d enc %0d | cycles %0d",
             rc, ncw, nmis, nerr, ncalls, n_wr, n_rd, n_poll, n_start[0], n_start[1], n_irq[0], n_irq[1], cyc);
    void'(tb_final_report('{c_prog, c_bus, c_axi}));
    $finish;
  end
endmodule
