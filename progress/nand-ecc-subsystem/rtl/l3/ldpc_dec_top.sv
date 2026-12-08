// ldpc_dec_top: IP1 LDPC decoder top (L3), docs/spec/hierarchy.md 1, 3.5; register map and call rules
// ip1_arch.md 8.1, 8.2; DDR formats 8.3; errors 8.4.
//
// One call (descriptor IN_ADDR, OUT_ADDR, STAT_ADDR, NCW, ITER_MAX, FLAGS) decodes NCW codewords from DDR: codeword
// k = N_B bytes at IN_ADDR + N_B k in the input format FLAGS.fmt (0: N int8 LLRs, N_B = N; 1 / 2: read / grid
// region indices, 16 / 10 per beat, mapped by the LLR table, N4-11, ip2_arch.md 2), hard image (out_en) at
// OUT_ADDR + OS k, status record (stat_en) at STAT_ADDR + 8 k, per-call statistics in the result registers.
//
// Structure (this module is instances, wiring and the call control only):
//   axil_slave + ldpc_dec_csr   AXI4-Lite registers, descriptor check, done_sticky, ERR, counters, results
//   axi_rd_eng                  one read command per call: (IN_ADDR, N_B * NCW bytes), product from the CSR
//   llr_gen                     DDR beats of the call's format -> int8 lane beats (LPB lanes): unpack, LLR table
//                               (CSR lut_o), gearbox (N4-11). fmt = latched FLAGS.fmt
//   llr_load                    lane beats -> saturated LLR buffer words of the core, half credit (rdy / rel)
//   ldpc_dec_core               decoder; run_i = call running, iter_max / et_mode = latched descriptor
//   sat FIFO (sync_fifo, W 1)   llr_load sat_cw_o pushed with rdy_o (codeword load order), popped with the core's
//                               cw_done_o (same order): st_sat of out_pack and of the CSR results
//   out_pack                    hard half -> image + status beats, write commands, hd_free credit
//   axi_wr_eng                  write commands and data of out_pack
// Call control of this level:
//   start (CSR start_o, cycle v): out_pack start_i (address pointers), the read command is presented from v + 1
//   until accepted; the counters of done codewords and loaded halves are cleared.
//   end e: the cycle of the NCW-th out_pack done_o (a codeword is done with the B handshake of its last write
//   command; with out_en = stat_en = 0 when its half is released), so the core has decided all NCW codewords
//   and every enabled output has its last B response. CYCLES = e - s (CSR).
//   RD_STALL event: core in_wait_o (it could start a codeword but has no loaded LLR half) while fewer than NCW
//   halves of the call have been loaded (after the last codeword started the core waits for nothing).
//   WR_STALL event: core hd_wait_o. RD_RESP / WR_RESP events: every R beat / B response on the AXI ports with
//   RRESP[1] / BRESP[1] (the data is used as returned, the call goes on). LLR_RANGE: llr_load range_ev_o.
//   irq_o = done_sticky.
// sat FIFO depth SATF_D (default 4): an entry lives from the codeword's rdy_o to its cw_done_o. llr_load holds at
// most 2 loaded halves not released by the core (credit), and a released codeword k + 1 implies the core has
// finished codeword k's reads; the release of k + 1 comes after k's cw_done_o (k + 1's iteration-1 writes wait
// for k's final decision, and its later units' last reads wait for those writes), so at most 3 entries
// (k, k + 1, k + 2) [derived from the dec_ctrl rules R4 / R5 and llr_load's credit]. sync_fifo does not take a
// push when full even with a pop in the same cycle, so one entry of margin: 4. The TB reports the largest level;
// TOP_SATF fires on an overflow or an underflow.
// Engine limits: cfg_burst_i / cfg_outs_i = 0 (MAX_BURST / OUTS). The descriptor check makes every engine command
// legal (TOP_ENGCMD otherwise).
// Reset: control registers here (command valid, counters) only.
module ldpc_dec_top
  import ldpc_code_pkg::*;
