// ldpc_dec_bd: Verilog-2001 shell around rtl/l3/ldpc_dec_top.sv for the Vivado block design (RTL module
// reference), build A (docs/spec/system.md 1.1). FPGA build only; linted with Questa (fpga/sys/test/lint.sh), not
// simulated (the top below it is: sim/tests/ldpc_dec_top_*.cfg, sys_a_*.cfg). Port connections only, no logic.
//
// Why a shell: IP integrator infers bus interfaces from standard port names, which the top's *_i / *_o names are
// not: s_axi_* (AXI4-Lite slave from GP0), m_axi_* (AXI4 master, 64-bit data, to S_AXI_HP0 through an
// interconnect that converts AXI4 to AXI3, fpga/sys/create_project.tcl), aclk, aresetn, irq (level-high).
// s_axi address: S_ADDR_W bits (64 KiB segment at 0x43C0_0000); the top decodes the low ADDR_W = 12 bits, the
// upper bits are aliases (system.md 1.3) and are not connected.
// Parameters set by create_project.tcl: FCLK_MHZ, P (= Z of the code package in the file list unless DEC_P is
// given), IDW (HP port ID width 6). Every other top parameter keeps its default (the top derives them from the
// packages, which a Verilog-2001 file cannot import).
// UNVERIFIED on Vivado: module reference of a Verilog shell over SystemVerilog sources, the interface inference
// from these names, the interrupt attribute.
module ldpc_dec_bd #(
  parameter integer FCLK_MHZ = 100,
  parameter integer P        = 128,   // decoder lanes: Z of the code (m128: 128) or a power of two dividing Z
  parameter integer IDW      = 6,     // AXI ID width of the master (HP port: 6; IDs are always 0)
  parameter integer S_ADDR_W = 16     // s_axi address bits seen from the interconnect (64 KiB segment)
) (
  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
  (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi:m_axi, ASSOCIATED_RESET aresetn" *)
  input  wire                aclk,
  (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 aresetn RST" *)
  (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
  input  wire                aresetn,
  // AXI4-Lite slave
  input  wire [S_ADDR_W-1:0] s_axi_awaddr,
  input  wire [2:0]          s_axi_awprot,
  input  wire                s_axi_awvalid,
  output wire                s_axi_awready,
  input  wire [31:0]         s_axi_wdata,
  input  wire [3:0]          s_axi_wstrb,
  input  wire                s_axi_wvalid,
  output wire                s_axi_wready,
  output wire [1:0]          s_axi_bresp,
  output wire                s_axi_bvalid,
  input  wire                s_axi_bready,
  input  wire [S_ADDR_W-1:0] s_axi_araddr,
  input  wire [2:0]          s_axi_arprot,
  input  wire                s_axi_arvalid,
  output wire                s_axi_arready,
  output wire [31:0]         s_axi_rdata,
  output wire [1:0]          s_axi_rresp,
  output wire                s_axi_rvalid,
  input  wire                s_axi_rready,
  // AXI4 master: read
  output wire [IDW-1:0]      m_axi_arid,
  output wire [31:0]         m_axi_araddr,
  output wire [7:0]          m_axi_arlen,
  output wire [2:0]          m_axi_arsize,
  output wire [1:0]          m_axi_arburst,
  output wire                m_axi_arlock,
  output wire [3:0]          m_axi_arcache,
  output wire [2:0]          m_axi_arprot,
  output wire [3:0]          m_axi_arqos,
  output wire                m_axi_arvalid,
  input  wire                m_axi_arready,
  input  wire [IDW-1:0]      m_axi_rid,
  input  wire [63:0]         m_axi_rdata,
  input  wire [1:0]          m_axi_rresp,
  input  wire                m_axi_rlast,
  input  wire                m_axi_rvalid,
  output wire                m_axi_rready,
  // AXI4 master: write
  output wire [IDW-1:0]      m_axi_awid,
  output wire [31:0]         m_axi_awaddr,
  output wire [7:0]          m_axi_awlen,
  output wire [2:0]          m_axi_awsize,
  output wire [1:0]          m_axi_awburst,
  output wire                m_axi_awlock,
  output wire [3:0]          m_axi_awcache,
  output wire [2:0]          m_axi_awprot,
  output wire [3:0]          m_axi_awqos,
  output wire                m_axi_awvalid,
  input  wire                m_axi_awready,
  output wire [63:0]         m_axi_wdata,
  output wire [7:0]          m_axi_wstrb,
  output wire                m_axi_wlast,
  output wire                m_axi_wvalid,
  input  wire                m_axi_wready,
  input  wire [IDW-1:0]      m_axi_bid,
  input  wire [1:0]          m_axi_bresp,
  input  wire                m_axi_bvalid,
  output wire                m_axi_bready,
  // interrupt (done_sticky, level)
  (* X_INTERFACE_INFO = "xilinx.com:signal:interrupt:1.0 irq INTERRUPT" *)
  (* X_INTERFACE_PARAMETER = "SENSITIVITY LEVEL_HIGH" *)
  output wire                irq
);
  localparam integer ADDR_W = 12;   // register window of the top (system.md 1.3)

  ldpc_dec_top #(
    .FCLK_MHZ (FCLK_MHZ),
    .P        (P),
    .ADDR_W   (ADDR_W),
    .IDW      (IDW)
  ) u_top (
    .clk             (aclk),
    .rst_n           (aresetn),
    .s_axi_awaddr_i  (s_axi_awaddr[ADDR_W-1:0]),
    .s_axi_awprot_i  (s_axi_awprot),
    .s_axi_awvalid_i (s_axi_awvalid),
    .s_axi_awready_o (s_axi_awready),
    .s_axi_wdata_i   (s_axi_wdata),
    .s_axi_wstrb_i   (s_axi_wstrb),
    .s_axi_wvalid_i  (s_axi_wvalid),
    .s_axi_wready_o  (s_axi_wready),
    .s_axi_bresp_o   (s_axi_bresp),
    .s_axi_bvalid_o  (s_axi_bvalid),
    .s_axi_bready_i  (s_axi_bready),
    .s_axi_araddr_i  (s_axi_araddr[ADDR_W-1:0]),
    .s_axi_arprot_i  (s_axi_arprot),
    .s_axi_arvalid_i (s_axi_arvalid),
    .s_axi_arready_o (s_axi_arready),
    .s_axi_rdata_o   (s_axi_rdata),
    .s_axi_rresp_o   (s_axi_rresp),
    .s_axi_rvalid_o  (s_axi_rvalid),
    .s_axi_rready_i  (s_axi_rready),
    .m_axi_arid_o    (m_axi_arid),
    .m_axi_araddr_o  (m_axi_araddr),
    .m_axi_arlen_o   (m_axi_arlen),
    .m_axi_arsize_o  (m_axi_arsize),
    .m_axi_arburst_o (m_axi_arburst),
    .m_axi_arlock_o  (m_axi_arlock),
    .m_axi_arcache_o (m_axi_arcache),
    .m_axi_arprot_o  (m_axi_arprot),
    .m_axi_arqos_o   (m_axi_arqos),
    .m_axi_arvalid_o (m_axi_arvalid),
    .m_axi_arready_i (m_axi_arready),
    .m_axi_rid_i     (m_axi_rid),
    .m_axi_rdata_i   (m_axi_rdata),
    .m_axi_rresp_i   (m_axi_rresp),
    .m_axi_rlast_i   (m_axi_rlast),
    .m_axi_rvalid_i  (m_axi_rvalid),
    .m_axi_rready_o  (m_axi_rready),
    .m_axi_awid_o    (m_axi_awid),
    .m_axi_awaddr_o  (m_axi_awaddr),
    .m_axi_awlen_o   (m_axi_awlen),
    .m_axi_awsize_o  (m_axi_awsize),
    .m_axi_awburst_o (m_axi_awburst),
    .m_axi_awlock_o  (m_axi_awlock),
    .m_axi_awcache_o (m_axi_awcache),
    .m_axi_awprot_o  (m_axi_awprot),
    .m_axi_awqos_o   (m_axi_awqos),
    .m_axi_awvalid_o (m_axi_awvalid),
    .m_axi_awready_i (m_axi_awready),
    .m_axi_wdata_o   (m_axi_wdata),
    .m_axi_wstrb_o   (m_axi_wstrb),
    .m_axi_wlast_o   (m_axi_wlast),
    .m_axi_wvalid_o  (m_axi_wvalid),
    .m_axi_wready_i  (m_axi_wready),
    .m_axi_bid_i     (m_axi_bid),
    .m_axi_bresp_i   (m_axi_bresp),
    .m_axi_bvalid_i  (m_axi_bvalid),
    .m_axi_bready_o  (m_axi_bready),
    .irq_o           (irq)
  );
endmodule
