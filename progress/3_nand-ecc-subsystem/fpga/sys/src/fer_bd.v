// fer_bd: Verilog-2001 shell around rtl/l3/fer_top.sv for the Vivado block design (RTL module reference), build F
// (docs/spec/system.md 1.2). FPGA build only; linted with Questa (fpga/sys/test/lint.sh), not simulated (the top
// below it is: sim/tests/fer_top_*.cfg, sys_f_*.cfg). Port connections only, no logic.
//
// Interfaces inferred by IP integrator from the names: s_axi_* (AXI4-Lite slave from GP0), aclk, aresetn, irq
// (level-high). No AXI master: build F has no DDR path.
// s_axi address: S_ADDR_W bits (64 KiB segment at 0x43C0_0000); the top decodes the low ADDR_W = 12 bits, the
// upper bits are aliases (system.md 1.3) and are not connected.
// Parameters set by create_project.tcl: FCLK_MHZ, G (chan_emu lanes 1, 2, 5, 10), P (decoder lanes, = Z of the
// code package in the file list unless FER_P is given). Every other top parameter keeps its default (SH_PIPE,
// QD, ET_LAT come from ldpc_pkg, which a Verilog-2001 file cannot import).
// UNVERIFIED on Vivado: module reference of a Verilog shell over SystemVerilog sources, the interface inference
// from these names, the interrupt attribute.
module fer_bd #(
  parameter integer FCLK_MHZ = 100,
  parameter integer G        = 10,    // chan_emu lanes: 1, 2, 5, 10 (fer_arch.md 8: 5 is the first area fallback)
  parameter integer P        = 128,   // decoder lanes: Z of the code (m128: 128) or a power of two dividing Z
  parameter integer S_ADDR_W = 16     // s_axi address bits seen from the interconnect (64 KiB segment)
) (
  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
  (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi, ASSOCIATED_RESET aresetn" *)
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
  // interrupt (done_sticky, level)
  (* X_INTERFACE_INFO = "xilinx.com:signal:interrupt:1.0 irq INTERRUPT" *)
  (* X_INTERFACE_PARAMETER = "SENSITIVITY LEVEL_HIGH" *)
  output wire                irq
);
  localparam integer ADDR_W = 12;   // register window of the top (system.md 1.3)

  fer_top #(
    .FCLK_MHZ (FCLK_MHZ),
    .ADDR_W   (ADDR_W),
    .G        (G),
    .P        (P)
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
    .irq_o           (irq)
  );
endmodule
