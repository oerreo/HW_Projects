// tb_out_pack: out_pack (rtl/l1/out_pack.sv, N4-7) with the real axi_wr_eng (rtl/l1) and the AXI slave memory model
// (tb/common/axi_mem_slave.sv), against the golden DDR image (tb/dpi: gd_pack_bits, gd_status = requirement G6).
//
// Core model (TB): codeword k gets natural hard bits hb[N] (kinds: random, all 0, all 1, sparse, alternating, golden
// codeword fr_cw) and a random status (iters 0..63, ok, nunsat 0..2047, hchg 0..2^24-1 with edges, llr_sat). It is
// stored in hard RAM half k mod 2 in the core layout (hierarchy.md 3.4): P = Z word c lane i = bit c*Z + (i - s) mod
// Z with the unload shift s = un_sh of column c (+SHM=0: package UNL_SH, 1: random per codeword and column); P < Z
// word c*D + b lane u = bit c*Z + b + D*u. The core finishes a codeword (cw_done_i with the record) when a half is
// free (hd_free_o returns it) after a random delay (+CDMAX); a freed half is overwritten with random data at once.
// The hard RAM answers hd_re_o one cycle later (random data in cycles without a read), un_sh_i = table[un_a_o] of
// the codeword being read, one cycle later (every cycle).
// Calls: +NCALL calls, each with start_i, random out_addr / stat_addr (8-byte aligned), out_en / stat_en / out_info
// (the first 8 calls go through all 8 combinations), NCW 1..+NCWMAX, engine limits cfg_burst / cfg_outs random,
// memory stalls (+PROF). The memory around the call's buffers is prefilled with random bytes.
//
// Checkers
//   cmd     every command handshake: address and byte count = the next expected (hard k: out_addr + k*OB, OB = N/8 or
//           K/8, stride OS = OB rounded up to 8; status k: stat_addr + 8k, 8 bytes), in order
//   beat    a beat held (valid, not ready) keeps valid and data in the next cycle; every data beat handshake (out_pack -> engine): 64 bits = the next expected beat (golden bytes of
//           gd_pack_bits, zero beyond OB in a partial last beat; status beat {w1, w0} of gd_status)
//   rd      every hard RAM read: half = the oldest unreleased codeword's half, words 0 .. NW-1 in order, NW = NB*D or
//           (NB-MB)*D; no read of a released half
//   mem     at every done_o: the codeword's hard image and status bytes in memory = golden; at call end: the whole
//           area (buffers + 64 guard bytes on each side) = prefill overwritten by the golden images only (WSTRB:
//           partial last beats, disabled outputs leave memory untouched)
//   done    done_o every cycle: with the engine done_o of the codeword's last command (or with hd_free_o when no
//           output is enabled); NCW done_o per call; hd_free_o once per codeword after its last read
//   cov     both records queued at once (2 halves finished), engine backpressure on the data beats (+BP=1: B
//           responses withheld in random windows of 100..600 cycles)
// Plusargs: +SEED +NCALL +NCWMAX +PROF +CDMAX +SHM +BP +RDYPCT (percent of cycles the TB gate between out_pack and
// the engine is open; closed = no beat handshake, out_pack must hold the beat)
`timescale 1ns / 1ps
module tb_out_pack #(
  parameter int P = ldpc_code_pkg::Z
);
  import tb_util_pkg::*;
  import gdpi_pkg::*;
  import tb_frame_pkg::*;
  import ldpc_code_pkg::Z, ldpc_code_pkg::NB, ldpc_code_pkg::MB, ldpc_code_pkg::LZ, ldpc_code_pkg::UNL_SH;

  localparam int D    = Z / P;
  localparam int N    = NB * Z;
  localparam int K    = (NB - MB) * Z;
  localparam int HAW  = $clog2(2 * NB * D);
  localparam int CW   = (NB > 1) ? $clog2(NB) : 1;
  localparam int IDW  = 1;
  localparam int MAXB = 16;
  localparam int GUARD = 64;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  int cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  // ---- DUT and engine
  logic          start = 1'b0, out_en = 1'b0, stat_en = 1'b0, out_info = 1'b0;
  logic [31:0]   out_addr = '0, stat_addr = '0;
  logic          cw_done = 1'b0, st_half = 1'b0, st_ok = 1'b0, st_sat = 1'b0;
  logic [5:0]    st_iters = '0;
  logic [10:0]   st_nunsat = '0;
  logic [23:0]   st_hchg = '0;
  logic          hd_re, hd_free;
  logic [HAW-1:0] hd_raddr;
  logic [P-1:0]  hd_rdata = '0;
  logic [CW-1:0] un_a;
  logic [LZ-1:0] un_sh = '0;
  logic          cmd_valid, cmd_ready, wd_valid, wd_ready, wr_done, done;
  logic [31:0]   cmd_addr, cmd_bytes;
  logic [63:0]   wd_data;
  logic [8:0]    cfg_burst = '0;
  logic [6:0]    cfg_outs = '0;
  logic          e_busy, e_stall, e_err_resp, e_err_cmd;

  out_pack #(.P(P), .Z(Z), .NB(NB), .MB(MB)) dut (
    .clk, .rst_n,
    .start_i (start), .out_addr_i (out_addr), .stat_addr_i (stat_addr), .out_en_i (out_en), .stat_en_i (stat_en),
    .out_info_i (out_info),
    .cw_done_i (cw_done), .st_half_i (st_half), .st_iters_i (st_iters), .st_ok_i (st_ok), .st_nunsat_i (st_nunsat),
    .st_hchg_i (st_hchg), .st_sat_i (st_sat),
    .hd_re_o (hd_re), .hd_raddr_o (hd_raddr), .hd_rdata_i (hd_rdata), .un_a_o (un_a), .un_sh_i (un_sh),
    .hd_free_o (hd_free),
    .cmd_valid_o (cmd_valid), .cmd_ready_i (cmd_ready), .cmd_addr_o (cmd_addr), .cmd_bytes_o (cmd_bytes),
    .wd_valid_o (wd_valid), .wd_ready_i (wd_ready), .wd_data_o (wd_data), .wr_done_i (wr_done), .done_o (done));

  // +RDYPCT: random gate between out_pack and the engine (percent of cycles open), extra beat backpressure
  logic gate = 1'b1, e_ready;
  assign wd_ready = e_ready && gate;

  logic [IDW-1:0] awid, bid, rid_n;
  logic [31:0] awaddr;
  logic [7:0]  awlen, wstrb;
  logic [2:0]  awsize, awprot;
  logic [1:0]  awburst, bresp, rresp_n;
  logic        awlock, awvalid, awready, wvalid, wready, wlast, bvalid, bready, arready_n, rlast_n, rvalid_n;
  logic [3:0]  awcache, awqos;
  logic [63:0] wdata, rdata_n;

  axi_wr_eng #(.AW(32), .IDW(IDW), .LEN_W(32), .MAX_BURST(MAXB), .OUTS(4)) u_eng (
    .clk, .rst_n, .cfg_burst_i (cfg_burst), .cfg_outs_i (cfg_outs),
    .cmd_valid_i (cmd_valid), .cmd_ready_o (cmd_ready), .cmd_addr_i (cmd_addr), .cmd_bytes_i (cmd_bytes),
    .in_valid_i (wd_valid && gate), .in_ready_o (e_ready), .in_data_i (wd_data),
    .busy_o (e_busy), .done_o (wr_done), .stall_o (e_stall), .err_resp_o (e_err_resp), .err_cmd_o (e_err_cmd),
    .err_clr_i (1'b0),
    .m_axi_awid_o (awid), .m_axi_awaddr_o (awaddr), .m_axi_awlen_o (awlen), .m_axi_awsize_o (awsize),
    .m_axi_awburst_o (awburst), .m_axi_awlock_o (awlock), .m_axi_awcache_o (awcache), .m_axi_awprot_o (awprot),
    .m_axi_awqos_o (awqos), .m_axi_awvalid_o (awvalid), .m_axi_awready_i (awready),
    .m_axi_wdata_o (wdata), .m_axi_wstrb_o (wstrb), .m_axi_wlast_o (wlast), .m_axi_wvalid_o (wvalid),
    .m_axi_wready_i (wready),
    .m_axi_bid_i (bid), .m_axi_bresp_i (bresp), .m_axi_bvalid_i (bvalid), .m_axi_bready_o (bready));

  axi_mem_slave #(.DW(64), .AW(32), .IDW(IDW), .MAX_LEN(MAXB - 1), .MAX_OUTS(16), .WBUF(64), .NAME("mem")) u_mem (
    .clk, .rst_n,
    .awid_i(awid), .awaddr_i(awaddr), .awlen_i(awlen), .awsize_i(awsize), .awburst_i(awburst),
    .awvalid_i(awvalid), .awready_o(awready),
    .wdata_i(wdata), .wstrb_i(wstrb), .wlast_i(wlast), .wvalid_i(wvalid), .wready_o(wready),
    .bid_o(bid), .bresp_o(bresp), .bvalid_o(bvalid), .bready_i(bready),
    .arid_i('0), .araddr_i('0), .arlen_i('0), .arsize_i(3'd3), .arburst_i(2'b01),
    .arvalid_i(1'b0), .arready_o(arready_n),
    .rid_o(rid_n), .rdata_o(rdata_n), .rresp_o(rresp_n), .rlast_o(rlast_n), .rvalid_o(rvalid_n),
    .rready_i(1'b1));

  tb_checker c_cmd = new("cmd"), c_beat = new("beat"), c_rd = new("rd"), c_mem = new("mem"), c_done = new("done"),
             c_cov = new("cov");

  // ---------------- codewords ----------------
  typedef struct {
    byte hb[];                  // natural hard bits
    int  sh[];                  // un_sh per column
    int  iters, ok, nunsat, hchg, sat;
    byte img[];                 // golden hard image (OB bytes of the call's format)
    int unsigned w0, w1;        // golden status words
  } cw_t;
  cw_t cws[$];                  // codewords of the current call
  chandle g;

  int ncall = 24, ncwmax = 6, prof = 1, cdmax = 300, shm = 1, bpreq = 0, rdypct = 100;
  int c_out_en, c_stat_en, c_info, c_ob, c_os, c_nw, c_ncw;
  longint unsigned c_oa, c_sa;

  function automatic void gen_cw(ref cw_t w, input int kind);
    byte cwg[];
    w.hb = new[N];
    w.sh = new[NB];
    case (kind)
      0: foreach (w.hb[j]) w.hb[j] = byte'($urandom_range(1));
      1: foreach (w.hb[j]) w.hb[j] = 0;
      2: foreach (w.hb[j]) w.hb[j] = 1;
      3: foreach (w.hb[j]) w.hb[j] = byte'($urandom_range(99) < 2);
      4: foreach (w.hb[j]) w.hb[j] = byte'(j % 2);
      default: begin
           fr_cw(g, cwg);
           foreach (w.hb[j]) w.hb[j] = cwg[j];
         end
    endcase
    foreach (w.sh[c]) w.sh[c] = shm ? $urandom_range(Z - 1) : UNL_SH[c];
    w.iters  = $urandom_range(63);
    w.ok     = $urandom_range(1);
    w.nunsat = $urandom_range(3) == 0 ? 2047 - int'($urandom_range(2)) : $urandom_range(1024);
    case ($urandom_range(3))
      0: w.hchg = 24'hFFFFFF - $urandom_range(2);
      1: w.hchg = $urandom_range(20);
      default: w.hchg = $urandom_range(24'hFFFFFF);
    endcase
    w.sat = $urandom_range(1);
    w.img = new[c_ob];
    void'(gd_pack_bits(w.hb, c_info ? K : N, w.img));
    gd_status(w.iters, w.ok, w.nunsat, w.hchg, w.sat, w.w0, w.w1);
  endfunction

  // ---------------- expected streams ----------------
  typedef struct { longint unsigned a; int b; } cmd_t;
  cmd_t        exp_cmd[$];
  logic [63:0] exp_beat[$];

  function automatic void push_exp(int k);
    if (c_out_en) begin
      exp_cmd.push_back('{c_oa + longint'(k) * c_os, c_ob});
      for (int i = 0; i < (c_ob + 7) / 8; i++) begin
        logic [63:0] bt = '0;
        for (int l = 0; l < 8; l++) if (8 * i + l < c_ob) bt[8*l +: 8] = cws[k].img[8 * i + l];
        exp_beat.push_back(bt);
      end
    end
    if (c_stat_en) begin
      exp_cmd.push_back('{c_sa + 8 * longint'(k), 8});
      exp_beat.push_back({32'(cws[k].w1), 32'(cws[k].w0)});
    end
  endfunction

  // ---------------- core model (posedge, NBA) ----------------
  logic [P-1:0] hram [2 * NB * D];
  int  hav = 2;                 // free halves
  int  nfin = 0;                // codewords of the call finished (cw_done given)
  int  fin_t = 0;               // cycle of the next finish
  int  pend[$];                 // finished, not released codewords (call index), oldest first
  bit  run = 0;
  int  n_free = 0, max_pend = 0;

  function automatic void store(int k);
    int h = k % 2;
    for (int c = 0; c < NB; c++)
      for (int b = 0; b < D; b++) begin
        logic [P-1:0] wd;
        for (int u = 0; u < P; u++)
          if (P == Z) wd[u] = cws[k].hb[c * Z + (u - cws[k].sh[c] + Z) % Z][0];
          else        wd[u] = cws[k].hb[c * Z + b + D * u][0];
        hram[h * NB * D + c * D + b] = wd;
      end
  endfunction

  function automatic void scramble(int h);
    for (int a = 0; a < NB * D; a++)
      for (int u = 0; u < P; u++) hram[h * NB * D + a][u] = $urandom_range(1);
  endfunction

  always @(posedge clk) if (rst_n) begin
    gate <= (wd_valid && gate && !e_ready) || ($urandom_range(99) < rdypct);   // never drop a presented beat
    // hard RAM and unload shift response
    if (hd_re) hd_rdata <= hram[hd_raddr];
    else for (int u = 0; u < P; u++) hd_rdata[u] <= $urandom_range(1);
    if (pend.size() > 0 && 32'(un_a) < NB) un_sh <= LZ'(cws[pend[0]].sh[un_a]);
    else un_sh <= LZ'($urandom_range(Z - 1));
    // release (seen at this edge by the core)
    if (hd_free) begin
      hav++;
      scramble(pend[0] % 2);
      void'(pend.pop_front());
      n_free++;
    end
    // finish the next codeword
    cw_done <= 1'b0;
    if (run && nfin < c_ncw && hav > 0 && cyc >= fin_t) begin
      automatic int k = nfin;
      store(k);
      push_exp(k);
      cw_done   <= 1'b1;
      st_half   <= 1'(k % 2);
      st_iters  <= 6'(cws[k].iters);
      st_ok     <= 1'(cws[k].ok);
      st_nunsat <= 11'(cws[k].nunsat);
      st_hchg   <= 24'(cws[k].hchg);
      st_sat    <= 1'(cws[k].sat);
      hav--;
      pend.push_back(k);
      if (pend.size() > max_pend) max_pend = pend.size();
      nfin++;
      fin_t = cyc + 1 + ($urandom_range(3) == 0 ? 0 : $urandom_range(cdmax));
    end
  end

  // ---------------- monitor (negedge) ----------------
  int  rk = 0, rw = 0;          // expected read: codeword, word
  int  n_done = 0, e_done = 0;  // done_o of the call, engine done pulses of the call
  int  n_beats = 0, n_cmds = 0, n_rds = 0, n_bytes_chk = 0, n_bp = 0;
  longint unsigned n_bits = 0;
  bit  bp_prev = 0;
  logic [63:0] bp_data;

  function automatic void check_cw_mem(int k, string when);
    int nb = 0;
    if (c_out_en)
      for (int i = 0; i < c_ob; i++)
        if (u_mem.bd_read8(c_oa + longint'(k) * c_os + i) !== 8'(cws[k].img[i])) nb++;
    if (c_stat_en)
      for (int i = 0; i < 8; i++)
        if (u_mem.bd_read8(c_sa + 8 * longint'(k) + i) !== (i < 4 ? 8'(cws[k].w0 >> (8 * i)) : 8'(cws[k].w1 >> (8 * (i - 4))))) nb++;
    n_bytes_chk += (c_out_en ? c_ob : 0) + (c_stat_en ? 8 : 0);
    if (nb != 0) c_mem.fail($sformatf("%s: cw %0d: %0d bytes differ", when, k, nb));
    else c_mem.pass();
  endfunction

  always @(negedge clk) if (rst_n) begin
    // commands
    if (cmd_valid && cmd_ready) begin
      n_cmds++;
      if (exp_cmd.size() == 0) c_cmd.fail($sformatf("cycle %0d: unexpected command %h %0d", cyc, cmd_addr, cmd_bytes));
      else begin
        automatic cmd_t e = exp_cmd.pop_front();
        if (cmd_addr !== 32'(e.a) || cmd_bytes !== 32'(e.b))
          c_cmd.fail($sformatf("cycle %0d: command %h %0d exp %h %0d", cyc, cmd_addr, cmd_bytes, e.a, e.b));
        else c_cmd.pass();
      end
    end
    // beats: valid/ready protocol (held beat keeps valid and data)
    if (bp_prev) begin
      if (wd_valid !== 1'b1 || wd_data !== bp_data) c_beat.fail($sformatf("cycle %0d: held beat changed (valid %b)", cyc, wd_valid));
      else c_beat.pass();
    end
    bp_prev = wd_valid && !wd_ready;
    bp_data = wd_data;
    if (wd_valid && !wd_ready) n_bp++;
    if (wd_valid && wd_ready) begin
      n_beats++;
      if (exp_beat.size() == 0) c_beat.fail($sformatf("cycle %0d: unexpected beat %h", cyc, wd_data));
      else begin
        automatic logic [63:0] e = exp_beat.pop_front();
        n_bits += 64;
        if (wd_data !== e) c_beat.fail($sformatf("cycle %0d: beat %h exp %h (diff %h)", cyc, wd_data, e, wd_data ^ e));
        else c_beat.pass();
      end
    end
    // hard RAM reads
    if (hd_re) begin
      n_rds++;
      if (pend.size() == 0 || pend[0] != rk || !c_out_en)
        c_rd.fail($sformatf("cycle %0d: read %0d while codeword %0d is not finished / output off", cyc, hd_raddr, rk));
      else if (hd_raddr !== HAW'((rk % 2) * NB * D + rw) || un_a !== CW'(rw / D))
        c_rd.fail($sformatf("cycle %0d: read addr %0d un_a %0d exp %0d %0d", cyc, hd_raddr, un_a, (rk % 2) * NB * D + rw, rw / D));
      else c_rd.pass();
      rw++;
    end
    if (hd_free) begin
      if (pend.size() == 0) c_done.fail($sformatf("cycle %0d: hd_free with nothing finished", cyc));
      else if (c_out_en && (pend[0] != rk || rw != c_nw))
        c_done.fail($sformatf("cycle %0d: hd_free of cw %0d after %0d of %0d reads", cyc, pend[0], rw, c_nw));
      else c_done.pass();
      rk++;
      rw = 0;
    end
    // done
    if (wr_done) e_done++;
    begin
      automatic int nc = c_out_en + c_stat_en;
      automatic bit exp_d = (nc == 0) ? hd_free : (wr_done && e_done % nc == 0);
      if (done !== exp_d) c_done.fail($sformatf("cycle %0d: done %b exp %b (engine done %0d)", cyc, done, exp_d, e_done));
      else if (done) c_done.pass();
    end
    if (done) begin
      if (n_done >= c_ncw) c_done.fail($sformatf("cycle %0d: done %0d of %0d", cyc, n_done + 1, c_ncw));
      else check_cw_mem(n_done, $sformatf("cycle %0d done", cyc));
      n_done++;
    end
  end

  // ---------------- calls ----------------
  byte unsigned shadow [longint unsigned];

  task automatic prefill(longint unsigned a, longint unsigned n);
    for (longint unsigned i = 0; i < n; i++) begin
      byte unsigned v = 8'($urandom);
      u_mem.bd_write8(a + i, v);
      shadow[a + i] = v;
    end
  endtask

  task automatic do_call(int ci);
    int combo;
    combo     = ci < 8 ? ci : $urandom_range(7);
    if (ci >= 8 && $urandom_range(3) != 0) combo = combo | 3;   // mostly both outputs
    c_out_en  = combo & 1;
    c_stat_en = (combo >> 1) & 1;
    c_info    = (combo >> 2) & 1;
    c_ob      = c_info ? K / 8 : N / 8;
    c_os      = (c_ob + 7) / 8 * 8;       // codeword stride (8-byte aligned commands)
    c_nw      = (c_info ? NB - MB : NB) * D;
    c_ncw     = 1 + $urandom_range(ncwmax - 1);
    c_oa      = 64'h1000_0000 + 64'(ci) * 64'h10_0000 + 8 * longint'($urandom_range(511));
    c_sa      = 64'h3000_0000 + 64'(ci) * 64'h1_0000 + 8 * longint'($urandom_range(511));
    cws.delete();
    for (int k = 0; k < c_ncw; k++) begin
      cw_t w;
      gen_cw(w, k == 0 && ci < 6 ? ci : $urandom_range(5));
      cws.push_back(w);
    end
    // memory: random prefill of buffers + guards, shadow = prefill + golden images
    shadow.delete();
    prefill(c_oa - GUARD, longint'(c_ncw) * c_os + 2 * GUARD);
    prefill(c_sa - GUARD, 8 * longint'(c_ncw) + 2 * GUARD);
    for (int k = 0; k < c_ncw; k++) begin
      if (c_out_en) for (int i = 0; i < c_ob; i++) shadow[c_oa + longint'(k) * c_os + i] = 8'(cws[k].img[i]);
      if (c_stat_en) for (int i = 0; i < 8; i++)
        shadow[c_sa + 8 * longint'(k) + i] = i < 4 ? 8'(cws[k].w0 >> (8 * i)) : 8'(cws[k].w1 >> (8 * (i - 4)));
    end
    // configuration and start
    @(posedge clk);
    out_en    <= 1'(c_out_en);
    stat_en   <= 1'(c_stat_en);
    out_info  <= 1'(c_info);
    out_addr  <= 32'(c_oa);
    stat_addr <= 32'(c_sa);
    cfg_burst <= 9'($urandom_range(MAXB));
    cfg_outs  <= 7'($urandom_range(4));
    start     <= 1'b1;
    @(posedge clk);
    start     <= 1'b0;
    nfin = 0; rk = 0; rw = 0; n_done = 0; e_done = 0;
    fin_t = cyc + $urandom_range(20);
    run = 1;
    fork
      while (!(n_done == c_ncw && !e_busy && pend.size() == 0)) @(posedge clk);
      begin
        repeat (c_ncw * (cdmax + 40 * N / 64 + 2000)) @(posedge clk);
        c_done.fail($sformatf("call %0d: timeout, %0d of %0d done", ci, n_done, c_ncw));
      end
    join_any
    disable fork;
    run = 0;
    repeat (3) @(posedge clk);
    @(negedge clk);
    // whole area
    begin
      int nb = 0;
      foreach (shadow[a]) if (u_mem.bd_read8(a) !== shadow[a]) begin
        if (nb < 4) $display("  addr %h: mem %h exp %h", a, u_mem.bd_read8(a), shadow[a]);
        nb++;
      end
      if (nb != 0) c_mem.fail($sformatf("call %0d (out_en %0d stat_en %0d info %0d ncw %0d): %0d bytes differ in the area",
                                        ci, c_out_en, c_stat_en, c_info, c_ncw, nb));
      else c_mem.pass();
    end
    if (exp_cmd.size() != 0 || exp_beat.size() != 0)
      c_cmd.fail($sformatf("call %0d: %0d commands / %0d beats missing", ci, exp_cmd.size(), exp_beat.size()));
    else c_cmd.pass();
    if (n_done != c_ncw) c_done.fail($sformatf("call %0d: %0d done of %0d", ci, n_done, c_ncw));
    else c_done.pass();
  endtask

  initial begin
    int seed;
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("NCALL=%d", ncall));
    void'($value$plusargs("NCWMAX=%d", ncwmax));
    void'($value$plusargs("PROF=%d", prof));
    void'($value$plusargs("CDMAX=%d", cdmax));
    void'($value$plusargs("SHM=%d", shm));
    void'($value$plusargs("BP=%d", bpreq));
    void'($value$plusargs("RDYPCT=%d", rdypct));
    $display("tb_out_pack: code %s Z %0d NB %0d MB %0d P %0d D %0d seed %0d NCALL %0d NCWMAX %0d PROF %0d CDMAX %0d SHM %0d",
             ldpc_code_pkg::CODE_NAME, Z, NB, MB, P, D, seed, ncall, ncwmax, prof, cdmax, shm);
    g = fr_open("../../model/code");
    case (prof)
      0: begin u_mem.cfg_stall(0, 0, 0, 0, 0); u_mem.cfg_lat(1, 1, 1, 1); end
      1: begin u_mem.cfg_stall(0, 20, 20, 0, 20); u_mem.cfg_lat(1, 4, 1, 8); end
      default: begin u_mem.cfg_stall(0, 60, 60, 0, 50); u_mem.cfg_lat(1, 4, 4, 30); end
    endcase
    for (int a = 0; a < 2 * NB * D; a++) hram[a] = '0;
    repeat (3) @(posedge clk);
    rst_n <= 1'b1;
    repeat (2) @(posedge clk);
    // +BP=1: B responses withheld in random windows, so the engine reaches its outstanding limit, stops taking
    // commands and its data buffer fills (backpressure on out_pack's beats)
    if (bpreq)
      fork
        forever begin
          repeat ($urandom_range(300, 1500)) @(posedge clk);
          u_mem.inj_hang(1'b0, 1'b1);
          repeat ($urandom_range(100, 600)) @(posedge clk);
          u_mem.inj_hang(1'b0, 1'b0);
        end
      join_none
    for (int ci = 0; ci < ncall; ci++) do_call(ci);
    // coverage
    if (max_pend < 2) c_cov.fail("never two finished codewords at once"); else c_cov.pass();
    if (bpreq && n_bp == 0) c_cov.fail("no backpressure on the data beats"); else c_cov.pass();
    $display("tb_out_pack: calls %0d, commands %0d, beats %0d (%0d bits), reads %0d, memory bytes checked %0d, releases %0d, backpressure cycles %0d, max finished %0d",
             ncall, n_cmds, n_beats, n_bits, n_rds, n_bytes_chk, n_free, n_bp, max_pend);
    gd_close(g);
    void'(tb_final_report('{c_cmd, c_beat, c_rd, c_mem, c_done, c_cov}));
    $finish;
  end
endmodule
