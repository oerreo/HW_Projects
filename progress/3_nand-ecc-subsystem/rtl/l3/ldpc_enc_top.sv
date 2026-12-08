// ldpc_enc_top: IP3 LDPC encoder top, DDR batch (L3), docs/spec/ip3_arch.md 5 (register map, call rules, DDR
// formats, errors). Same frame as the IP1 top ldpc_dec_top (ip1_arch.md 8).
//
// One call (descriptor IN_ADDR, OUT_ADDR, NCW) encodes NCW codewords: information bits of codeword k at
// IN_ADDR + IS k (IS = K / 8 bytes), codeword image at OUT_ADDR + OS k (OB = N / 8 bytes, stride OS = OB rounded up
// to a multiple of 8); bit j = byte j / 8 bit j % 8 in both images.
//
// Structure (instances, wiring and the call control only):
//   axil_slave + ldpc_enc_csr   AXI4-Lite registers, descriptor check, done_sticky, ERR, counters
//   axi_rd_eng                  one read command per call: (IN_ADDR, IS * NCW bytes), product from the CSR
//   ldpc_enc_core               information beats -> codeword beats (valid/ready both sides)
//   axi_wr_eng                  one write command per codeword (OUT_ADDR + OS k, OB bytes), data = core beats
// Call control of this level:
//   start (CSR start_o, cycle v): the read command and the first write command are presented from v + 1; write
//   commands follow each other as the engine takes them (it takes the next one when the previous one's bursts are
//   all issued), the address pointer advances by OS.
//   end e: the cycle of the NCW-th write engine done_o (B handshake of a codeword's last burst). CYCLES = e - s.
//   NCW_DONE event: every write engine done_o.
//   RD_STALL event: the core can take an information beat (in_ready) but the read engine has none, while fewer than
//   IS * NCW / 8 beats of the call have been taken. WR_STALL event: write engine stall_o (a core beat waits).
//   RD_RESP / WR_RESP events: every R beat / B response with RRESP[1] / BRESP[1] (data used as returned).
//   irq_o = done_sticky.
// Engine limits: cfg_burst_i / cfg_outs_i = 0 (MAX_BURST / OUTS). The descriptor check makes every engine command
// legal (TOP_ENGCMD otherwise).
// Reset: control registers here (command valid, counters) only; the write address pointer is datapath (loaded at
// start).
// Simulation-only checks (tag first): TOP_ENGCMD an engine rejected a command, TOP_DONE a write done while no call
// runs, TOP_LAST a codeword beat marked last by the core is not the last beat of a write command.
module ldpc_enc_top
  import ldpc_code_pkg::*;
