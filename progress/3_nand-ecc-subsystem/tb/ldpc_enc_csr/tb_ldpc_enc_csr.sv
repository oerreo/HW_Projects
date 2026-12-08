// tb_ldpc_enc_csr: ldpc_enc_csr (rtl/l3/ldpc_enc_csr.sv, N4-10) alone against a register-file model written from
// docs/spec/ip3_arch.md 5.1 (register map), 5.2 (call rules), 5.3 (buffer lengths IS, OS) and 5.4. Same method as
// tb_ldpc_dec_csr (IP1).
//
// Every cycle the TB drives (posedge, non-blocking) a random register access interface (write strobe with a random
// address and data, read strobe with a random address) and random events: call_end_i (only while the model's call
// runs, +PEND per mille per call cycle), cw_done_i (only while the call runs), rd_resp_ev_i, wr_resp_ev_i,
// rd_stall_ev_i, wr_stall_ev_i. At negedge it compares with the model: rd_data_o for the presented read address,
// start_o, busy_o, done_sticky_o, the latched op_* outputs from s + 1 (op_in_bytes_o while a started call runs),
// then advances the model by one clock. The verdict uses 64-bit integers on the whole 32-bit register values:
// BAD_DESC = NCW not in 1..65535, IN_ADDR + IS * NCW > 2^32, OUT_ADDR + OS * NCW > 2^32; MISALIGN = IN or OUT
// [2:0] != 0. Descriptor values are drawn around the 2^32 edges (address 2^32 - L, 2^32 - L + 8 for the NCW
// register value at the time of the write), unaligned, 0, top; NCW 0, 1, 2, 7, 64, 65535, 65536, 2^32 - 1, random.
// Coverage (each must happen): accepted calls, starts, every BAD_DESC cause alone, every MISALIGN address, each 2^32
// edge accepted, START_BUSY in the check and in the call, BAD_OP while idle, CTRL in the end cycle (start 0 and 1),
// W1C against a set of the same bit, every ERR bit, descriptor writes in the check, CYCLES_HI and the RD_STALL wrap
// (counters preset below 2^32 by force / release in DUT and model, once per call until both are seen).
// Plusargs: +SEED +N_CYC +PEND +PCW +PWR +PCTRL.
`timescale 1ns / 1ps
module tb_ldpc_enc_csr #(
  parameter int C_CHK = 2
);
  import tb_util_pkg::*;
  import ldpc_code_pkg::N, ldpc_code_pkg::K, ldpc_code_pkg::MB, ldpc_code_pkg::NB, ldpc_code_pkg::LZ,
         ldpc_code_pkg::CODE_HASH, ldpc_code_pkg::CODE_NAME;

  localparam int ADDR_W = 12;
  localparam longint unsigned TOP = 64'h1_0000_0000;
  localparam longint unsigned IS = K / 8, OS = (N / 8 + 7) / 8 * 8;
  localparam int A_ID = 'h00, A_CONFIG = 'h04, A_CTRL = 'h08, A_STATUS = 'h0C, A_ERR = 'h10, A_CYCLES = 'h14,
                 A_RDST = 'h18, A_WRST = 'h1C, A_OPS = 'h20, A_CODEID = 'h24, A_HASH = 'h28, A_CYCHI = 'h2C,
                 A_IN = 'h40, A_OUT = 'h44, A_STAT = 'h48, A_NCW = 'h4C, A_ITMAX = 'h50, A_FLAGS = 'h54,
                 A_NDONE = 'h74;
  // A_STAT, A_ITMAX, A_FLAGS are IP1 registers that do not exist here (read 0, writes ignored)
  int addrs[] = '{A_ID, A_CONFIG, A_CTRL, A_STATUS, A_ERR, A_CYCLES, A_RDST, A_WRST, A_OPS, A_CODEID, A_HASH,
                  A_CYCHI, A_IN, A_OUT, A_STAT, A_NCW, A_ITMAX, A_FLAGS, A_NDONE};

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic              wr_en = 0, rd_en = 0, call_end = 0, cw_done = 0;
  logic              rd_resp = 0, wr_resp = 0, rd_stall = 0, wr_stall = 0;
  logic [ADDR_W-1:0] wr_addr = 0, rd_addr = 0;
  logic [31:0]       wr_data = 0, rd_data;
  logic              start_o, busy_o, dsticky_o;
  logic [31:0]       op_in, op_out, op_inb;
  logic [15:0]       op_ncw;

  ldpc_enc_csr #(.ADDR_W(ADDR_W), .FCLK_MHZ(100), .C_CHK(C_CHK)) dut (
    .clk, .rst_n,
    .wr_en_i (wr_en), .wr_addr_i (wr_addr), .wr_data_i (wr_data),
    .rd_en_i (rd_en), .rd_addr_i (rd_addr), .rd_data_o (rd_data),
    .start_o, .busy_o, .done_sticky_o (dsticky_o), .call_end_i (call_end),
    .op_in_addr_o (op_in), .op_out_addr_o (op_out), .op_ncw_o (op_ncw), .op_in_bytes_o (op_inb),
    .cw_done_i (cw_done), .rd_resp_ev_i (rd_resp), .wr_resp_ev_i (wr_resp),
    .rd_stall_ev_i (rd_stall), .wr_stall_ev_i (wr_stall));

  // ---------------------------------------------------------------------------------------------
  // model state (= DUT register state between two posedges)
  // ---------------------------------------------------------------------------------------------
  longint unsigned m_in, m_out, m_ncw;
  bit              m_chk, m_busy, m_done;
  int              m_ccnt;
  bit [5:0]        m_err;
  longint unsigned m_cyc, m_rdst, m_wrst, m_ops, m_ndone;
  longint unsigned l_in, l_out, l_ncw;
  bit              l_valid;

  function automatic void m_reset();
    m_in = 0; m_out = 0; m_ncw = 0;
    m_chk = 0; m_busy = 0; m_done = 0; m_ccnt = 0; m_err = 0;
    m_cyc = 0; m_rdst = 0; m_wrst = 0; m_ops = 0; m_ndone = 0;
    l_valid = 0;
  endfunction

  // verdict of the latched descriptor: bit 0 BAD_DESC, bit 1 MISALIGN; cause bits for the coverage
  function automatic bit [1:0] m_verdict(output int cause);
    bit bad = 0, mis = 0;
    cause = 0;
    if (l_ncw == 0 || l_ncw > 65535)          begin bad = 1; cause |= 1; end
    if (l_ncw <= 65535) begin
      if (l_in + IS * l_ncw > TOP)            begin bad = 1; cause |= 8; end
      if (l_out + OS * l_ncw > TOP)           begin bad = 1; cause |= 16; end
      if (l_in + IS * l_ncw == TOP)           cause |= 4096;
      if (l_out + OS * l_ncw == TOP)          cause |= 8192;
    end
    if (l_in[2:0] != 0)                       begin mis = 1; cause |= 64; end
    if (l_out[2:0] != 0)                      begin mis = 1; cause |= 128; end
    return {mis, bad};
  endfunction

  function automatic logic [31:0] m_read(int a);
    if (a >= 256) return 0;
    case (a & 'hFC)
      A_ID:     return 32'h4C45_0001;
      A_CONFIG: return {8'd0, 4'(LZ), 12'd0, 8'd100};
      A_STATUS: return {29'd0, m_err != 0, m_done, m_chk || m_busy};
      A_ERR:    return 32'(m_err);
      A_CYCLES: return m_cyc[31:0];
      A_CYCHI:  return m_cyc[63:32];
      A_RDST:   return m_rdst[31:0];
      A_WRST:   return m_wrst[31:0];
      A_OPS:    return m_ops[31:0];
      A_CODEID: return {16'd0, 8'(NB), 8'(MB)};
      A_HASH:   return CODE_HASH;
      A_IN:     return m_in;
      A_OUT:    return m_out;
      A_NCW:    return m_ncw;
      A_NDONE:  return m_ndone[31:0];
      default:  return 0;
    endcase
  endfunction

  tb_checker c_rd = new("rd_data"), c_ctl = new("start_busy"), c_op = new("op_outputs"), c_cov = new("coverage");
  int cov[string];
  function automatic void hit(string k);
    if (cov.exists(k)) cov[k]++; else cov[k] = 1;
  endfunction

  // ---------------------------------------------------------------------------------------------
  // stimulus
  // ---------------------------------------------------------------------------------------------
  int pend = 20, pcw = 10, pwr = 60, pctrl = 15;

  function automatic longint unsigned len_of(int a);
    return (a == A_IN) ? IS * m_ncw : OS * m_ncw;
  endfunction

  function automatic logic [31:0] draw_value(int a);
    int u = $urandom_range(99);
    case (a)
      A_IN, A_OUT: begin
        longint unsigned l = (m_ncw <= 65535) ? len_of(a) : 0;
        if (u < 25 && l <= TOP)                     return 32'(TOP - l);
        else if (u < 40 && l + 8 <= TOP && l > 0)   return 32'(TOP - l + 8);
        else if (u < 50)                            return $urandom & ~32'h7 | 32'($urandom_range(1, 7));
        else if (u < 55)                            return 32'hFFFF_FFF8;
        else if (u < 60)                            return 0;
        else                                        return {4'h0, 28'($urandom)} & ~32'h7;
      end
      A_NCW: begin
        int v[8] = '{0, 1, 2, 7, 64, 65535, 65536, -1};
        if (u < 60) return 32'(v[$urandom_range(7)]);
        else if (u < 80) return $urandom_range(1, 100);
        else return $urandom;
      end
      A_CTRL:  return (u < 75) ? 32'h11 : (u < 85) ? 32'h10 : (u < 92) ? {$urandom_range(15), 4'h1} :
                      {$urandom_range(15), 3'b000, 1'($urandom)};
      A_ERR:   return (u < 50) ? 32'h3F : $urandom;
      default: return $urandom;
    endcase
  endfunction

  function automatic int draw_addr();
    int u = $urandom_range(99), a;
    if (u < pctrl) a = A_CTRL;
    else if (u < 70) begin
      int d[7] = '{A_IN, A_OUT, A_NCW, A_ERR, A_STAT, A_ITMAX, A_FLAGS};
      a = d[$urandom_range(u < 60 ? 3 : 6)];
    end else if (u < 95) a = addrs[$urandom_range(addrs.size() - 1)];
    else a = (u < 98) ? $urandom_range(0, 255) : $urandom_range(256, 4095);
    if ($urandom_range(9) == 0) a = (a & ~3) | $urandom_range(3);
    return a;
  endfunction

  int unsigned seed;
  int          n_cyc = 100000, cyc = 0;
  bit          wrapped = 0, wrap_call = 0;

  task automatic drive();
    int a;
    wr_en <= 1'b0;
    if ($urandom_range(99) < pwr) begin
      a = draw_addr();
      wr_en   <= 1'b1;
      wr_addr <= ADDR_W'(a);
      wr_data <= draw_value(a & 'hFFC);
    end else begin
      wr_addr <= ADDR_W'($urandom);
      wr_data <= $urandom;
    end
    rd_en   <= 1'($urandom);
    rd_addr <= ADDR_W'(($urandom_range(9) < 8) ? addrs[$urandom_range(addrs.size() - 1)] | $urandom_range(3)
                                                : $urandom_range(4095));
    call_end <= m_busy && ($urandom_range(999) < pend);
    cw_done  <= m_busy && ($urandom_range(99) < pcw);
    rd_resp  <= ($urandom_range(99) < 3);
    wr_resp  <= ($urandom_range(99) < 3);
    rd_stall <= 1'($urandom);
    wr_stall <= 1'($urandom);
  endtask

  // ---------------------------------------------------------------------------------------------
  // compare (negedge) and model step
  // ---------------------------------------------------------------------------------------------
  task automatic check_and_step();
    int a_w = int'(wr_addr), a_r = int'(rd_addr), wreg = (a_w < 256) ? (a_w & 'hFC) : -1;
    bit ctrl_wr = wr_en && wreg == A_CTRL, start_req = ctrl_wr && wr_data[0];
    bit idle = (!m_chk && !m_busy) || call_end, op_ok = wr_data[7:4] == 1, acc = start_req && idle && op_ok;
    bit verdict = m_chk && m_ccnt == 1, e_start = 0;
    bit [1:0] vd;
    bit [5:0] eset = 0;
    int cause = 0;
    logic [31:0] exp_rd = m_read(a_r);

    if (rd_data === exp_rd) c_rd.pass();
    else c_rd.fail($sformatf("cycle %0d addr 0x%0h: rd_data 0x%08h, model 0x%08h", cyc, a_r, rd_data, exp_rd));
    if (verdict) begin
      vd = m_verdict(cause);
      e_start = vd == 2'b00;
    end
    if (start_o === e_start && busy_o === m_busy && dsticky_o === m_done) c_ctl.pass();
    else c_ctl.fail($sformatf("cycle %0d: start %b busy %b done_sticky %b, model %b %b %b", cyc, start_o, busy_o,
                              dsticky_o, e_start, m_busy, m_done));
    if (l_valid && (m_chk || m_busy)) begin
      bit ok = op_in === 32'(l_in) && op_out === 32'(l_out) && op_ncw === 16'(l_ncw);
      if (m_busy) ok &= (op_inb === 32'(IS * l_ncw));
      if (ok) c_op.pass();
      else c_op.fail($sformatf("cycle %0d: op in %h out %h ncw %0d inb %0d, model %h %h %0d %0d", cyc, op_in, op_out,
                               op_ncw, op_inb, l_in, l_out, l_ncw, IS * l_ncw));
    end

    // coverage
    if (acc) hit("accepted");
    if (start_req && !idle) begin hit(m_chk ? "start_busy_check" : "start_busy_call"); if (!op_ok) hit("start_busy_badop"); end
    if (start_req && idle && !op_ok) hit("bad_op_idle");
    if (ctrl_wr && m_busy && call_end) hit(wr_data[0] ? "ctrl_end_start1" : "ctrl_end_start0");
    if (verdict) begin
      if (e_start) hit("start");
      if (vd[0]) hit("bad_desc");
      if (vd[1]) hit("misalign");
      if (cause == 1) hit("bd_ncw_only");
      if ((cause & 'h3F) == 8)  hit("bd_in_only");
      if ((cause & 'h3F) == 16) hit("bd_out_only");
      if (cause & 64)  hit("mis_in");
      if (cause & 128) hit("mis_out");
      if (e_start && (cause & 4096)) hit("edge_in");
      if (e_start && (cause & 8192)) hit("edge_out");
      if (l_ncw == 65535 && e_start) hit("ncw_65535");
    end
    if (wr_en && wreg == A_ERR && wr_data[5:0] != 0) hit("w1c");

    // model step (posedge)
    eset[0] = start_req && !idle;
    eset[1] = start_req && !op_ok;
    if (verdict) begin eset[2] = vd[0]; eset[3] = vd[1]; end
    eset[4] = rd_resp; eset[5] = wr_resp;
    if (wr_en && wreg == A_ERR) for (int b = 0; b < 6; b++) if (wr_data[b] && eset[b] && m_err[b]) hit($sformatf("w1c_vs_set_%0d", b));
    for (int b = 0; b < 6; b++) if (eset[b]) hit($sformatf("err_%0d", b));
    m_err = (m_err & ~((wr_en && wreg == A_ERR) ? wr_data[5:0] : 6'd0)) | eset;

    if (acc) begin
      m_cyc = 0; m_rdst = 0; m_wrst = 0; m_ndone = 0;
    end else begin
      if (m_chk || m_busy) begin
        m_cyc++;
        if (rd_stall) m_rdst = (m_rdst + 1) & 64'hFFFF_FFFF;
        if (wr_stall) m_wrst = (m_wrst + 1) & 64'hFFFF_FFFF;
      end
      if (cw_done) m_ndone = (m_ndone + 1) & 64'hFFFF_FFFF;
    end
    if (call_end) m_ops = (m_ops + 1) & 64'hFFFF_FFFF;
    if (ctrl_wr && idle && !(wr_data[0] && !op_ok)) m_done = 0;
    else if (call_end) m_done = 1;
    if (e_start) begin m_busy = 1; wrap_call = 0; end
    else if (call_end) m_busy = 0;
    if (acc) begin
      m_chk = 1; m_ccnt = C_CHK;
      l_in = m_in; l_out = m_out; l_ncw = m_ncw;
      l_valid = 1;
    end else if (m_chk) begin
      m_ccnt--;
      if (verdict) m_chk = 0;
    end
    if (wr_en && wreg >= 0)
      case (wreg)
        A_IN:  m_in = wr_data;
        A_OUT: m_out = wr_data;
        A_NCW: m_ncw = wr_data;
        default: ;
      endcase
    if (m_chk && wr_en && (wreg == A_IN || wreg == A_OUT || wreg == A_NCW)) hit("desc_write_in_check");
  endtask

  initial begin
    automatic string req[] = '{"accepted", "start", "bad_desc", "misalign", "bd_ncw_only", "bd_in_only", "bd_out_only",
                     "mis_in", "mis_out", "edge_in", "edge_out", "ncw_65535", "start_busy_check", "start_busy_call",
                     "start_busy_badop", "bad_op_idle", "ctrl_end_start0", "ctrl_end_start1", "w1c",
                     "desc_write_in_check", "cycles_hi", "stall_wrap", "err_0", "err_1", "err_2", "err_3", "err_4",
                     "err_5"};
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("N_CYC=%d", n_cyc));
    void'($value$plusargs("PEND=%d", pend));
    void'($value$plusargs("PCW=%d", pcw));
    void'($value$plusargs("PWR=%d", pwr));
    void'($value$plusargs("PCTRL=%d", pctrl));
    $display("tb_ldpc_enc_csr: code %s N %0d K %0d IS %0d OS %0d C_CHK %0d seed %0d cycles %0d pend %0d pcw %0d pwr %0d pctrl %0d",
             CODE_NAME, N, K, IS, OS, C_CHK, seed, n_cyc, pend, pcw, pwr, pctrl);
    m_reset();
    repeat (3) @(posedge clk);
    #2 rst_n = 1'b0;
    repeat (2) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    foreach (addrs[i]) begin
      @(posedge clk) rd_addr <= ADDR_W'(addrs[i]);
      @(negedge clk);
      if (rd_data === m_read(addrs[i])) c_rd.pass();
      else c_rd.fail($sformatf("reset value of 0x%0h: 0x%08h, model 0x%08h", addrs[i], rd_data, m_read(addrs[i])));
    end
    repeat (n_cyc) begin
      @(posedge clk);
      drive();
      @(negedge clk);
      // preset once per call (second half of the run) until CYCLES_HI has been seen: a call may end right after it
      if (!wrap_call && !(cov.exists("cycles_hi") && cov.exists("stall_wrap")) && m_busy && cyc > n_cyc / 2) begin
        force dut.cyc_q = 64'h0000_0000_FFFF_FFFE;
        force dut.rdst_q = 32'hFFFF_FFFE;
        force dut.wrst_q = 32'hFFFF_FFFC;
        #1;
        release dut.cyc_q;
        release dut.rdst_q;
        release dut.wrst_q;
        m_cyc = 64'h0000_0000_FFFF_FFFE; m_rdst = 32'hFFFF_FFFE; m_wrst = 32'hFFFF_FFFC;
        wrapped = 1;
        wrap_call = 1;
      end
      if (m_cyc > 64'hFFFF_FFFF) hit("cycles_hi");
      if (wrapped && m_rdst < 16 && m_busy) hit("stall_wrap");
      check_and_step();
      cyc++;
    end
    @(posedge clk);
    wr_en <= 1'b0; call_end <= 1'b0; cw_done <= 1'b0;
    foreach (req[i]) begin
      if (cov.exists(req[i]) && cov[req[i]] > 0) c_cov.pass();
      else c_cov.fail($sformatf("coverage item %s never happened", req[i]));
    end
    begin
      automatic string s = "COVERAGE";
      foreach (cov[k]) s = {s, $sformatf(" %s=%0d", k, cov[k])};
      $display("%s", s);
    end
    void'(tb_final_report('{c_rd, c_ctl, c_op, c_cov}));
    $finish;
  end
endmodule
