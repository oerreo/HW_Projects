// fer_top: PL Monte Carlo FER loop with its AXI4-Lite register interface (L3), docs/spec/fer_arch.md 10.
//
// Structure (instances and wiring only, no logic of its own):
//   axil_slave   AXI4-Lite 5 channels -> one write / one read strobe per cycle (unchanged copy)
//   fer_csr      register map, run control (start / stop / done_sticky), busy write rules, ERR, LUT, TAB window,
//                counter read-back with LO/HI pairs
//   fer_loop     the FER loop (N4-13, unchanged): frames -> IP3 -> IP5 -> IP2 -> IP1 -> compare -> counters
// irq_o = done_sticky (level; cleared by a CTRL write while not busy), as ldpc_dec_top / ldpc_enc_top.
// The frame result port of fer_loop (fr_*) is not connected (it is read by testbenches through the hierarchy, u_loop).
// Reset: none here (all registers live in the sub-modules).
module fer_top
  import ldpc_code_pkg::*;
#(
  parameter int FCLK_MHZ = 100,
  parameter int ADDR_W   = 12,                  // AXI4-Lite address width, 12..32
  parameter int G        = 10,                  // chan_emu lanes: 1, 2, 5, 10
  parameter int DW       = 16,                  // sm_seed digit width
  parameter int SFD      = 4,                   // state FIFO entries (>= 2)
  parameter int ENC_OFD  = 2,
  parameter int CE_OFD   = 16,
  parameter int P        = ldpc_code_pkg::Z,    // decoder lanes
  parameter int SH_PIPE  = ldpc_pkg::SH_PIPE,
  parameter int QD       = ldpc_pkg::QD,
  parameter int ET_LAT   = ldpc_pkg::ET_LAT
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
  output logic              irq_o
);
  localparam int W_CH = ldpc_pkg::W_CH;

  // ---- AXI4-Lite -> register strobes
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

  // ---- register file <-> loop
  logic               start, stop, busy, done, done_sticky, zero, tw_en;
  logic [63:0]        seed, f0;
  logic [31:0]        nfr, max_fe, tw_d;
  logic [5:0]         iter_max, npt, tw_j, c_itm;
  logic [1:0]         et, ob;
  logic [23:0]        sof;
  logic [2:0]         tw_s;
  logic [64*W_CH-1:0] lut;
  logic [31:0]        c_fr, c_fe, c_fei, c_ud, c_ok, c_rg;
  logic [47:0]        c_be, cyc;
  logic [39:0]        c_it;

  fer_csr #(.ADDR_W(ADDR_W), .FCLK_MHZ(FCLK_MHZ), .G(G), .W_CH(W_CH)) u_csr (
    .clk, .rst_n,
    .wr_en_i (reg_we), .wr_addr_i (reg_wa), .wr_data_i (reg_wd),
    .rd_en_i (reg_re), .rd_addr_i (reg_ra), .rd_data_o (reg_rd),
    .start_o (start), .stop_o (stop), .busy_i (busy), .done_i (done), .done_sticky_o (done_sticky),
    .cfg_seed_o (seed), .cfg_f0_o (f0), .cfg_nfr_o (nfr), .cfg_max_fe_o (max_fe), .cfg_zero_o (zero),
    .cfg_iter_max_o (iter_max), .cfg_et_o (et), .cfg_npt_o (npt), .cfg_ob_o (ob), .cfg_sof_o (sof), .lut_o (lut),
    .tw_en_o (tw_en), .tw_s_o (tw_s), .tw_j_o (tw_j), .tw_d_o (tw_d),
    .cnt_frames_i (c_fr), .cnt_fe_i (c_fe), .cnt_fe_info_i (c_fei), .cnt_undet_i (c_ud), .cnt_ok_i (c_ok),
    .cnt_be_i (c_be), .cnt_iters_i (c_it), .cnt_itmax_ok_i (c_itm), .cnt_range_i (c_rg), .cyc_i (cyc));

  fer_loop #(.G(G), .DW(DW), .SFD(SFD), .ENC_OFD(ENC_OFD), .CE_OFD(CE_OFD), .P(P), .SH_PIPE(SH_PIPE), .QD(QD),
             .ET_LAT(ET_LAT)) u_loop (
    .clk, .rst_n,
    .cfg_seed_i (seed), .cfg_f0_i (f0), .cfg_nfr_i (nfr), .cfg_max_fe_i (max_fe), .cfg_zero_i (zero),
    .cfg_iter_max_i (iter_max), .cfg_et_i (et), .cfg_npt_i (npt), .cfg_ob_i (ob), .cfg_sof_i (sof), .lut_i (lut),
    .tw_en_i (tw_en), .tw_s_i (tw_s), .tw_j_i (tw_j), .tw_d_i (tw_d),
    .start_i (start), .stop_i (stop), .busy_o (busy), .done_o (done),
    .cnt_frames_o (c_fr), .cnt_fe_o (c_fe), .cnt_fe_info_o (c_fei), .cnt_undet_o (c_ud), .cnt_ok_o (c_ok),
    .cnt_be_o (c_be), .cnt_iters_o (c_it), .cnt_itmax_ok_o (c_itm), .cnt_range_o (c_rg), .cyc_o (cyc),
    .fr_valid_o (), .fr_idx_o (), .fr_nei_o (), .fr_ok_o (), .fr_iters_o (), .fr_nunsat_o (), .fr_fe_o (),
    .fr_cnt_o ());

  assign irq_o = done_sticky;

endmodule