#(
  parameter  int FCLK_MHZ  = 100,
  parameter  int ADDR_W    = 12,                 // AXI4-Lite address width
  parameter  int IDW       = 6,                  // AXI ID width (HP port 6; IDs are always 0)
  parameter  int MAX_BURST = 16,
  parameter  int OUTS      = 4,
  parameter  int RD_FIFO   = MAX_BURST * OUTS,
  parameter  int WR_FIFO   = 2 * MAX_BURST,
  parameter  int OFD       = 2,                  // core output FIFO entries
  parameter  int RG        = (ldpc_code_pkg::Z >= 128 && ldpc_code_pkg::MB % (ldpc_code_pkg::Z / 64) == 0)
                             ? ldpc_code_pkg::Z / 64 : 1,   // core enc_acc row groups (ldpc_enc_core)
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
  localparam int OB = N / 8;                     // codeword image bytes
  localparam int OS = (OB + 7) / 8 * 8;          // output stride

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

  logic        start, busy, call_end, done_sticky, wr_done;
  logic [31:0] op_in, op_out, op_in_bytes;
  logic [15:0] op_ncw;
  logic        rd_resp_ev, wr_resp_ev, rd_stall_ev, wr_stall_ev;

  ldpc_enc_csr #(.ADDR_W(ADDR_W), .FCLK_MHZ(FCLK_MHZ), .C_CHK(2)) u_csr (
    .clk, .rst_n,
    .wr_en_i (reg_we), .wr_addr_i (reg_wa), .wr_data_i (reg_wd),
    .rd_en_i (reg_re), .rd_addr_i (reg_ra), .rd_data_o (reg_rd),
    .start_o (start), .busy_o (busy), .done_sticky_o (done_sticky), .call_end_i (call_end),
    .op_in_addr_o (op_in), .op_out_addr_o (op_out), .op_ncw_o (op_ncw), .op_in_bytes_o (op_in_bytes),
    .cw_done_i (wr_done), .rd_resp_ev_i (rd_resp_ev), .wr_resp_ev_i (wr_resp_ev),
    .rd_stall_ev_i (rd_stall_ev), .wr_stall_ev_i (wr_stall_ev));

  assign irq_o = done_sticky;

  // ================================================================================================
  // call control: read command, write commands, codeword / beat counters, end
  // ================================================================================================
  logic          rcmd_q, rcmd_ready, wcmd_q, wcmd_ready, wcmd_hs;
  logic [15:0]   wn_q, ndone_q;
  logic [28:0]   nin_q;                  // information beats taken in the call (<= 128 * 65535)
  logic [AW-1:0] wptr_q;
  logic          core_in_valid, core_in_ready;

  assign wcmd_hs = wcmd_q && wcmd_ready;

  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      rcmd_q  <= 1'b0;
      wcmd_q  <= 1'b0;
      wn_q    <= '0;
      ndone_q <= '0;
      nin_q   <= '0;
    end else begin
      if (start) rcmd_q <= 1'b1;
      else if (rcmd_ready) rcmd_q <= 1'b0;
      if (start) begin
        wcmd_q  <= 1'b1;
        wn_q    <= '0;
        ndone_q <= '0;
        nin_q   <= '0;
      end else begin
        if (wcmd_hs) begin
          wn_q <= wn_q + 16'd1;
          if (wn_q + 16'd1 == op_ncw) wcmd_q <= 1'b0;
        end
        if (wr_done) ndone_q <= ndone_q + 16'd1;
        if (core_in_valid && core_in_ready) nin_q <= nin_q + 29'd1;
      end
    end

  always_ff @(posedge clk)
    if (start) wptr_q <= op_out;
    else if (wcmd_hs) wptr_q <= wptr_q + AW'(OS);

  assign call_end    = busy && wr_done && (ndone_q + 16'd1 == op_ncw);
  assign rd_stall_ev = busy && core_in_ready && !core_in_valid && (nin_q < op_in_bytes[31:3]);
  assign rd_resp_ev  = m_axi_rvalid_i && m_axi_rready_o && m_axi_rresp_i[1];
  assign wr_resp_ev  = m_axi_bvalid_i && m_axi_bready_o && m_axi_bresp_i[1];

  // ================================================================================================
  // read path: axi_rd_eng -> core
  // ================================================================================================
  logic        rd_ecmd;
  logic [63:0] rd_data;

  axi_rd_eng #(.DW(64), .AW(AW), .IDW(IDW), .LEN_W(32), .MAX_BURST(MAX_BURST), .OUTS(OUTS),
               .FIFO_DEPTH(RD_FIFO)) u_rd (
    .clk, .rst_n, .cfg_burst_i (9'd0), .cfg_outs_i (7'd0),
    .cmd_valid_i (rcmd_q), .cmd_ready_o (rcmd_ready), .cmd_addr_i (op_in), .cmd_bytes_i (op_in_bytes),
    .d_valid_o (core_in_valid), .d_ready_i (core_in_ready), .d_data_o (rd_data), .d_last_o (),
    .busy_o (), .done_o (), .stall_o (), .err_resp_o (), .err_cmd_o (rd_ecmd), .err_clr_i (start),
    .m_axi_arid_o, .m_axi_araddr_o, .m_axi_arlen_o, .m_axi_arsize_o, .m_axi_arburst_o, .m_axi_arlock_o,
    .m_axi_arcache_o, .m_axi_arprot_o, .m_axi_arqos_o, .m_axi_arvalid_o, .m_axi_arready_i,
    .m_axi_rid_i, .m_axi_rdata_i, .m_axi_rresp_i, .m_axi_rlast_i, .m_axi_rvalid_i, .m_axi_rready_o);

  // ================================================================================================
  // encoder core
  // ================================================================================================
  logic        cw_valid, cw_ready, cw_last;
  logic [63:0] cw_data;

  ldpc_enc_core #(.OFD(OFD), .RG(RG)) u_core (
    .clk, .rst_n,
    .in_valid_i (core_in_valid), .in_ready_o (core_in_ready), .in_data_i (rd_data),
    .out_valid_o (cw_valid), .out_ready_i (cw_ready), .out_data_o (cw_data), .out_last_o (cw_last));

  // ================================================================================================
  // write path: core -> axi_wr_eng
  // ================================================================================================
  logic wr_ecmd, wr_stall;

  axi_wr_eng #(.DW(64), .AW(AW), .IDW(IDW), .LEN_W(32), .MAX_BURST(MAX_BURST), .OUTS(OUTS),
               .FIFO_DEPTH(WR_FIFO)) u_wr (
    .clk, .rst_n, .cfg_burst_i (9'd0), .cfg_outs_i (7'd0),
    .cmd_valid_i (wcmd_q), .cmd_ready_o (wcmd_ready), .cmd_addr_i (wptr_q), .cmd_bytes_i (32'(OB)),
    .in_valid_i (cw_valid), .in_ready_o (cw_ready), .in_data_i (cw_data),
    .busy_o (), .done_o (wr_done), .stall_o (wr_stall), .err_resp_o (), .err_cmd_o (wr_ecmd),
    .err_clr_i (start),
    .m_axi_awid_o, .m_axi_awaddr_o, .m_axi_awlen_o, .m_axi_awsize_o, .m_axi_awburst_o, .m_axi_awlock_o,
    .m_axi_awcache_o, .m_axi_awprot_o, .m_axi_awqos_o, .m_axi_awvalid_o, .m_axi_awready_i,
    .m_axi_wdata_o, .m_axi_wstrb_o, .m_axi_wlast_o, .m_axi_wvalid_o, .m_axi_wready_i,
    .m_axi_bid_i, .m_axi_bresp_i, .m_axi_bvalid_i, .m_axi_bready_o);

  assign wr_stall_ev = wr_stall;

`ifndef SYNTHESIS
  // beats of the core output stream within a codeword (command boundary check)
  localparam int NOB = (N + 63) / 64;
  int ob_cnt = 0;
  always @(posedge clk)
    if (rst_n === 1'b1) begin
      if (rd_ecmd === 1'b1 || wr_ecmd === 1'b1)
        $error("TOP_ENGCMD ldpc_enc_top %m: an engine rejected a command (rd %b wr %b)", rd_ecmd, wr_ecmd);
      if (wr_done === 1'b1 && busy !== 1'b1)
        $error("TOP_DONE ldpc_enc_top %m: write done while no call runs");
      if (cw_valid === 1'b1 && cw_ready === 1'b1) begin
        if ((cw_last === 1'b1) != (ob_cnt == NOB - 1))
          $error("TOP_LAST ldpc_enc_top %m: out_last %b on codeword beat %0d of %0d", cw_last, ob_cnt, NOB);
        ob_cnt <= (ob_cnt == NOB - 1) ? 0 : ob_cnt + 1;
      end
    end else ob_cnt <= 0;
`endif

endmodule
