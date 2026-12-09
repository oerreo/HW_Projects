# filelist.tcl: the one place that lists the sources of the board builds A and F (fpga/sys, docs/spec/system.md 1).
#
#   source filelist.tcl
#   set files [sys_filelist <project_root> <A|F> <code>]      ;# code: m128 (board), s32, t8
#   set rel   [sys_rtl_list <A|F> <code>]                      ;# rtl/-relative names, no shell
#
# Absolute paths in compile order: the RTL list, then the Verilog shells of the build (module references).
# The RTL list of a build is the RTL_FILES list of the system testbench of that build in the regression
# (sim/tests/sys_a_<code>.cfg, sys_f_<code>.cfg) in the same order, with the code package gen/ldpc_code_pkg_<code>.sv.
# fpga/sys/test/flcheck.py checks this equality for every code and that build A is exactly the union of the
# ldpc_dec_top and ldpc_enc_top lists (sim/tests/ldpc_dec_top_<code>.cfg, ldpc_enc_top_<code>.cfg) and build F the
# list of fer_top (fer_top_<code>.cfg). The Questa lint of the shells (fpga/sys/test/lint.sh) compiles these lists.
#
# The code package (all files declare package ldpc_code_pkg; exactly one is compiled) fixes Z, N, K and the
# decoder ROM contents; no file is read at elaboration (no $readmem). The board programs (fpga/sys/sw) use code
# m128 (sysd_exp.c: fpga/sw/expect/exp_nb.h), so only CODE=m128 gives a bitstream the programs accept (HW ...
# CODE_HASH check); s32 / t8 are for area and timing experiments only.
set SYS_CODES {m128 s32 t8}
set SYS_CODE_Z [dict create m128 128 s32 32 t8 8]

set SYS_RTL_FILES [dict create \
  A {
    pkg/ldpc_pkg.sv gen/ldpc_code_pkg_@CODE@.sv l0/sync_fifo.sv l0/ram_sdp.sv l0/cyc_shift.sv l0/popcnt.sv
    l0/dec_rom.sv l0/cnu_lane.sv l0/vnu_lane.sv l1/cnu_array.sv l1/vnu_array.sv l1/et_unit.sv l1/dec_ctrl.sv
    l2/ldpc_dec_core.sv l1/axil_slave.sv l1/axi_rd_eng.sv l1/axi_wr_eng.sv l1/llr_gen.sv l1/llr_load.sv
    l1/out_pack.sv l3/ldpc_dec_csr.sv l3/ldpc_dec_top.sv l1/enc_acc.sv l2/ldpc_enc_core.sv l3/ldpc_enc_csr.sv
    l3/ldpc_enc_top.sv
  } \
  F {
    pkg/ldpc_pkg.sv gen/ldpc_code_pkg_@CODE@.sv l0/sync_fifo.sv l0/ram_sdp.sv l0/cyc_shift.sv l0/popcnt.sv
    l0/dec_rom.sv l0/cnu_lane.sv l0/vnu_lane.sv l0/xo_gen.sv l0/ce_state.sv l0/ce_tmem.sv l0/sm_seed.sv
    l1/axil_slave.sv l1/cnu_array.sv l1/vnu_array.sv l1/et_unit.sv l1/dec_ctrl.sv l1/enc_acc.sv l1/ce_lane.sv
    l1/llr_gen.sv l1/llr_load.sv l1/out_pack.sv l1/dp_gen.sv l1/fer_cmp.sv l2/ldpc_dec_core.sv
    l2/ldpc_enc_core.sv l2/chan_emu_core.sv l3/fer_loop.sv l3/fer_csr.sv l3/fer_top.sv
  }]
# module reference shells of each build (module name = file root name)
set SYS_SHELLS [dict create \
  A {fpga/sys/src/ldpc_dec_bd.v fpga/sys/src/ldpc_enc_bd.v} \
  F {fpga/sys/src/fer_bd.v}]

proc sys_check_build_code {build code} {
  global SYS_RTL_FILES SYS_CODES
  if {![dict exists $SYS_RTL_FILES $build]} { error "filelist: build must be A or F, got '$build'" }
  if {[lsearch -exact $SYS_CODES $code] < 0} { error "filelist: code must be one of $SYS_CODES, got '$code'" }
}

# rtl/-relative names of one build (no shell)
proc sys_rtl_list {build code} {
  global SYS_RTL_FILES
  sys_check_build_code $build $code
  set out {}
  foreach f [dict get $SYS_RTL_FILES $build] { lappend out [string map [list @CODE@ $code] $f] }
  return $out
}

# project-relative names of the shells of one build
proc sys_shell_list {build} {
  global SYS_SHELLS
  if {![dict exists $SYS_SHELLS $build]} { error "filelist: build must be A or F, got '$build'" }
  return [dict get $SYS_SHELLS $build]
}

proc sys_filelist {root build code} {
  set files {}
  foreach f [concat [lmap r [sys_rtl_list $build $code] {string cat rtl/ $r}] [sys_shell_list $build]] {
    set p [file normalize [file join $root $f]]
    if {![file exists $p]} { error "filelist: missing $p" }
    lappend files $p
  }
  return $files
}
