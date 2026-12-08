// tb_ldpc_dec_csr: ldpc_dec_csr (rtl/l3/ldpc_dec_csr.sv, N4-8) alone against a register-file model written from
// docs/spec/ip1_arch.md 8.1 (register map), 8.2 (call rules), 8.3 (buffer lengths, output stride OS) and 8.4.
//
// Every cycle the TB drives (posedge, non-blocking) a random register access interface (write strobe with a random
// address and data, read strobe with a random address; both may come in every cycle) and random events:
// call_end_i (only while the model's call runs, +PEND per mille per call cycle), cw_done_i with random status
// fields (only while the call runs), rd_resp_ev_i, wr_resp_ev_i, llr_range_ev_i, rd_stall_ev_i, wr_stall_ev_i.
// At negedge it compares with the model: rd_data_o for the presented read address (every cycle; the read mux is
// combinational), start_o, busy_o, done_sticky_o, the latched op_* outputs from s + 1 (op_in_bytes_o while a started
// call runs), then
// advances the model by one clock.
// The model computes the verdict with 64-bit integers on the whole 32-bit register values (NCW, ITER_MAX as written):
// BAD_DESC = NCW not in 1..65535, ITER_MAX not in 1..63, et = 3, IN_ADDR + N * NCW > 2^32,
// out_en and OUT_ADDR + OS * NCW > 2^32 (OS = OB rounded up to 8 bytes, OB = N/8 or K/8 by out_info),
// stat_en and STAT_ADDR + 8 * NCW > 2^32; MISALIGN = a used address with [2:0] != 0.
// Descriptor values are drawn so that the 2^32 edges are hit: addresses 2^32 - L (L = the buffer length of the
// NCW register value at the time of the write; accepted) and 2^32 - L + 8 (BAD_DESC), unaligned, 0, top; NCW
// 0, 1, 2, 7, 64, 65535, 65536, 2^32 - 1, random; ITER_MAX 0, 1, 20, 63, 64, 65, 2^32 - 1; FLAGS 0..31.
// Coverage (each must happen, counted): accepted calls, starts, every BAD_DESC cause alone, every MISALIGN address,
// each 2^32 edge accepted and rejected (in, out, stat, out_info stride), an out / stat overflow ignored because the
// output is off, START_BUSY in the check and in the call, BAD_OP while idle, CTRL in the end cycle (start 0 and 1),
// W1C against a set of the same bit, every ERR bit, NSUSP and NFAIL increments, SUM_HCHG saturation, CYCLES_HI and
// the RD_STALL wrap (counters preset below 2^32 once by force / release in DUT and model: 2^32 cycles are not run).
// N4-11 (ip2_arch.md 3, 6): FLAGS [6:5] fmt (fmt 3 = BAD_DESC, input length N_B(fmt) * NCW with N_B = 8 ceil(N / K),
// K = 8 / 16 / 10), op_fmt_o, ID version 2, CONFIG[30], LLR table window 0x100 + 4 i (saturating int8 write while
// idle, ERR.LLR_RANGE for an out-of-range value, ERR.LUT_BUSY and no change while not idle, sign-extended read),
// lut_o compared every cycle. Coverage adds fmt 1 / 2 edges and length violations, fmt 3, LUT writes idle / busy /
// out of range / in the call_end cycle, ERR bit 7.
// Plusargs: +SEED +N_CYC (cycles) +PEND (call end per mille per busy cycle) +PCW (cw_done percent) +PWR (write
// strobe percent) +PCTRL (percent of writes that go to CTRL) +PLUT (percent of writes that go to the LLR table).
`timescale 1ns / 1ps
module tb_ldpc_dec_csr #(
  parameter int P     = ldpc_code_pkg::Z,
  parameter int C_CHK = 2
);
  import tb_util_pkg::*;
  import ldpc_code_pkg::N, ldpc_code_pkg::K, ldpc_code_pkg::MB, ldpc_code_pkg::NB, ldpc_code_pkg::LZ,
         ldpc_code_pkg::CODE_HASH, ldpc_code_pkg::CODE_NAME;

  localparam int ADDR_W = 12;
  localparam longint unsigned TOP = 64'h1_0000_0000;
  localparam longint unsigned N_B0 = N, N_B1 = (N + 15) / 16 * 8, N_B2 = (N + 9) / 10 * 8;
  localparam longint unsigned OS_F = (N / 8 + 7) / 8 * 8, OS_I = (K / 8 + 7) / 8 * 8;
  localparam int W_CH = ldpc_pkg::W_CH, LCH = (1 << (W_CH - 1)) - 1, A_LUT = 'h100;
  localparam int A_ID = 'h00, A_CONFIG = 'h04, A_CTRL = 'h08, A_STATUS = 'h0C, A_ERR = 'h10, A_CYCLES = 'h14,
                 A_RDST = 'h18, A_WRST = 'h1C, A_OPS = 'h20, A_CODEID = 'h24, A_HASH = 'h28, A_CYCHI = 'h2C,
                 A_IN = 'h40, A_OUT = 'h44, A_STAT = 'h48, A_NCW = 'h4C, A_ITMAX = 'h50, A_FLAGS = 'h54,
                 A_HTH = 'h58, A_LST0 = 'h60, A_LST1 = 'h64, A_SUMIT = 'h68, A_NFAIL = 'h6C, A_MAXIT = 'h70,
                 A_NDONE = 'h74, A_NSUSP = 'h78, A_SUMH = 'h7C;
  int addrs[] = '{A_ID, A_CONFIG, A_CTRL, A_STATUS, A_ERR, A_CYCLES, A_RDST, A_WRST, A_OPS, A_CODEID, A_HASH,
                  A_CYCHI, A_IN, A_OUT, A_STAT, A_NCW, A_ITMAX, A_FLAGS, A_HTH, A_LST0, A_LST1, A_SUMIT, A_NFAIL,
                  A_MAXIT, A_NDONE, A_NSUSP, A_SUMH};

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic              wr_en = 0, rd_en = 0, call_end = 0, cw_done = 0, st_ok = 0, st_sat = 0;
  logic              rd_resp = 0, wr_resp = 0, llr_range = 0, rd_stall = 0, wr_stall = 0;
  logic [ADDR_W-1:0] wr_addr = 0, rd_addr = 0;
  logic [31:0]       wr_data = 0, rd_data;
  logic [5:0]        st_iters = 0;
  logic [10:0]       st_nunsat = 0;
  logic [23:0]       st_hchg = 0;
  logic              start_o, busy_o, dsticky_o, op_oe, op_se, op_oi;
  logic [31:0]       op_in, op_out, op_stat, op_inb;
  logic [15:0]       op_ncw;
  logic [5:0]        op_itmax;
  logic [1:0]        op_et, op_fmt;
  logic [64*W_CH-1:0] lut_o;

  ldpc_dec_csr #(.ADDR_W(ADDR_W), .FCLK_MHZ(100), .C_CHK(C_CHK), .P(P)) dut (
    .clk, .rst_n,
    .wr_en_i (wr_en), .wr_addr_i (wr_addr), .wr_data_i (wr_data),
    .rd_en_i (rd_en), .rd_addr_i (rd_addr), .rd_data_o (rd_data),
    .start_o, .busy_o, .done_sticky_o (dsticky_o), .call_end_i (call_end),
    .op_in_addr_o (op_in), .op_out_addr_o (op_out), .op_stat_addr_o (op_stat), .op_ncw_o (op_ncw),
    .op_iter_max_o (op_itmax), .op_et_o (op_et), .op_out_en_o (op_oe), .op_stat_en_o (op_se),
    .op_out_info_o (op_oi), .op_fmt_o (op_fmt), .op_in_bytes_o (op_inb), .lut_o (lut_o),
    .cw_done_i (cw_done), .st_iters_i (st_iters), .st_ok_i (st_ok), .st_nunsat_i (st_nunsat),
    .st_hchg_i (st_hchg), .st_sat_i (st_sat),
    .rd_resp_ev_i (rd_resp), .wr_resp_ev_i (wr_resp), .llr_range_ev_i (llr_range),
    .rd_stall_ev_i (rd_stall), .wr_stall_ev_i (wr_stall));

  // ---------------------------------------------------------------------------------------------
  // model state (= DUT register state between two posedges)
  // ---------------------------------------------------------------------------------------------
  longint unsigned m_in, m_out, m_stat, m_ncw, m_itmax, m_hth, m_flags;
  bit              m_chk, m_busy, m_done;
  int              m_ccnt;
  bit [7:0]        m_err;
  int              m_lut [64];
  longint unsigned m_cyc, m_rdst, m_wrst, m_ops, m_sumit, m_nfail, m_maxit, m_ndone, m_nsusp, m_sumh, m_lst0, m_lst1;
  // latched descriptor
  longint unsigned l_in, l_out, l_stat, l_ncw, l_itmax, l_hth, l_flags;
  bit              l_valid;     // from s + 1 (check or call)

  function automatic void m_reset();
    m_in = 0; m_out = 0; m_stat = 0; m_ncw = 0; m_itmax = 20; m_hth = 4096; m_flags = 'h0D;
    m_chk = 0; m_busy = 0; m_done = 0; m_ccnt = 0; m_err = 0;
    m_cyc = 0; m_rdst = 0; m_wrst = 0; m_ops = 0;
    m_sumit = 0; m_nfail = 0; m_maxit = 0; m_ndone = 0; m_nsusp = 0; m_sumh = 0; m_lst0 = 0; m_lst1 = 0;
    l_valid = 0;
    foreach (m_lut[i]) m_lut[i] = 0;
  endfunction

  function automatic longint unsigned m_nb(longint unsigned fl);
    case (fl[6:5])
      1: return N_B1;
      2: return N_B2;
      default: return N_B0;
    endcase
  endfunction

  function automatic longint unsigned m_os(longint unsigned fl);
    return fl[4] ? OS_I : OS_F;
  endfunction

  // verdict of the latched descriptor: bit 0 BAD_DESC, bit 1 MISALIGN; cause bits for the coverage
  function automatic bit [1:0] m_verdict(output int cause);
    bit bad = 0, mis = 0;
    bit oe = l_flags[2], se = l_flags[3];
    cause = 0;
    if (l_ncw == 0 || l_ncw > 65535)                  begin bad = 1; cause |= 1; end
    if (l_itmax == 0 || l_itmax > 63)                 begin bad = 1; cause |= 2; end
    if (l_flags[1:0] == 3)                            begin bad = 1; cause |= 4; end
    if (l_flags[6:5] == 3)                            begin bad = 1; cause |= 'h10000; end
    if (l_ncw <= 65535) begin
      if (l_in + m_nb(l_flags) * l_ncw > TOP)         begin bad = 1; cause |= 8; end
      if (oe && l_out + m_os(l_flags) * l_ncw > TOP)  begin bad = 1; cause |= 16; end
      if (se && l_stat + 8 * l_ncw > TOP)             begin bad = 1; cause |= 32; end
      if (!oe && l_out + m_os(l_flags) * l_ncw > TOP) cause |= 1024;   // ignored: output off
      if (!se && l_stat + 8 * l_ncw > TOP)            cause |= 2048;
      if (l_in + m_nb(l_flags) * l_ncw == TOP)        cause |= 4096;   // exact edges accepted
      if (oe && l_out + m_os(l_flags) * l_ncw == TOP) cause |= 8192 << l_flags[4];
      if (se && l_stat + 8 * l_ncw == TOP)            cause |= 32768;
    end else if (l_ncw > 65535) begin
      // the DUT uses NCW[15:0] for the products; the verdict is BAD_DESC anyway
    end
    if (l_in[2:0] != 0)                               begin mis = 1; cause |= 64; end
    if (oe && l_out[2:0] != 0)                        begin mis = 1; cause |= 128; end
    if (se && l_stat[2:0] != 0)                       begin mis = 1; cause |= 256; end
    return {mis, bad};
  endfunction

  function automatic logic [31:0] m_read(int a);
    if (a >= 512) return 0;
    if (a >= 256) return 32'(m_lut[(a >> 2) & 63]);
    case (a & 'hFC)
      A_ID:     return 32'h4C44_0002;
      A_CONFIG: return {2'b01, 1'b1, 1'(ldpc_pkg::AUPD), 4'($clog2(P)), 4'(LZ), 4'(ldpc_pkg::W_A), 4'(ldpc_pkg::W_M),
                        4'(ldpc_pkg::W_CH), 8'd100};
      A_STATUS: return {29'd0, m_err != 0, m_done, m_chk || m_busy};
      A_ERR:    return 32'(m_err);
      A_CYCLES: return m_cyc[31:0];
      A_CYCHI:  return m_cyc[63:32];
      A_RDST:   return m_rdst[31:0];
      A_WRST:   return m_wrst[31:0];
      A_OPS:    return m_ops[31:0];
      A_CODEID: return {11'd0, 5'(ldpc_pkg::NMS_NUM), 8'(NB), 8'(MB)};
      A_HASH:   return CODE_HASH;
      A_IN:     return m_in;
      A_OUT:    return m_out;
      A_STAT:   return m_stat;
      A_NCW:    return m_ncw;
      A_ITMAX:  return m_itmax;
      A_FLAGS:  return m_flags;
      A_HTH:    return m_hth;
      A_LST0:   return m_lst0;
      A_LST1:   return m_lst1;
      A_SUMIT:  return m_sumit[31:0];
      A_NFAIL:  return m_nfail[31:0];
      A_MAXIT:  return m_maxit[31:0];
      A_NDONE:  return m_ndone[31:0];
      A_NSUSP:  return m_nsusp[31:0];
      A_SUMH:   return m_sumh[31:0];
      default:  return 0;
    endcase
  endfunction

  // ---------------------------------------------------------------------------------------------
  // checkers and coverage
  // ---------------------------------------------------------------------------------------------
  tb_checker c_rd = new("rd_data"), c_ctl = new("start_busy"), c_op = new("op_outputs"), c_cov = new("coverage"),
             c_lut = new("lut_o");
  int cov[string];
  function automatic void hit(string k);
    if (cov.exists(k)) cov[k]++; else cov[k] = 1;
  endfunction

  // ---------------------------------------------------------------------------------------------
  // stimulus
  // ---------------------------------------------------------------------------------------------
  int pend = 20, pcw = 10, pwr = 60, pctrl = 15, plut = 10;
  bit long_call = 0;   // per call: 20 % of the calls run long with many saturated hchg (SUM_HCHG saturation)

  function automatic longint unsigned len_of(int a);
    case (a)
      A_IN:   return m_nb(m_flags) * m_ncw;
      A_OUT:  return m_os(m_flags) * m_ncw;
      default: return 8 * m_ncw;
    endcase
  endfunction

  function automatic logic [31:0] draw_value(int a);
    int u = $urandom_range(99);
    case (a)
      A_IN, A_OUT, A_STAT: begin
        longint unsigned l = (m_ncw <= 65535) ? len_of(a) : 0;
        if (u < 25 && l <= TOP)        return 32'(TOP - l);           // exact edge (0 when l = 0 wraps to 0)
        else if (u < 40 && l + 8 <= TOP && l > 0) return 32'(TOP - l + 8);  // 8 bytes beyond
        else if (u < 50)               return $urandom & ~32'h7 | 32'($urandom_range(1, 7));  // unaligned
        else if (u < 55)               return 32'hFFFF_FFF8;
        else if (u < 60)               return 0;
        else                           return {4'h0, 28'($urandom)} & ~32'h7;
      end
      A_NCW: begin
        int v[8] = '{0, 1, 2, 7, 64, 65535, 65536, -1};
        if (u < 60) return 32'(v[$urandom_range(7)]);
        else if (u < 80) return $urandom_range(1, 100);
        else return $urandom;
      end
      A_ITMAX: begin
        int v[7] = '{0, 1, 20, 63, 64, 65, -1};
        if (u < 50) return 32'(v[$urandom_range(6)]);
        else if (u < 90) return $urandom_range(1, 63);
        else return $urandom;
      end
      A_FLAGS: return (u < 80) ? 32'($urandom_range(127)) : $urandom;
      A_HTH:   return (u < 50) ? 32'($urandom_range(0, 1 << 24)) : (u < 70) ? 32'h0 : $urandom;
      A_CTRL:  return (u < 75) ? 32'h11 : (u < 85) ? 32'h10 : (u < 92) ? {$urandom_range(15), 4'h1} :
                      {$urandom_range(15), 3'b000, 1'($urandom)};
      A_ERR:   return (u < 50) ? 32'hFF : $urandom;
      A_LUT:   begin
        int v[8] = '{-128, 127, LCH, LCH + 1, -LCH, -LCH - 1, 0, -1};
        return (u < 30) ? {$urandom_range(16777215), 8'(v[$urandom_range(7)])} : (u < 80) ?
               32'(int'($urandom_range(2 * LCH)) - LCH) : $urandom;
      end
      default: return $urandom;
    endcase
  endfunction

  function automatic int draw_addr();
    int u = $urandom_range(99), a;
    if (u < pctrl) a = A_CTRL;
    else if (u < pctrl + plut) a = A_LUT + 4 * $urandom_range(63);
    else if (u < 70) begin
      int d[8] = '{A_IN, A_OUT, A_STAT, A_NCW, A_ITMAX, A_FLAGS, A_HTH, A_ERR};
      a = d[$urandom_range(7)];
    end else if (u < 95) a = addrs[$urandom_range(addrs.size() - 1)];
    else a = (u < 98) ? $urandom_range(0, 255) : $urandom_range(512, 4095);
    if ($urandom_range(9) == 0) a = (a & ~3) | $urandom_range(3);   // address bits [1:0] ignored
    return a;
  endfunction

  int unsigned seed;
  int          n_cyc = 100000, cyc = 0;
  bit          wrapped = 0;

  task automatic drive();
    int a;
    // register access
    wr_en <= 1'b0;
    if ($urandom_range(99) < pwr) begin
      a = draw_addr();
      wr_en   <= 1'b1;
      wr_addr <= ADDR_W'(a);
      wr_data <= draw_value((a >= A_LUT && a < 512) ? A_LUT : a & 'hFFC);
    end else begin
      wr_addr <= ADDR_W'($urandom);
      wr_data <= $urandom;
    end
    rd_en   <= 1'($urandom);
    rd_addr <= ADDR_W'(($urandom_range(9) < 7) ? addrs[$urandom_range(addrs.size() - 1)] | $urandom_range(3)
                       : ($urandom_range(1) ? A_LUT + $urandom_range(255) : $urandom_range(4095)));
    // events (call events only while the model's call runs in the coming cycle)
    call_end <= m_busy && ($urandom_range(999) < (long_call ? 2 : pend));
    cw_done  <= m_busy && ($urandom_range(99) < (long_call ? 90 : pcw));
    st_iters <= ($urandom_range(3) == 0) ? 6'd63 : 6'($urandom_range(1, 63));
    st_ok    <= 1'($urandom);
    st_sat   <= 1'($urandom);
    st_nunsat <= ($urandom_range(3) == 0) ? 11'd1024 : 11'($urandom);
    begin
      int u = $urandom_range(99);
      st_hchg <= (u < (long_call ? 90 : 10)) ? 24'hFF_FFFF : (u < 30) ? 24'(l_hth) : (u < 40) ? 24'(l_hth - 1) :
                 24'($urandom);
    end
    rd_resp   <= ($urandom_range(99) < 3);
    wr_resp   <= ($urandom_range(99) < 3);
    llr_range <= ($urandom_range(99) < 3);
    rd_stall  <= 1'($urandom);
    wr_stall  <= 1'($urandom);
  endtask

  // ---------------------------------------------------------------------------------------------
  // compare (negedge) and model step
  // ---------------------------------------------------------------------------------------------
  task automatic check_and_step();
    int a_w = int'(wr_addr), a_r = int'(rd_addr), wreg = (a_w < 256) ? (a_w & 'hFC) : -1;
    bit lut_wr = wr_en && a_w >= 256 && a_w < 512;
    bit ctrl_wr = wr_en && wreg == A_CTRL, start_req = ctrl_wr && wr_data[0];
    bit idle = (!m_chk && !m_busy) || call_end, op_ok = wr_data[7:4] == 1, acc = start_req && idle && op_ok;
    bit verdict = m_chk && m_ccnt == 1, e_start = 0;
    bit [1:0] vd;
    bit [7:0] eset = 0;
    int cause = 0;
    logic [31:0] exp_rd = m_read(a_r);

    // ---- comparisons (state before this cycle's write)
    if (rd_data === exp_rd) c_rd.pass();
    else c_rd.fail($sformatf("cycle %0d addr 0x%0h: rd_data 0x%08h, model 0x%08h", cyc, a_r, rd_data, exp_rd));
    if (verdict) begin
      vd = m_verdict(cause);
      e_start = vd == 2'b00;
    end
    begin
      automatic bit lok = 1;
      for (int i = 0; i < 64; i++) if (int'($signed(lut_o[i*W_CH +: W_CH])) != m_lut[i]) lok = 0;
      if (lok) c_lut.pass();
      else c_lut.fail($sformatf("cycle %0d: lut_o differs from the model table", cyc));
    end
    if (start_o === e_start && busy_o === m_busy && dsticky_o === m_done) c_ctl.pass();
    else c_ctl.fail($sformatf("cycle %0d: start %b busy %b done_sticky %b, model %b %b %b", cyc, start_o, busy_o,
                              dsticky_o, e_start, m_busy, m_done));
    if (l_valid && (m_chk || m_busy)) begin
      bit ok = op_in === 32'(l_in) && op_out === 32'(l_out) && op_stat === 32'(l_stat) && op_ncw === 16'(l_ncw) &&
               op_itmax === 6'(l_itmax) && op_et === 2'(l_flags) && op_oe === l_flags[2] && op_se === l_flags[3] &&
               op_oi === l_flags[4] && op_fmt === l_flags[6:5];
      // op_in_bytes_o is used by the top only for a started call (legal NCW: the product is exact in 32 bits)
      if (m_busy) ok &= (op_inb === 32'(m_nb(l_flags) * l_ncw));
      if (ok) c_op.pass();
      else c_op.fail($sformatf("cycle %0d: op in %h out %h stat %h ncw %0d itmax %0d et %0d oe %b se %b oi %b fmt %0d inb %0d, model %h %h %h %0d %0d %0d %b %b %b %0d %0d",
                               cyc, op_in, op_out, op_stat, op_ncw, op_itmax, op_et, op_oe, op_se, op_oi, op_fmt, op_inb,
                               l_in, l_out, l_stat, l_ncw, l_itmax, l_flags[1:0], l_flags[2], l_flags[3], l_flags[4],
                               l_flags[6:5], m_nb(l_flags) * l_ncw));
    end

    // ---- coverage of this cycle
    if (acc) hit("accepted");
    if (start_req && !idle) begin hit(m_chk ? "start_busy_check" : "start_busy_call"); if (!op_ok) hit("start_busy_badop"); end
    if (start_req && idle && !op_ok) hit("bad_op_idle");
    if (ctrl_wr && m_busy && call_end) hit(wr_data[0] ? "ctrl_end_start1" : "ctrl_end_start0");
    if (verdict) begin
      if (e_start) hit("start");
      if (vd[0]) hit("bad_desc");
      if (vd[1]) hit("misalign");
      if (cause == 1)  hit("bd_ncw_only");
      if (cause == 2)  hit("bd_itmax_only");
      if (cause == 4)  hit("bd_et3_only");
      if ((cause & 'h1003F) == 8)  hit($sformatf("bd_in_only_f%0d", l_flags[6:5]));
      if (cause == 'h10000) hit("bd_fmt3_only");
      if ((cause & 'h1003F) == 16) hit(l_flags[4] ? "bd_out_info_only" : "bd_out_only");
      if ((cause & 'h1003F) == 32) hit("bd_stat_only");
      if (cause & 64)  hit("mis_in");
      if (cause & 128) hit("mis_out");
      if (cause & 256) hit("mis_stat");
      if (e_start && (cause & 1024)) hit("out_ovf_off");
      if (e_start && (cause & 2048)) hit("stat_ovf_off");
      if (e_start && (cause & 4096)) hit($sformatf("edge_in_f%0d", l_flags[6:5]));
      if (e_start) hit($sformatf("start_f%0d", l_flags[6:5]));
      if (e_start && (cause & 8192)) hit("edge_out");
      if (e_start && (cause & 16384)) hit("edge_out_info");
      if (e_start && (cause & 32768)) hit("edge_stat");
      if (l_ncw == 65535 && e_start) hit("ncw_65535");
      if (l_itmax == 63 && e_start) hit("itmax_63");
    end
    if (wr_en && wreg == A_ERR) begin
      bit [7:0] clr = wr_data[7:0];
      // set of the same bit in this cycle is computed below
      if (clr != 0) hit("w1c");
    end

    // ---- model step (posedge)
    eset[0] = start_req && !idle;
    eset[1] = start_req && !op_ok;
    if (verdict) begin eset[2] = vd[0]; eset[3] = vd[1]; end
    eset[4] = rd_resp; eset[5] = wr_resp; eset[6] = llr_range;
    // LLR table write (state before the write was compared above)
    if (lut_wr) begin
      automatic int x = int'($signed(wr_data[7:0]));
      automatic bit oor = x > LCH || x < -LCH;
      if (idle) begin
        m_lut[(a_w >> 2) & 63] = oor ? (x > 0 ? LCH : -LCH) : x;
        if (oor) begin eset[6] = 1; hit("lut_oor"); end
        hit(m_busy ? "lut_wr_end" : "lut_wr_idle");
      end else begin
        eset[7] = 1;
        hit(m_chk ? "lut_wr_check" : "lut_wr_busy");
      end
    end
    if (wr_en && wreg == A_ERR) for (int b = 0; b < 8; b++) if (wr_data[b] && eset[b] && m_err[b]) hit($sformatf("w1c_vs_set_%0d", b));
    for (int b = 0; b < 8; b++) if (eset[b]) hit($sformatf("err_%0d", b));
    m_err = (m_err & ~((wr_en && wreg == A_ERR) ? wr_data[7:0] : 8'd0)) | eset;

    if (cw_done) begin
      m_lst0 = {5'd0, st_nunsat, 8'd0, st_sat, st_ok, st_iters};
      m_lst1 = {8'd0, st_hchg};
      m_sumit += st_iters;
      m_nfail += !st_ok;
      if (st_iters > m_maxit) m_maxit = st_iters;
      m_ndone++;
      if (st_ok && st_hchg >= l_hth) begin m_nsusp++; hit("nsusp"); end
      if (!st_ok) hit("nfail");
      m_sumh += st_hchg;
      if (m_sumh > 64'hFFFF_FFFF) begin m_sumh = 64'hFFFF_FFFF; hit("sumh_sat"); end
    end
    if (m_chk || m_busy) begin
      m_cyc++;
      if (rd_stall) m_rdst = (m_rdst + 1) & 64'hFFFF_FFFF;
      if (wr_stall) m_wrst = (m_wrst + 1) & 64'hFFFF_FFFF;
    end
    if (call_end) m_ops = (m_ops + 1) & 64'hFFFF_FFFF;
    if (ctrl_wr && idle && !(wr_data[0] && !op_ok)) m_done = 0;
    else if (call_end) m_done = 1;
    if (e_start) begin m_busy = 1; long_call = ($urandom_range(99) < 20); end
    else if (call_end) m_busy = 0;
    if (acc) begin
      m_chk = 1; m_ccnt = C_CHK;
      l_in = m_in; l_out = m_out; l_stat = m_stat; l_ncw = m_ncw; l_itmax = m_itmax; l_hth = m_hth; l_flags = m_flags;
      l_valid = 1;
      m_cyc = 0; m_rdst = 0; m_wrst = 0;
      m_lst0 = 0; m_lst1 = 0; m_sumit = 0; m_nfail = 0; m_maxit = 0; m_ndone = 0; m_nsusp = 0; m_sumh = 0;
    end else if (m_chk) begin
      m_ccnt--;
      if (verdict) m_chk = 0;
    end
    if (wr_en && wreg >= 0)
      case (wreg)
        A_IN:    m_in = wr_data;
        A_OUT:   m_out = wr_data;
        A_STAT:  m_stat = wr_data;
        A_NCW:   m_ncw = wr_data;
        A_ITMAX: m_itmax = wr_data;
        A_FLAGS: m_flags = wr_data[6:0];
        A_HTH:   m_hth = wr_data;
        default: ;
      endcase
    if (m_chk && wr_en && wreg >= A_IN && wreg <= A_HTH) hit("desc_write_in_check");
  endtask

  initial begin
    automatic string req[] = '{"accepted", "start", "bad_desc", "misalign", "bd_ncw_only", "bd_itmax_only", "bd_et3_only",
                     "bd_in_only_f0", "bd_in_only_f1", "bd_in_only_f2", "bd_fmt3_only", "bd_out_only", "bd_out_info_only", "bd_stat_only", "mis_in", "mis_out", "mis_stat",
                     "out_ovf_off", "stat_ovf_off", "edge_in_f0", "edge_in_f1", "edge_in_f2", "edge_out", "edge_out_info", "edge_stat", "ncw_65535",
                     "itmax_63", "start_busy_check", "start_busy_call", "start_busy_badop", "bad_op_idle",
                     "ctrl_end_start0", "ctrl_end_start1", "w1c", "nsusp", "nfail", "sumh_sat", "desc_write_in_check",
                     "cycles_hi", "stall_wrap", "err_0", "err_1", "err_2", "err_3", "err_4", "err_5", "err_6", "err_7",
                     "start_f0", "start_f1", "start_f2", "lut_oor", "lut_wr_idle", "lut_wr_end", "lut_wr_check",
                     "lut_wr_busy"};
    seed = tb_seed_from_plusarg();
    void'($value$plusargs("N_CYC=%d", n_cyc));
    void'($value$plusargs("PEND=%d", pend));
    void'($value$plusargs("PCW=%d", pcw));
    void'($value$plusargs("PWR=%d", pwr));
    void'($value$plusargs("PCTRL=%d", pctrl));
    void'($value$plusargs("PLUT=%d", plut));
    $display("tb_ldpc_dec_csr: code %s N %0d K %0d OS %0d/%0d P %0d C_CHK %0d seed %0d cycles %0d pend %0d pcw %0d pwr %0d pctrl %0d",
             CODE_NAME, N, K, OS_F, OS_I, P, C_CHK, seed, n_cyc, pend, pcw, pwr, pctrl);
    m_reset();
    repeat (3) @(posedge clk);
    #2 rst_n = 1'b0;
    repeat (2) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;
    // reset values: every address once (read strobe idle), LLR table included
    for (int i = 0; i < 64; i++) addrs = {addrs, A_LUT + 4 * i};
    foreach (addrs[i]) begin
      @(posedge clk) rd_addr <= ADDR_W'(addrs[i]);
      @(negedge clk);
      if (rd_data === m_read(addrs[i])) c_rd.pass();
      else c_rd.fail($sformatf("reset value of 0x%0h: 0x%08h, model 0x%08h", addrs[i], rd_data, m_read(addrs[i])));
    end
    // also SUM_HCHG saturation needs large sums: bias by long calls (PEND small) in the cfg
    repeat (n_cyc) begin
      @(posedge clk);
      drive();
      @(negedge clk);
      // once, in the second half during a call: preset CYCLES / RD_STALL / WR_STALL just below 2^32 in the DUT and
      // the model (force + release of the counter registers), so that CYCLES_HI and the 32-bit wrap are exercised
      if (!wrapped && m_busy && cyc > n_cyc / 2) begin
        force dut.cyc_q = 64'h0000_0000_FFFF_FFFE;
        force dut.rdst_q = 32'hFFFF_FFFE;
        force dut.wrst_q = 32'hFFFF_FFFC;
        #1;
        release dut.cyc_q;
        release dut.rdst_q;
        release dut.wrst_q;
        m_cyc = 64'h0000_0000_FFFF_FFFE; m_rdst = 32'hFFFF_FFFE; m_wrst = 32'hFFFF_FFFC;
        wrapped = 1;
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
    void'(tb_final_report('{c_rd, c_ctl, c_op, c_lut, c_cov}));
    $finish;
  end
endmodule
