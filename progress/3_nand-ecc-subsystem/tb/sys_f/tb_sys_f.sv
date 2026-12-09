// tb_sys_f: RTL system testbench of board build F (docs/spec/system.md 9.2): fer_top driven by the board's own
// C program fpga/sys/sw/sys_f.c (drivers drv.c) inside the imported DPI-C context task tb_c_main
// (tb/sys_com/sys_tb.c). Register accesses are AXI4-Lite transactions of axil_bfm (exported tasks; time passes);
// build F has no DDR path, so there is no memory model. The program loads the channel tables and the LLR
// table, runs, stops, waits (STATUS polling or the irq level), reads the counters in LO -> HI pairs and
// compares every counter with its ARM replay of the model/tools/fer.c frame loop (model library, the same
// frames); the C side reports the result.
//
// Address decode: segment (addr - 0x43C0_0000) >> 16 must be 0 (TB_ADDR otherwise); sv_irq(0) = irq_o.
// Checks of this side:
//   - program result: rc, mismatches, errors as expected (+EXP_RC, +EXP_MIS, +EXP_ERR, default 0; -1 means
//     "more than 0", -2 "any": negative runs), at least +MIN_FR replayed frames and +MIN_RUNS runs
//   - starts on the bus (CTRL writes with bit 0 while the loop is idle) = done_o pulses of fer_loop = the runs
//     the program reports (+ rejected starts are not expected)
//   - frame level: every counted frame result of fer_loop (u_loop.fr_*) is recorded; the number of counted
//     frames per run (fr_cnt) equals the FRAMES register the program read (printed by the program, compared
//     here through the counter port at done)
//   - watchdog (TB_TIMEOUT): no progress for +WDOG cycles (default 60000). Progress = a frame result or an
//     internal stream handshake of fer_loop (as tb_fer_top), done_o, an irq edge, or an AXI4-Lite transaction
//     other than a STATUS read (polling or waiting for the irq level on a loop that makes no progress fails).
// Negative runs: +SYS_FAULT=ferseed (hal_cache.h: the seed written to the hardware differs in bit 0 from the
// program's) must give counter mismatches; +STALL=1 holds the chan_emu output ready low from the first start
// (test-only force: the loop makes no progress) and with +EXP_TIMEOUT=1 the watchdog must fire.
// +MAXD: random VALID/READY delay of the BFM. Program settings: plusargs with the hal_env keys (SF_*, ...).
`timescale 1ns / 1ps
module tb_sys_f #(
  parameter int G   = 10,
  parameter int DW  = 16,
  parameter int SFD = 4
);
  import tb_util_pkg::*;

  localparam int ADDR_W = 12;
  localparam int unsigned GP0 = 32'h43C0_0000;

  tb_checker c_prog = new("program"), c_bus = new("bus");

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic [ADDR_W-1:0] s_awaddr, s_araddr;
  logic [2:0]        s_awprot, s_arprot;
  logic              s_awvalid, s_awready, s_wvalid, s_wready, s_bvalid, s_bready, s_arvalid, s_arready;
  logic              s_rvalid, s_rready, irq;
  logic [31:0]       s_wdata, s_rdata;
  logic [3:0]        s_wstrb;
  logic [1:0]        s_bresp, s_rresp;

  fer_top #(.FCLK_MHZ(100), .ADDR_W(ADDR_W), .G(G), .DW(DW), .SFD(SFD)) dut (
    .clk, .rst_n,
    .s_axi_awaddr_i (s_awaddr), .s_axi_awprot_i (s_awprot), .s_axi_awvalid_i (s_awvalid),
    .s_axi_awready_o (s_awready), .s_axi_wdata_i (s_wdata), .s_axi_wstrb_i (s_wstrb), .s_axi_wvalid_i (s_wvalid),
    .s_axi_wready_o (s_wready), .s_axi_bresp_o (s_bresp), .s_axi_bvalid_o (s_bvalid), .s_axi_bready_i (s_bready),
    .s_axi_araddr_i (s_araddr), .s_axi_arprot_i (s_arprot), .s_axi_arvalid_i (s_arvalid),
    .s_axi_arready_o (s_arready), .s_axi_rdata_o (s_rdata), .s_axi_rresp_o (s_rresp), .s_axi_rvalid_o (s_rvalid),
    .s_axi_rready_i (s_rready), .irq_o (irq));

  axil_bfm #(.ADDR_W(ADDR_W)) bfm (
    .clk, .rst_n,
    .awaddr (s_awaddr), .awprot (s_awprot), .awvalid (s_awvalid), .awready (s_awready),
    .wdata (s_wdata), .wstrb (s_wstrb), .wvalid (s_wvalid), .wready (s_wready),
    .bresp (s_bresp), .bvalid (s_bvalid), .bready (s_bready),
    .araddr (s_araddr), .arprot (s_arprot), .arvalid (s_arvalid), .arready (s_arready),
    .rdata (s_rdata), .rresp (s_rresp), .rvalid (s_rvalid), .rready (s_rready));

  // ---------------------------------------------------------------------------------------------
  // DPI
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

  longint unsigned cyc = 0, last_prog = 0, n_start = 0, n_done = 0, n_wr = 0, n_rd = 0, n_poll = 0, n_irq = 0;
  longint unsigned fr_counted = 0, fr_all = 0, fr_run = 0, n_run_chk = 0;
  int wdog = 60000;
  bit exp_timeout = 1'b0, stall = 1'b0;

  function automatic int seg_ok(int unsigned a, output logic [ADDR_W-1:0] off);
    int unsigned o = a - GP0;
    off = o[ADDR_W-1:0];
    return a >= GP0 && (o >> 16) == 0;
  endfunction

  task automatic sv_axil_wr(input int unsigned a, input int unsigned d);
    logic [ADDR_W-1:0] off;
    longint unsigned t;
    if (seg_ok(a, off)) begin
      if (off == 'h08 && d[0] && !dut.u_loop.busy_o) n_start++;
      bfm.write(off, d, t);
      c_bus.pass();
    end else c_bus.fail($sformatf("TB_ADDR write to 0x%08h outside the build F map", a));
    n_wr++;
    last_prog = cyc;
  endtask

  task automatic sv_axil_rd(input int unsigned a, output int unsigned d);
    logic [ADDR_W-1:0] off;
    logic [31:0] v = '0;
    if (seg_ok(a, off)) begin
      bfm.read(off, v);
      // the program reads FRAMES after a run: it must equal the frames fer_loop counted in that run
      if (off == 'h080 && !dut.u_loop.busy_o && n_done > n_run_chk) begin
        n_run_chk = n_done;
        if (longint'(v) == fr_run) c_bus.pass();
        else c_bus.fail($sformatf("FRAMES read %0d, fer_loop counted %0d frame results in the run", v, fr_run));
      end
    end else c_bus.fail($sformatf("TB_ADDR read of 0x%08h outside the build F map", a));
    d = v;
    n_rd++;
    if (off == 'h00C) n_poll++;
    else last_prog = cyc;
  endtask

  task sv_wait(input int unsigned n);
    repeat (n) @(posedge clk);
  endtask

  function longint sv_cycles();
    return longint'(cyc);
  endfunction

  function int sv_irq(input int k);
    return k == 0 ? int'(irq === 1'b1) : 0;
  endfunction

  function int sv_plusarg(input string k, output string v);
    return $value$plusargs({k, "=%s"}, v);
  endfunction

  function void sv_line(input string s);
    $display("%s", s);
  endfunction

  // ---------------------------------------------------------------------------------------------
  // monitor (negedge)
  // ---------------------------------------------------------------------------------------------
  logic irq_q = 1'b0;
  bit   running = 1'b0;
  always @(negedge clk) if (rst_n) begin
    cyc++;
    if (dut.u_loop.fr_valid_o === 1'b1 || dut.u_loop.done_o === 1'b1 ||
        (dut.u_loop.m_valid && dut.u_loop.m_ready) || (dut.u_loop.e_valid && dut.u_loop.e_ready) ||
        (dut.u_loop.c_valid && dut.u_loop.c_ready) || (dut.u_loop.lg_valid && dut.u_loop.lg_ready) ||
        dut.u_loop.llr_we || (dut.u_loop.wd_valid && dut.u_loop.wd_ready) || irq !== irq_q) last_prog = cyc;
    if (dut.u_loop.start_i === 1'b1 && !dut.u_loop.busy_o) fr_run = 0;
    if (dut.u_loop.fr_valid_o === 1'b1) begin
      fr_all++;
      if (dut.u_loop.fr_cnt_o) begin
        fr_counted++;
        fr_run++;
      end
    end
    if (dut.u_loop.done_o === 1'b1) n_done++;
    if (irq === 1'b1 && irq_q !== 1'b1) n_irq++;
    irq_q <= irq;
    if (running && cyc - last_prog > longint'(wdog)) begin
      if (exp_timeout) begin
        $display("TB_TIMEOUT (expected) cycle %0d: no progress for %0d cycles (STATUS polls %0d, loop busy %b)", cyc,
                 wdog, n_poll, dut.u_loop.busy_o);
        c_prog.pass();
        c_bus.pass();
      end else begin
        $error("TB_TIMEOUT cycle %0d: no progress for %0d cycles (STATUS polls %0d, loop busy %b, %0d frame results)",
               cyc, wdog, n_poll, dut.u_loop.busy_o, fr_all);
      end
      void'(tb_final_report('{c_prog, c_bus}));
      $finish;
    end
    if (stall && dut.u_loop.busy_o === 1'b1) force dut.u_loop.c_ready = 1'b0;
  end

  // expected program counter: e >= 0 exact, -1 more than 0, -2 any
  function automatic void chk_exp(string what, int got, int e);
    if (e == -2 || (e == -1 && got > 0) || (e >= 0 && got == e)) c_prog.pass();
    else c_prog.fail($sformatf("program %s %0d, expected %s", what, got, e == -1 ? "> 0" : $sformatf("%0d", e)));
  endfunction

  initial begin
    automatic int rc, nfr, nmis, nerr, nruns, maxd = 0, exp_rc = 0, exp_mis = 0, exp_err = 0, min_fr = 1, min_runs = 1;
    void'(tb_seed_from_plusarg());
    void'($value$plusargs("MAXD=%d", maxd));
    void'($value$plusargs("WDOG=%d", wdog));
    void'($value$plusargs("EXP_RC=%d", exp_rc));
    void'($value$plusargs("EXP_MIS=%d", exp_mis));
    void'($value$plusargs("EXP_ERR=%d", exp_err));
    void'($value$plusargs("MIN_FR=%d", min_fr));
    void'($value$plusargs("MIN_RUNS=%d", min_runs));
    exp_timeout = $test$plusargs("EXP_TIMEOUT=1");
    stall = $test$plusargs("STALL=1");
    $display("tb_sys_f: code %s G %0d DW %0d SFD %0d | maxd %0d wdog %0d expect rc %0d mis %0d err %0d min frames %0d runs %0d",
             ldpc_code_pkg::CODE_NAME, G, DW, SFD, maxd, wdog, exp_rc, exp_mis, exp_err, min_fr, min_runs);
    bfm.maxd = maxd;
    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    repeat (2) @(posedge clk);
    running = 1'b1;
    last_prog = cyc;
    tb_c_main(1, rc, nfr, nmis, nerr, nruns);
    running = 1'b0;
    repeat (20) @(posedge clk);
    if (exp_timeout) c_prog.fail("the watchdog was expected to fire (+EXP_TIMEOUT=1) but the program ended");
    chk_exp("rc", rc, exp_rc);
    chk_exp("mismatches", nmis, exp_mis);
    chk_exp("errors", nerr, exp_err);
    if (nfr >= min_fr) c_prog.pass(); else c_prog.fail($sformatf("program replayed %0d frames < %0d", nfr, min_fr));
    if (nruns >= min_runs) c_prog.pass(); else c_prog.fail($sformatf("program runs %0d < %0d", nruns, min_runs));
    if (n_start == n_done) c_bus.pass();
    else c_bus.fail($sformatf("%0d accepted starts on the bus, %0d done_o", n_start, n_done));
    if (exp_err != 0 || n_done == longint'(nruns)) c_bus.pass();
    else c_bus.fail($sformatf("done_o %0d, program runs %0d", n_done, nruns));
    if (n_run_chk == n_done) c_bus.pass();
    else c_bus.fail($sformatf("FRAMES compared after %0d of %0d runs", n_run_chk, n_done));
    if (dut.u_loop.busy_o === 1'b0) c_bus.pass(); else c_bus.fail("loop busy at the end");
    $display("SYSTB program rc %0d frames %0d mismatches %0d errors %0d runs %0d | bus wr %0d rd %0d (STATUS %0d) starts %0d done %0d irq %0d | frame results %0d counted %0d | cycles %0d",
             rc, nfr, nmis, nerr, nruns, n_wr, n_rd, n_poll, n_start, n_done, n_irq, fr_all, fr_counted, cyc);
    void'(tb_final_report('{c_prog, c_bus}));
    $finish;
  end
endmodule