#(
  parameter  int FCLK_MHZ  = 100,
  parameter  int P         = ldpc_code_pkg::Z,   // core lanes (power of two dividing Z)
  parameter  int SH_PIPE   = ldpc_pkg::SH_PIPE,
  parameter  int QD        = ldpc_pkg::QD,
  parameter  int ET_LAT    = ldpc_pkg::ET_LAT,
  parameter  int ADDR_W    = 12,                 // AXI4-Lite address width
  parameter  int IDW       = 6,                  // AXI ID width (HP port 6; IDs are always 0)
  parameter  int MAX_BURST = 16,
  parameter  int OUTS      = 4,
  parameter  int RD_FIFO   = MAX_BURST * OUTS,
  parameter  int WR_FIFO   = 2 * MAX_BURST,
  parameter  int SATF_D    = 4,                  // sat bit FIFO depth (>= 3, header)
  localparam int AW        = 32
) (
  input  logic              clk,
  input  logic              rst_n,
  // AXI4-Lite slave (CSR)
  input  logic [ADDR_W-1:0] s_axi_awaddr_i,
  input  logic [2:0]        s_axi_awprot_i,
  input  logic              s_axi_awvalid_i,
  output logic              s_axi_awready_o,
  input  logic [31:0]       s_axi_wdata_i,
  input  logic [3:0]        s_axi_wstrb_i,
  input  logic              s_axi_wvalid_i,
  output logic              s_axi_wready_o,
  output logic [1:0]        s_axi_bresp_o,
  output logic              s_axi_bvalid_o,
  input  logic              s_axi_bready_i,
  input  logic [ADDR_W-1:0] s_axi_araddr_i,
  input  logic [2:0]        s_axi_arprot_i,
  input  logic              s_axi_arvalid_i,
  output logic              s_axi_arready_o,
  output logic [31:0]       s_axi_rdata_o,
  output logic [1:0]        s_axi_rresp_o,
  output logic              s_axi_rvalid_o,
  input  logic              s_axi_rready_i,
  // AXI4 master (64 bit, one HP port): read
  output logic [IDW-1:0]    m_axi_arid_o,
  output logic [AW-1:0]     m_axi_araddr_o,
  output logic [7:0]        m_axi_arlen_o,
  output logic [2:0]        m_axi_arsize_o,
  output logic [1:0]        m_axi_arburst_o,
  output logic              m_axi_arlock_o,
  output logic [3:0]        m_axi_arcache_o,
  output logic [2:0]        m_axi_arprot_o,
  output logic [3:0]        m_axi_arqos_o,
  output logic              m_axi_arvalid_o,
  input  logic              m_axi_arready_i,
  input  logic [IDW-1:0]    m_axi_rid_i,
  input  logic [63:0]       m_axi_rdata_i,
  input  logic [1:0]        m_axi_rresp_i,
  input  logic              m_axi_rlast_i,
  input  logic              m_axi_rvalid_i,
  output logic              m_axi_rready_o,
  // AXI4 master: write
  output logic [IDW-1:0]    m_axi_awid_o,
  output logic [AW-1:0]     m_axi_awaddr_o,
  output logic [7:0]        m_axi_awlen_o,
  output logic [2:0]        m_axi_awsize_o,
  output logic [1:0]        m_axi_awburst_o,
  output logic              m_axi_awlock_o,
  output logic [3:0]        m_axi_awcache_o,
  output logic [2:0]        m_axi_awprot_o,
  output logic [3:0]        m_axi_awqos_o,
  output logic              m_axi_awvalid_o,
  input  logic              m_axi_awready_i,
  output logic [63:0]       m_axi_wdata_o,
  output logic [7:0]        m_axi_wstrb_o,
  output logic              m_axi_wlast_o,
  output logic              m_axi_wvalid_o,
  input  logic              m_axi_wready_i,
  input  logic [IDW-1:0]    m_axi_bid_i,
  input  logic [1:0]        m_axi_bresp_i,
  input  logic              m_axi_bvalid_i,
  output logic              m_axi_bready_o,
  // interrupt (level)
  output logic              irq_o
);
  localparam int D        = (P > 0 && Z % P == 0) ? Z / P : 1;
  localparam int HAW      = $clog2(2 * NB * D);
  localparam int CW       = (NB > 1) ? $clog2(NB) : 1;
  localparam int ITER_W   = ldpc_pkg::ITER_W;
  localparam int NUNSAT_W = ldpc_pkg::NUNSAT_W;
  localparam int HCHG_W   = ldpc_pkg::HCHG_W;
  localparam int W_CH     = ldpc_pkg::W_CH;
  localparam int LPB      = (Z % 16 == 0) ? 16 : 8;   // llr_gen -> llr_load lanes per beat (ip2_arch.md 4.3)

  if (SATF_D < 3) $error("ldpc_dec_top: SATF_D=%0d must be >= 3", SATF_D);

  // ================================================================================================
  // registers
  // ================================================================================================
  logic              reg_we, reg_re;
  logic [ADDR_W-1:0] reg_wa, reg_ra;
  logic [31:0]       reg_wd, reg_rd;

  axil_slave #(.ADDR_W(ADDR_W), .DATA_W(32)) u_axil (
    .clk, .rst_n,
    .s_axi_awaddr_i, .s_axi_awprot_i, .s_axi_awvalid_i, .s_axi_awready_o,
    .s_axi_wdata_i, .s_axi_wstrb_i, .s_axi_wvalid_i, .s_axi_wready_o,
    .s_axi_bresp_o, .s_axi_bvalid_o, .s_axi_bready_i,
    .s_axi_araddr_i, .s_axi_arprot_i, .s_axi_arvalid_i, .s_axi_arready_o,
    .s_axi_rdata_o, .s_axi_rresp_o, .s_axi_rvalid_o, .s_axi_rready_i,
    .wr_en_o (reg_we), .wr_addr_o (reg_wa), .wr_data_o (reg_wd),
    .rd_en_o (reg_re), .rd_addr_o (reg_ra), .rd_data_i (reg_rd));

  logic                start, busy, call_end, done_sticky;
  logic [31:0]         op_in, op_out, op_stat, op_in_bytes;
  logic [15:0]         op_ncw;
  logic [ITER_W-1:0]   op_itmax;
  logic [1:0]          op_et;
  logic                op_out_en, op_stat_en, op_out_info;
  logic [1:0]          op_fmt;
  logic [64*W_CH-1:0]  lut;
  logic                cw_done, st_ok, st_half, st_sat;
  logic [ITER_W-1:0]   st_iters;
  logic [NUNSAT_W-1:0] st_nunsat;
  logic [HCHG_W-1:0]   st_hchg;
  logic                rd_resp_ev, wr_resp_ev, range_ev, rd_stall_ev, wr_stall_ev;

  ldpc_dec_csr #(.ADDR_W(ADDR_W), .FCLK_MHZ(FCLK_MHZ), .C_CHK(2), .P(P)) u_csr (
    .clk, .rst_n,
    .wr_en_i (reg_we), .wr_addr_i (reg_wa), .wr_data_i (reg_wd),
    .rd_en_i (reg_re), .rd_addr_i (reg_ra), .rd_data_o (reg_rd),
    .start_o (start), .busy_o (busy), .done_sticky_o (done_sticky), .call_end_i (call_end),
    .op_in_addr_o (op_in), .op_out_addr_o (op_out), .op_stat_addr_o (op_stat), .op_ncw_o (op_ncw),
    .op_iter_max_o (op_itmax), .op_et_o (op_et), .op_out_en_o (op_out_en), .op_stat_en_o (op_stat_en),
    .op_out_info_o (op_out_info), .op_fmt_o (op_fmt), .op_in_bytes_o (op_in_bytes), .lut_o (lut),
    .cw_done_i (cw_done), .st_iters_i (st_iters), .st_ok_i (st_ok), .st_nunsat_i (st_nunsat),
    .st_hchg_i (st_hchg), .st_sat_i (st_sat),
    .rd_resp_ev_i (rd_resp_ev), .wr_resp_ev_i (wr_resp_ev), .llr_range_ev_i (range_ev),
    .rd_stall_ev_i (rd_stall_ev), .wr_stall_ev_i (wr_stall_ev));

  assign irq_o = done_sticky;

  // ================================================================================================
  // call control: read command, codeword / half counters, end
  // ================================================================================================
  logic        rcmd_q, rcmd_ready, op_done, ll_rdy;
  logic [15:0] ndone_q, nrdy_q;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rcmd_q  <= 1'b0;
      ndone_q <= '0;
      nrdy_q  <= '0;
    end else begin
      if (start) rcmd_q <= 1'b1;
      else if (rcmd_ready) rcmd_q <= 1'b0;
      if (start) begin
        ndone_q <= '0;
        nrdy_q  <= '0;
      end else begin
        if (op_done) ndone_q <= ndone_q + 16'd1;
        if (ll_rdy)  nrdy_q  <= nrdy_q + 16'd1;
      end
    end

  logic core_in_wait, core_hd_wait;
  assign call_end    = busy && op_done && (ndone_q + 16'd1 == op_ncw);
  assign rd_stall_ev = core_in_wait && (nrdy_q < op_ncw);
  assign wr_stall_ev = core_hd_wait;
  assign rd_resp_ev  = m_axi_rvalid_i && m_axi_rready_o && m_axi_rresp_i[1];
  assign wr_resp_ev  = m_axi_bvalid_i && m_axi_bready_o && m_axi_bresp_i[1];

  // ================================================================================================
  // read path: axi_rd_eng -> llr_gen -> llr_load -> core LLR buffer
  // ================================================================================================
  logic        rd_valid, rd_ready, rd_ecmd;
  logic [63:0] rd_data;

  axi_rd_eng #(.DW(64), .AW(AW), .IDW(IDW), .LEN_W(32), .MAX_BURST(MAX_BURST), .OUTS(OUTS),
               .FIFO_DEPTH(RD_FIFO)) u_rd (
    .clk, .rst_n, .cfg_burst_i (9'd0), .cfg_outs_i (7'd0),
    .cmd_valid_i (rcmd_q), .cmd_ready_o (rcmd_ready), .cmd_addr_i (op_in), .cmd_bytes_i (op_in_bytes),
    .d_valid_o (rd_valid), .d_ready_i (rd_ready), .d_data_o (rd_data), .d_last_o (),
    .busy_o (), .done_o (), .stall_o (), .err_resp_o (), .err_cmd_o (rd_ecmd), .err_clr_i (start),
    .m_axi_arid_o, .m_axi_araddr_o, .m_axi_arlen_o, .m_axi_arsize_o, .m_axi_arburst_o, .m_axi_arlock_o,
    .m_axi_arcache_o, .m_axi_arprot_o, .m_axi_arqos_o, .m_axi_arvalid_o, .m_axi_arready_i,
    .m_axi_rid_i, .m_axi_rdata_i, .m_axi_rresp_i, .m_axi_rlast_i, .m_axi_rvalid_i, .m_axi_rready_o);

  logic                llr_we, llr_rel, ll_sat;
  logic [HAW-1:0]      llr_waddr;
  logic [P*W_CH-1:0]   llr_wdata;

  logic             lg_valid, lg_ready;
  logic [LPB*8-1:0] lg_data;

  llr_gen #(.Z(Z), .NB(NB), .W_CH(W_CH), .LPB(LPB)) u_lg (
    .clk, .rst_n, .fmt_i (op_fmt), .lut_i (lut),
    .in_valid_i (rd_valid), .in_ready_o (rd_ready), .in_data_i (rd_data),
    .out_valid_o (lg_valid), .out_ready_i (lg_ready), .out_data_o (lg_data));

  llr_load #(.P(P), .Z(Z), .NB(NB), .W_CH(W_CH), .LPB(LPB)) u_ld (
    .clk, .rst_n,
    .in_valid_i (lg_valid), .in_ready_o (lg_ready), .in_data_i (lg_data),
    .rel_i (llr_rel), .llr_we_o (llr_we), .llr_waddr_o (llr_waddr), .llr_wdata_o (llr_wdata),
    .rdy_o (ll_rdy), .sat_cw_o (ll_sat), .range_ev_o (range_ev));

  // sat bit FIFO: codeword load order = codeword finish order
  logic satf_in_ready, satf_valid;
  sync_fifo #(.W(1), .DEPTH(SATF_D)) u_satf (
    .clk, .rst_n,
    .in_valid_i (ll_rdy), .in_ready_o (satf_in_ready), .in_data_i (ll_sat),
    .out_valid_o (satf_valid), .out_ready_i (cw_done), .out_data_o (st_sat), .level_o ());

  // ================================================================================================
  // decoder core
  // ================================================================================================
  logic           hd_re, hd_free;
  logic [HAW-1:0] hd_raddr;
  logic [P-1:0]   hd_rdata;
  logic [CW-1:0]  un_a;
  logic [LZ-1:0]  un_sh;

  ldpc_dec_core #(.P(P), .QD(QD), .SH_PIPE(SH_PIPE), .ET_LAT(ET_LAT)) u_core (
    .clk, .rst_n,
    .run_i (busy), .iter_max_i (op_itmax), .et_mode_i (op_et),
    .llr_we_i (llr_we), .llr_waddr_i (llr_waddr), .llr_wdata_i (llr_wdata), .llr_rdy_i (ll_rdy),
    .llr_rel_o (llr_rel),
    .hd_re_i (hd_re), .hd_raddr_i (hd_raddr), .hd_rdata_o (hd_rdata), .hd_free_i (hd_free),
    .un_a_i (un_a), .un_sh_o (un_sh),
    .cw_done_o (cw_done), .st_iters_o (st_iters), .st_ok_o (st_ok), .st_nunsat_o (st_nunsat),
    .st_hchg_o (st_hchg), .st_half_o (st_half),
    .busy_o (), .in_wait_o (core_in_wait), .hd_wait_o (core_hd_wait));

  // ================================================================================================
  // write path: out_pack -> axi_wr_eng
  // ================================================================================================
  logic           wc_valid, wc_ready, wd_valid, wd_ready, wr_done, wr_ecmd;
  logic [AW-1:0]  wc_addr;
  logic [31:0]    wc_bytes;
  logic [63:0]    wd_data;

  out_pack #(.P(P), .Z(Z), .NB(NB), .MB(MB), .AW(AW), .LEN_W(32)) u_op (
    .clk, .rst_n,
    .start_i (start), .out_addr_i (op_out), .stat_addr_i (op_stat), .out_en_i (op_out_en),
    .stat_en_i (op_stat_en), .out_info_i (op_out_info),
    .cw_done_i (cw_done), .st_half_i (st_half), .st_iters_i (st_iters), .st_ok_i (st_ok),
    .st_nunsat_i (st_nunsat), .st_hchg_i (st_hchg), .st_sat_i (st_sat),
    .hd_re_o (hd_re), .hd_raddr_o (hd_raddr), .hd_rdata_i (hd_rdata), .un_a_o (un_a), .un_sh_i (un_sh),
    .hd_free_o (hd_free),
    .cmd_valid_o (wc_valid), .cmd_ready_i (wc_ready), .cmd_addr_o (wc_addr), .cmd_bytes_o (wc_bytes),
    .wd_valid_o (wd_valid), .wd_ready_i (wd_ready), .wd_data_o (wd_data), .wr_done_i (wr_done),
    .done_o (op_done));

  axi_wr_eng #(.DW(64), .AW(AW), .IDW(IDW), .LEN_W(32), .MAX_BURST(MAX_BURST), .OUTS(OUTS),
               .FIFO_DEPTH(WR_FIFO)) u_wr (
    .clk, .rst_n, .cfg_burst_i (9'd0), .cfg_outs_i (7'd0),
    .cmd_valid_i (wc_valid), .cmd_ready_o (wc_ready), .cmd_addr_i (wc_addr), .cmd_bytes_i (wc_bytes),
    .in_valid_i (wd_valid), .in_ready_o (wd_ready), .in_data_i (wd_data),
    .busy_o (), .done_o (wr_done), .stall_o (), .err_resp_o (), .err_cmd_o (wr_ecmd), .err_clr_i (start),
    .m_axi_awid_o, .m_axi_awaddr_o, .m_axi_awlen_o, .m_axi_awsize_o, .m_axi_awburst_o, .m_axi_awlock_o,
    .m_axi_awcache_o, .m_axi_awprot_o, .m_axi_awqos_o, .m_axi_awvalid_o, .m_axi_awready_i,
    .m_axi_wdata_o, .m_axi_wstrb_o, .m_axi_wlast_o, .m_axi_wvalid_o, .m_axi_wready_i,
    .m_axi_bid_i, .m_axi_bresp_i, .m_axi_bvalid_i, .m_axi_bready_o);

`ifndef SYNTHESIS
  always @(posedge clk)
    if (rst_n === 1'b1) begin
      if (rd_ecmd === 1'b1 || wr_ecmd === 1'b1)
        $error("TOP_ENGCMD ldpc_dec_top %m: an engine rejected a command (rd %b wr %b)", rd_ecmd, wr_ecmd);
      if (ll_rdy === 1'b1 && satf_in_ready !== 1'b1)
        $error("TOP_SATF ldpc_dec_top %m: sat FIFO overflow");
      if (cw_done === 1'b1 && satf_valid !== 1'b1)
        $error("TOP_SATF ldpc_dec_top %m: cw_done with an empty sat FIFO");
      if (op_done === 1'b1 && busy !== 1'b1)
        $error("TOP_DONE ldpc_dec_top %m: out_pack done while no call runs");
    end
`endif

endmodule
