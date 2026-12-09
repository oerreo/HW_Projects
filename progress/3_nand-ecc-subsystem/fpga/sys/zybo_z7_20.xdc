# zybo_z7_20.xdc: constraints of the board builds A and F (fpga/sys, docs/spec/system.md 1).
#
# Intentionally empty, for the same reasons as in the llm-pim-soc system builds:
#   * only Zynq PS pins (DDR, FIXED_IO incl. UART1 on MIO 48/49) are used; they are placed by the
#     processing_system7 IP, no PL package pin, no PACKAGE_PIN / IOSTANDARD;
#   * FCLK_CLK0 gets its create_clock from the processing_system7 IP (generated XDC); do not add a second one;
#   * one clock domain (FCLK_CLK0 drives GP0, the HP ports in use, the interconnects and every IP; system.md 1.4:
#     no CDC). The interrupt lines (IRQ_F2P) are level signals into the PS, no timing exception.
# If report_drc shows CFGBVS-1, add (bank 0 is 3.3 V on the Zybo Z7):
#   set_property CFGBVS VCCO [current_design]
#   set_property CONFIG_VOLTAGE 3.3 [current_design]
