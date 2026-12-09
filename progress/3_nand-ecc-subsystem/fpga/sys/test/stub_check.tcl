# stub_check.tcl: syntax / variable / control-flow check of the board build scripts (fpga/sys/create_project.tcl,
# build.tcl, sw/xsct_build.tcl) with plain tclsh, plus static cross-checks of the values they share with the RTL,
# the program (ipregs.h) and the regression lists. Vivado and XSCT commands are replaced by stub procs that record
# their calls and return plausible values; any command that is neither Tcl nor stubbed raises "UNSTUBBED COMMAND".
# Same runner as progress/2_llm-pim-soc/fpga/sys/test/stub_check.tcl (own asset), scenarios of this project.
#
# This proves nothing about Vivado or XSCT behaviour (option names, IP properties, BD automation, interface
# inference, address segments, report formats). It runs every branch of the argument handling and checks the
# values the scripts pass (parameters, cells, HP ports, interrupts, addresses, sources, symbols, JTAG order).
#
#   cd fpga/sys/test && tclsh stub_check.tcl      (or: make stub)
# Prints one STUB line per scenario / check and "STUBCHECK RESULT: PASS|FAIL".

set here      [file normalize [file dirname [info script]]]
set sysdir    [file dirname $here]
set proj      [file normalize [file join $sysdir .. ..]]
set tmp_root  [file join $here build stub_tmp]
file delete -force $tmp_root
file mkdir $tmp_root

proc slurp {f} { set fp [open $f r]; set t [read $fp]; close $fp; return $t }

# ---------------------------------------------------------------------------
# Stub environment, evaluated inside a fresh child interpreter per scenario.
# ---------------------------------------------------------------------------
set stub_code {
  set ::calls {}
  array set ::props {}
  if {![info exists ::board_parts]} { set ::board_parts {} }
  if {![info exists ::fail_props]} { set ::fail_props {} }
  if {![info exists ::no_intf]} { set ::no_intf {} }
  if {![info exists ::ddr_off]} { set ::ddr_off 0x00000000 }
  if {![info exists ::ddr_range]} { set ::ddr_range 0x40000000 }
  if {![info exists ::stub_wns]} { set ::stub_wns 0.125 }
  if {![info exists ::tmp]} { error "tmp not set" }

  proc unknown {args} { error "UNSTUBBED COMMAND: [lindex $args 0]" }
  proc rec {args} { lappend ::calls $args }
  proc after {args} { rec after {*}$args }

  # -------- Vivado --------
  proc version {args} { return "v0000.0 (stub)" }
  proc create_project {args} { rec create_project {*}$args }
  proc open_project {args} { rec open_project {*}$args }
  proc current_project {args} { return proj }
  proc get_board_parts {args} { rec get_board_parts {*}$args; return $::board_parts }
  proc set_property {args} {
    rec set_property {*}$args
    set a $args
    while {[string match -* [lindex $a 0]]} { set a [lrange $a 1 end] }
    lassign $a prop val obj
    set p [string map {CONFIG. ""} $prop]
    if {[lsearch -exact $::fail_props $p] >= 0} {
      error "ERROR: \[BD 41-1276\] stub: unknown property $prop"
    }
    set ::props($obj|$prop) $val
    return
  }
  proc get_property {prop obj} {
    if {[info exists ::props($obj|$prop)]} { return $::props($obj|$prop) }
    switch -glob -- $prop {
      PROGRESS { return "100%" }
      STATUS { return "write_bitstream Complete!" }
      top { return "sys_bd_wrapper" }
      CONFIG.PCW_ACT_FPGA0_PERIPHERAL_FREQMHZ { return "100.000000" }
      STATS.WNS { return $::stub_wns }
      STATS.* { return 0.125 }
      PERIOD { return 10.000 }
      REF_NAME { return [expr {[string match *ram36* $obj] ? "RAMB36E1" : [string match *ram18* $obj] ? "RAMB18E1" : "DSP48E1"}] }
      RAM_MODE { return SDP }
      READ_WIDTH_A { return 72 }
      WRITE_WIDTH_B { return 72 }
      offset { return [expr {[string match *DDR* $obj] ? $::ddr_off : 0x40000000}] }
      range { return [expr {[string match *DDR* $obj] ? $::ddr_range : 0x1000}] }
      default { error "stub get_property: no value for $prop of $obj" }
    }
  }
  proc set_param {args} { rec set_param {*}$args }
  proc add_files {args} { rec add_files {*}$args; lappend ::added {*}[lindex $args end] }
  proc get_files {args} { return [lindex $args end] }
  proc get_filesets {args} { return [lindex $args end] }
  proc update_compile_order {args} { rec update_compile_order {*}$args }
  proc create_bd_design {args} { rec create_bd_design {*}$args }
  proc get_ipdefs {args} {
    set pat [lindex $args end]
    if {![regexp {^xilinx\.com:ip:([a-z0-9_]+):\*$} $pat -> n]} { error "stub get_ipdefs: pattern $pat" }
    # 5.10 must win over 5.5 and 5.9 (numeric compare)
    return [list "xilinx.com:ip:$n:5.5" "xilinx.com:ip:$n:5.10" "xilinx.com:ip:$n:5.9"]
  }
  proc create_bd_cell {args} { rec create_bd_cell {*}$args; return "/[lindex $args end]" }
  proc apply_bd_automation {args} { rec apply_bd_automation {*}$args }
  proc get_bd_pins {args} { return [lindex $args end] }
  proc get_bd_intf_pins {args} {
    set p [lindex $args end]
    if {[lsearch -exact $::no_intf $p] >= 0} { return {} }
    return $p
  }
  proc connect_bd_net {args} { rec connect_bd_net {*}$args }
  proc connect_bd_intf_net {args} { rec connect_bd_intf_net {*}$args }
  proc assign_bd_address {args} { rec assign_bd_address {*}$args }
  proc get_bd_addr_spaces {args} { return [lindex $args end] }
  proc get_bd_addr_segs {args} {
    set i [lsearch -exact $args -of_objects]
    if {$i >= 0 && [string match */m_axi [lindex $args [expr {$i + 1}]]]} {
      return "[lindex $args [expr {$i + 1}]]/SEG_ps7_HP_DDR_LOWOCM"
    }
    set f [lindex $args end]
    if {[regexp {\*(\w+_0)\*} $f -> cell]} { return "/ps7/Data/SEG_${cell}_reg0" }
    error "stub get_bd_addr_segs: $args"
  }
  proc validate_bd_design {args} { rec validate_bd_design }
  proc save_bd_design {args} { rec save_bd_design }
  proc generate_target {args} { rec generate_target {*}$args }
  proc make_wrapper {args} { rec make_wrapper {*}$args; return "$::tmp/sys_bd_wrapper.v" }
  proc reset_run {args} { rec reset_run {*}$args }
  proc launch_runs {args} { rec launch_runs {*}$args }
  proc wait_on_run {args} { rec wait_on_run {*}$args }
  proc get_runs {args} { return [lindex $args end] }
  proc get_clocks {args} { return [lindex $args end] }
  proc get_cells {args} {
    set f [lindex $args end]
    if {[string match *RAMB* $f]} {
      return [list sys_bd_i/dec_0/inst/u_top/u_core/ram36_0 sys_bd_i/enc_0/inst/u_top/ram18_0 sys_bd_i/ic_hp0/ram18_fifo]
    }
    if {[string match *DSP48* $f]} { return [list sys_bd_i/dec_0/inst/dsp_0] }
    if {[regexp {_i/(\w+_0)} $f -> ip]} { return [expr {$ip in {dec_0 enc_0} ? "sys_bd_i/$ip" : {}}] }
    return {}
  }
  proc open_run {args} { rec open_run {*}$args }
  proc close_design {args} { rec close_design }
  proc write_hw_platform {args} {
    rec write_hw_platform {*}$args
    set f [lindex $args [expr {[lsearch -exact $args -file] + 1}]]
    close [open $f w]
  }
  foreach r {report_utilization report_timing_summary report_timing report_power report_clocks
             report_drc report_methodology report_ram_utilization} {
    proc $r {args} [string map [list @R@ $r] {
      rec @R@ {*}$args
      if {[lsearch -exact $args -return_string] >= 0} {
        return "| Site Type | Used |\n| Slice LUTs* | 31234 | 0 | 53200 | 58.7 |\n| Slice Registers | 2345 | 0 |\n| DSPs | 0 | 0 |\n| Block RAM Tile | 70 | 0 |\n|   RAMB36/FIFO* | 66 | 0 |\n|   RAMB18 | 8 | 0 |"
      }
      set i [lsearch -exact $args -file]
      if {$i >= 0} { close [open [lindex $args [expr {$i + 1}]] w] }
    }]
  }
  if {[info exists ::no_ramrpt]} { rename report_ram_utilization {} }

  # -------- XSCT --------
  proc setws {args} { rec setws {*}$args }
  proc platform {sub args} {
    rec platform $sub {*}$args
    if {$sub eq "generate"} {
      set d [file join $::xsct_ws $::plat_name export $::plat_name hw]
      file mkdir $d
      set fp [open [file join $d ps7_init.tcl] w]
      puts $fp "proc ps7_init {} {rec ps7_init}\nproc ps7_post_config {} {rec ps7_post_config}"
      close $fp
      close [open [file join $d sys_bd_wrapper.bit] w]
    }
    if {$sub eq "create"} { set ::plat_name [lindex $args [expr {[lsearch -exact $args -name] + 1}]] }
  }
  proc domain {sub args} {
    rec domain $sub {*}$args
    if {$sub eq "active" && [lindex $args 0] ne $::dom_name} { error "stub: no domain [lindex $args 0]" }
  }
  proc bsp {args} { rec bsp {*}$args }
  proc app {sub args} {
    rec app $sub {*}$args
    set name [lindex $args [expr {[lsearch -exact $args -name] + 1}]]
    if {$sub eq "create" && [lsearch -exact $args "Empty Application(C)"] >= 0 && $::old_template} {
      error "stub: unknown template"
    }
    if {$sub eq "create"} {
      set d [file join $::xsct_ws $name src]
      file mkdir $d
      set fp [open [file join $d lscript.ld] w]
      puts $fp "_STACK_SIZE = DEFINED(_STACK_SIZE) ? _STACK_SIZE : 0x2000;"
      puts $fp "_HEAP_SIZE = DEFINED(_HEAP_SIZE) ? _HEAP_SIZE : 0x2000;"
      puts $fp "   ps7_ddr_0 : ORIGIN = 0x100000, LENGTH = 0x3FF00000"
      close $fp
    }
    if {$sub eq "build"} {
      set d [file join $::xsct_ws $name Release]
      file mkdir $d
      close [open [file join $d $name.elf] w]
    }
  }
  foreach c {connect targets rst fpga loadhw configparams dow con} {
    proc $c {args} "rec $c {*}\$args"
  }
}

# ---------------------------------------------------------------------------
# Scenario runner
# ---------------------------------------------------------------------------
set n_run 0
set n_fail 0

proc report {name ok detail} {
  global n_run n_fail
  incr n_run
  if {!$ok} { incr n_fail }
  puts "STUB scenario=$name result=[expr {$ok ? "PASS" : "FAIL"}] detail=[string map {\n " "} $detail]"
}

# expect: ok | error:<regexp>. check: Tcl script evaluated in the child after a successful run, must return 1.
proc scenario {name script argv_list expect {setup {}} {check {return 1}}} {
  global stub_code tmp_root helpers
  set tmp [file join $tmp_root $name]
  file mkdir $tmp
  set c [interp create]
  $c eval [list set ::tmp $tmp]
  $c eval [list set ::xsct_ws [file join $tmp ws]]
  $c eval {set ::old_template 0; set ::dom_name standalone_domain; set ::added {}; set ::plat_name ""}
  $c eval $setup
  $c eval $stub_code
  $c eval $helpers
  $c eval [list set argv $argv_list]
  $c eval [list set argc [llength $argv_list]]
  set rc [catch {$c eval [list source $script]} msg]
  set ok 0
  set detail ""
  if {$expect eq "ok"} {
    if {$rc == 0 || $rc == 2} {
      if {[catch {$c eval $check} cres]} {
        set detail "check error: $cres"
      } elseif {$cres == 1} {
        set ok 1
      } else {
        set detail "check returned $cres"
      }
    } else {
      set detail "unexpected error: $msg"
    }
  } else {
    set re [string range $expect 6 end]
    if {$rc == 1 && [regexp -- $re $msg]} {
      set ok 1
      set detail "error as expected: $msg"
    } else {
      set detail "expected error /$re/, got rc=$rc msg=$msg"
    }
  }
  interp delete $c
  report $name $ok $detail
}

set cp [file join $sysdir create_project.tcl]
set bt [file join $sysdir build.tcl]
set xs [file join $sysdir sw xsct_build.tcl]

# helpers available in the child for checks (defined after the stubs)
set helpers {
  proc has_call {pattern} {
    foreach c $::calls { if {[string match $pattern $c]} { return 1 } }
    return 0
  }
  proc ncalls {pattern} {
    set n 0
    foreach c $::calls { if {[string match $pattern $c]} { incr n } }
    return $n
  }
  proc cell_params {cell} {
    set d [dict create]
    foreach k [lsort [array names ::props /$cell|CONFIG.*]] {
      dict set d [string range $k [string length /$cell|CONFIG.] end] $::props($k)
    }
    return $d
  }
  proc hp_on {} {
    set l {}
    foreach k {0 1 2 3} {
      if {[info exists ::props(/ps7|CONFIG.PCW_USE_S_AXI_HP$k)] && $::props(/ps7|CONFIG.PCW_USE_S_AXI_HP$k) == 1
          && $::props(/ps7|CONFIG.PCW_S_AXI_HP${k}_DATA_WIDTH) == 64} { lappend l $k }
    }
    return $l
  }
  proc hp_wired {cell k} {
    expr {[has_call "connect_bd_intf_net $cell/m_axi ic_hp$k/S00_AXI"]
          && [has_call "connect_bd_intf_net ic_hp$k/M00_AXI ps7/S_AXI_HP$k"]
          && [has_call "connect_bd_net ps7/FCLK_CLK0 ps7/S_AXI_HP${k}_ACLK"]
          && $::props(/ic_hp$k|CONFIG.NUM_MI) == 1}
  }
  proc gp0_ok {cell slot base} {
    expr {$::props(/ps7/Data/SEG_${cell}_reg0|offset) eq $base
          && $::props(/ps7/Data/SEG_${cell}_reg0|range) eq "0x10000"
          && [has_call [format "connect_bd_intf_net ic_ctrl/M%02d_AXI $cell/s_axi" $slot]]
          && [has_call "connect_bd_net rst_ps7/peripheral_aresetn $cell/aresetn"]
          && [has_call "connect_bd_net ps7/FCLK_CLK0 $cell/aclk"]}
  }
  proc common_ok {} {
    expr {[has_call "connect_bd_intf_net ps7/M_AXI_GP0 ic_ctrl/S00_AXI"]
          && $::props(/ps7|CONFIG.PCW_UART1_PERIPHERAL_ENABLE) == 1
          && $::props(/ps7|CONFIG.PCW_USE_FABRIC_INTERRUPT) == 1
          && $::props(/ps7|CONFIG.PCW_IRQ_F2P_INTR) == 1
          && $::props(/ps7|CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ) == 100
          && [has_call "validate_bd_design"] && [has_call "make_wrapper *"]}
  }
  # rtl/-relative names of the added RTL, and project-relative shells
  proc added_rel {} {
    set l {}
    foreach f $::added {
      if {[regexp {/rtl/(.*)$} $f -> r]} { lappend l $r } elseif {[regexp {/(fpga/sys/src/.*)$} $f -> r]} { lappend l $r }
    }
    return $l
  }
  proc cfgfile {} {
    set fp [open [lindex [glob $::tmp/p/sys_build_config.txt] 0] r]; set t [read $fp]; close $fp; return $t
  }
}

# RTL list of a regression cfg (independent of filelist.tcl)
proc cfg_rtl {name} {
  global proj
  if {![regexp -line {^RTL_FILES="([^"]*)"} [slurp [file join $proj sim tests $name.cfg]] -> l]} {
    error "no RTL_FILES in $name.cfg"
  }
  return $l
}
set exp_add_A [concat [cfg_rtl sys_a_m128] fpga/sys/src/ldpc_dec_bd.v fpga/sys/src/ldpc_enc_bd.v]
set exp_add_F [concat [cfg_rtl sys_f_m128] fpga/sys/src/fer_bd.v]
set exp_add_At8 [concat [cfg_rtl sys_a_t8] fpga/sys/src/ldpc_dec_bd.v fpga/sys/src/ldpc_enc_bd.v]

# ---------------------------------------------------------------------------
# create_project.tcl
# ---------------------------------------------------------------------------
proc dargs {name args} {
  global tmp_root
  return [concat $args [list DIR=[file join $tmp_root $name p]]]
}

scenario cp_A $cp [dargs cp_A BUILD=A] ok {} [string map [list @EXP@ $exp_add_A] {
  expr {[common_ok]
        && [cell_params dec_0] eq {FCLK_MHZ 100 IDW 6 P 128 S_ADDR_W 16}
        && [cell_params enc_0] eq {FCLK_MHZ 100 IDW 6 S_ADDR_W 16}
        && [has_call "create_bd_cell -type module -reference ldpc_dec_bd dec_0"]
        && [has_call "create_bd_cell -type module -reference ldpc_enc_bd enc_0"]
        && [ncalls "create_bd_cell -type module *"] == 2
        && [hp_on] eq {0 1} && [hp_wired dec_0 0] && [hp_wired enc_0 1]
        && [ncalls "connect_bd_intf_net */m_axi *"] == 2
        && $::props(/ic_ctrl|CONFIG.NUM_MI) == 2
        && [gp0_ok dec_0 0 0x43C00000] && [gp0_ok enc_0 1 0x43C10000]
        && $::props(/irq_cat|CONFIG.NUM_PORTS) == 2
        && [has_call "connect_bd_net dec_0/irq irq_cat/In0"] && [has_call "connect_bd_net enc_0/irq irq_cat/In1"]
        && [has_call "connect_bd_net irq_cat/dout ps7/IRQ_F2P"]
        && [has_call "create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:5.10 ic_hp0"]
        && [added_rel] eq {@EXP@}
        && [string match "*hp_ddr_segment HP0 dec_0 0x00000000 0x40000000*" [cfgfile]]
        && [string match "*cell enc_0 shell=ldpc_enc_bd slot=1 hp=1 irq_f2p=1 gic_id=62*" [cfgfile]]
        && [string match "*name sys_a_100m*" [cfgfile]]}
}]

scenario cp_F $cp [dargs cp_F BUILD=F] ok {} [string map [list @EXP@ $exp_add_F] {
  expr {[common_ok]
        && [cell_params fer_0] eq {FCLK_MHZ 100 G 10 P 128 S_ADDR_W 16}
        && [ncalls "create_bd_cell -type module *"] == 1
        && [hp_on] eq {} && [ncalls "connect_bd_intf_net */m_axi *"] == 0 && ![has_call "*S_AXI_HP*"]
        && $::props(/ic_ctrl|CONFIG.NUM_MI) == 1
        && [gp0_ok fer_0 0 0x43C00000]
        && [has_call "connect_bd_net fer_0/irq ps7/IRQ_F2P"] && ![has_call "*irq_cat*"]
        && [added_rel] eq {@EXP@}
        && [string match "*cell fer_0 shell=fer_bd slot=0 hp=-1 irq_f2p=0 gic_id=61*" [cfgfile]]
        && [string match "*name sys_f_100m*" [cfgfile]]}
}]

scenario cp_A_t8 $cp [dargs cp_A_t8 BUILD=A CODE=t8] ok {} [string map [list @EXP@ $exp_add_At8] {
  expr {[cell_params dec_0] eq {FCLK_MHZ 100 IDW 6 P 8 S_ADDR_W 16} && [added_rel] eq {@EXP@}
        && [string match "*name sys_a_t8_100m*" [cfgfile]]}
}]
scenario cp_A_p64 $cp [dargs cp_A_p64 BUILD=A DEC_P=64 FCLK_MHZ=75 INTC=axi_interconnect] ok {} {
  expr {[cell_params dec_0] eq {FCLK_MHZ 75 IDW 6 P 64 S_ADDR_W 16}
        && [cell_params enc_0] eq {FCLK_MHZ 75 IDW 6 S_ADDR_W 16}
        && $::props(/ps7|CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ) == 75
        && [has_call "connect_bd_net ps7/FCLK_CLK0 ic_ctrl/M01_ACLK"]
        && [has_call "connect_bd_net rst_ps7/peripheral_aresetn ic_ctrl/M01_ARESETN"]
        && [has_call "connect_bd_net ps7/FCLK_CLK0 ic_hp1/M00_ACLK"]
        && ![has_call "connect_bd_net * ic_hp1/M01_ACLK"]
        && [has_call "create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:5.10 ic_hp0"]
        && [string match "*name sys_a_p64_75m*" [cfgfile]]}
}
scenario cp_F_g5 $cp [dargs cp_F_g5 BUILD=F FER_G=5 FER_P=64] ok {} {
  expr {[cell_params fer_0] eq {FCLK_MHZ 100 G 5 P 64 S_ADDR_W 16} && [string match "*name sys_f_g5_p64_100m*" [cfgfile]]}
}
scenario cp_board $cp [dargs cp_board BUILD=F] ok {set ::board_parts {digilentinc.com:zybo-z7-20:part0:1.0 digilentinc.com:zybo-z7-20:part0:1.2}} {
  expr {[has_call "set_property board_part digilentinc.com:zybo-z7-20:part0:1.2 proj"]
        && ![info exists ::props(/ps7|CONFIG.PCW_UIPARAM_DDR_PARTNO)]}
}
scenario cp_noboard $cp [dargs cp_noboard BUILD=F] ok {} {
  expr {$::props(/ps7|CONFIG.PCW_UIPARAM_DDR_PARTNO) eq {MT41K256M16 RE-125}}
}
scenario cp_e_noarg      $cp [dargs cp_e_noarg]                 {error:BUILD=A or BUILD=F is required}
scenario cp_e_build      $cp [dargs cp_e_build BUILD=P]         {error:BUILD=A or BUILD=F is required}
scenario cp_e_code       $cp [dargs cp_e_code BUILD=A CODE=m64] {error:CODE must be one of}
scenario cp_e_p48        $cp [dargs cp_e_p48 BUILD=A DEC_P=48]  {error:power of two dividing Z}
scenario cp_e_p256       $cp [dargs cp_e_p256 BUILD=A DEC_P=256] {error:power of two dividing Z}
scenario cp_e_t8p16      $cp [dargs cp_e_t8p16 BUILD=A CODE=t8 DEC_P=16] {error:power of two dividing Z=8}
scenario cp_e_g3         $cp [dargs cp_e_g3 BUILD=F FER_G=3]    {error:FER_G must be}
scenario cp_e_g_on_A     $cp [dargs cp_e_g_on_A BUILD=A FER_G=5] {error:apply to BUILD=F only}
scenario cp_e_p_on_F     $cp [dargs cp_e_p_on_F BUILD=F DEC_P=64] {error:applies to BUILD=A only}
scenario cp_e_unknown    $cp [dargs cp_e_unknown BUILD=A FOO=1] {error:unknown argument FOO}
scenario cp_e_fclk       $cp [dargs cp_e_fclk BUILD=A FCLK_MHZ=300] {error:FCLK_MHZ must be}
scenario cp_e_boardyes   $cp [dargs cp_e_boardyes BUILD=A BOARD=yes] {error:no Zybo Z7-20 board files}
scenario cp_e_ddr        $cp [dargs cp_e_ddr BUILD=A] {error:does not cover the program region} {set ::ddr_range 0x20000000}
scenario cp_e_intf       $cp [dargs cp_e_intf BUILD=A] {error:interface dec_0/m_axi was not inferred} {set ::no_intf {dec_0/m_axi}}
scenario cp_e_irqprop    $cp [dargs cp_e_irqprop BUILD=F] {error:cannot enable PCW_IRQ_F2P_INTR} {set ::fail_props {PCW_IRQ_F2P_INTR}}
scenario cp_e_hpprop     $cp [dargs cp_e_hpprop BUILD=A] {error:cannot enable PCW_USE_S_AXI_HP0} {set ::fail_props {PCW_USE_S_AXI_HP0}}
scenario cp_e_param      $cp [dargs cp_e_param BUILD=F] {error:cannot set parameter G of fer_bd} {set ::fail_props {G}}

# ---------------------------------------------------------------------------
# build.tcl
# ---------------------------------------------------------------------------
set xpr_dir [file join $tmp_root bt_proj]
file mkdir $xpr_dir
set xpr [file join $xpr_dir sys_a_100m.xpr]
close [open $xpr w]
set fp [open [file join $xpr_dir sys_build_config.txt] w]
puts $fp "name sys_a_100m\nbuild A\ncode m128\ncell dec_0 shell=ldpc_dec_bd\nparam dec_0 P 128\nfclk_mhz_actual 100.000000"
close $fp
scenario bt_all $bt [list PROJ=$xpr OUT=[file join $tmp_root bt_all out]] ok {} {
  set fp [open [file join $::tmp out summary.txt] r]; set s [read $fp]; close $fp
  expr {[has_call "launch_runs impl_1 -to_step write_bitstream -jobs 4"]
        && [has_call "write_hw_platform -fixed -include_bit -force -file *sys_bd_wrapper.xsa"]
        && [string match "*build A*" $s] && [string match "*code m128*" $s] && [string match "*timing_met yes*" $s]
        && [string match "*slice_lut 31234*" $s] && [string match "*slice_lut_est 28k~34k*" $s]
        && [string match "*ram_cells_ip dec_0 ramb36=1 ramb18=0*" $s]
        && [string match "*ram_cells_ip enc_0 ramb36=0 ramb18=1*" $s]
        && [string match "*ram_cells_ip other ramb36=0 ramb18=1*" $s]
        && [string match "*ip dec_0 lut 31234*" $s] && [string match "*ip enc_0 lut*" $s]
        && [string match "*fclk_mhz_actual 100.000000*" $s]
        && [file exists [file join $::tmp out sys_build_config.txt]]}
}
scenario bt_synth $bt [list PROJ=$xpr STEP=synth JOBS=12 OUT=[file join $tmp_root bt_synth out]] ok {} {
  expr {[has_call "set_param general.maxThreads 8"] && [has_call "launch_runs synth_1 -jobs 12"]
        && ![has_call "launch_runs impl_1*"] && [file exists [file join $::tmp out synth_ram_cells.txt]]}
}
scenario bt_wns $bt [list PROJ=$xpr OUT=[file join $tmp_root bt_wns out]] ok {set ::stub_wns -0.4; set ::no_ramrpt 1} {
  set fp [open [file join $::tmp out summary.txt] r]; set s [read $fp]; close $fp
  string match "*timing_met no*" $s
}
scenario bt_e_proj $bt [list PROJ=/nonexistent/x.xpr] {error:PROJ=<project.xpr> is required}
scenario bt_e_step $bt [list PROJ=$xpr STEP=impl] {error:STEP must be all or synth}

# ---------------------------------------------------------------------------
# sw/xsct_build.tcl
# ---------------------------------------------------------------------------
set xsa [file join $tmp_root sys_bd_wrapper.xsa]
close [open $xsa w]
# expected application sources (docs/spec/system.md 2), independent list
proc exp_srcs {b} {
  global proj
  set l [list hal_xil.c drv.c sys_com.c sysd_exp.c sys_$b.c main_$b.c bplat_xil.c out.c exp.c nbtab.c exp_nb.h \
              plat.c rng.c code.c enc.c dec_fix.c chan.c sense.c llr.c]
  foreach d [list [file join $proj fpga sys sw] [file join $proj fpga sw src] [file join $proj model src]] {
    foreach h [glob -nocomplain -tails -directory $d *.h] { lappend l $h }
  }
  return [lsort $l]
}
set xs_check {
  proc app_files {app} {
    set l {}
    foreach f [glob -nocomplain -tails -directory [file join $::xsct_ws $app src] *] {
      if {$f ni {lscript.ld sys_defs.h}} { lappend l $f }
    }
    return [lsort $l]
  }
  proc lscript {app} {
    set fp [open [file join $::xsct_ws $app src lscript.ld] r]; set t [read $fp]; close $fp; return $t
  }
}
scenario xs_A $xs [list BUILD=A XSA=$xsa WS=[file join $tmp_root xs_A ws]] ok $xs_check [string map [list @E@ [exp_srcs a]] {
  expr {[app_files sysa_o2] eq {@E@}
        && [has_call "platform create -name sysa_plat -hw * -proc ps7_cortexa9_0 -os standalone -out *"]
        && [has_call "bsp config stdout ps7_uart_1"]
        && [has_call "app config -name sysa_o2 -add define-compiler-symbols PLAT_ARENA"]
        && [has_call "app config -name sysa_o2 -add define-compiler-symbols BUILD_OPT=2"]
        && [has_call "app config -name sysa_o2 -add compiler-misc {-mfpu=neon -mfloat-abi=hard -ffp-contract=off}"]
        && [has_call "app config -name sysa_o2 compiler-optimization {Optimize more (-O2)}"]
        && [has_call "app config -name sysa_o2 -add libraries m"]
        && [string match "*_STACK_SIZE : 0x40000;*_HEAP_SIZE : 0x10000;*" [lscript sysa_o2]]
        && [has_call "app build -name sysa_o2"] && ![has_call "dow *"] && ![has_call "fpga *"]
        && ![file exists [file join $::xsct_ws sysa_o2 src sys_defs.h]]}
}]
scenario xs_F_run $xs [list BUILD=F XSA=$xsa WS=[file join $tmp_root xs_F_run ws] RUN=1 OPT=O3] ok $xs_check [string map [list @E@ [exp_srcs f]] {
  # JTAG order: rst -system, PL programming, loadhw, ps7_init, ps7_post_config, ELF, con
  set order {}
  foreach c $::calls {
    switch -glob -- [lindex $c 0] {
      rst - fpga - loadhw - ps7_init - ps7_post_config - dow - con { lappend order [lindex $c 0] }
    }
  }
  expr {[app_files sysf_o3] eq {@E@}
        && $order eq {rst fpga loadhw ps7_init ps7_post_config dow con}
        && [has_call "fpga -file *sysf_plat/hw/sys_bd_wrapper.bit"]
        && [has_call "dow *sysf_o3/Release/sysf_o3.elf"]
        && [has_call "app config -name sysf_o3 -add define-compiler-symbols BUILD_OPT=3"]}
}]
scenario xs_defs $xs [list BUILD=A XSA=$xsa WS=[file join $tmp_root xs_defs ws] {DEFS=SA_NF=8 SA_CONDS=0,3 SA_WAIT=2 DMA_BYTES=0x400000}] ok $xs_check {
  set fp [open [file join $::xsct_ws sysa_o2 src sys_defs.h] r]; set t [read $fp]; close $fp
  expr {[string match "*#define SA_NF 8\n*" $t] && [string match "*#define SA_CONDS \"0,3\"\n*" $t]
        && [string match "*#define SA_WAIT 2\n*" $t] && [string match "*#define DMA_BYTES 0x400000\n*" $t]
        && [has_call "app config -name sysa_o2 -add compiler-misc {-mfpu=neon -mfloat-abi=hard -ffp-contract=off -include */sysa_o2/src/sys_defs.h}"]}
}
scenario xs_oldtpl $xs [list BUILD=F XSA=$xsa WS=[file join $tmp_root xs_oldtpl ws] FPU=vfpv3] ok {set ::old_template 1; set ::dom_name standalone_ps7_cortexa9_0} {
  expr {[has_call "app create -name sysf_o2 -platform sysf_plat -domain standalone_ps7_cortexa9_0 -template {Empty Application} -lang c"]
        && [has_call "app config -name sysf_o2 -add compiler-misc {-mfpu=vfpv3 -mfloat-abi=hard -ffp-contract=off}"]}
}
scenario xs_e_build   $xs [list XSA=$xsa]                          {error:BUILD=A or BUILD=F is required}
scenario xs_e_xsa     $xs [list BUILD=A XSA=/nonexistent.xsa]       {error:XSA=<file.xsa> is required}
scenario xs_e_stack   $xs [list BUILD=A XSA=$xsa STACK=0x8000]      {error:STACK below 0x20000}
scenario xs_e_opt     $xs [list BUILD=A XSA=$xsa OPT=O4]            {error:OPT must be one of}
scenario xs_e_defkey  $xs [list BUILD=A XSA=$xsa DEFS=SA_FOO=1]     {error:DEFS key SA_FOO is not a setting}
scenario xs_e_deflist $xs [list BUILD=A XSA=$xsa DEFS=SA_CONDS=0:3] {error:not a comma-separated number list}
scenario xs_e_defnum  $xs [list BUILD=F XSA=$xsa DEFS=SF_RUNS=x]    {error:SF_RUNS: 'x' is not a number}
scenario xs_e_domain  $xs [list BUILD=A XSA=$xsa WS=[file join $tmp_root xs_e_domain ws]] {error:cannot find the standalone domain} {set ::dom_name other}

# ---------------------------------------------------------------------------
# static cross-checks
# ---------------------------------------------------------------------------
# 1. GP0 base / segment / GIC ID of create_project.tcl = ipregs.h; IRQ bits and slots = ipregs.h
set ip [slurp [file join $proj fpga sys sw ipregs.h]]
set cpt [slurp $cp]
set ok [expr {[regexp {#define SYS_GP0_BASE (0x[0-9A-Fa-f]+)u} $ip -> ib] && [regexp {set SYS_GP0_BASE (0x[0-9A-Fa-f]+)} $cpt -> cb]
              && [regexp {#define SYS_SEG\s+(0x[0-9A-Fa-f]+)u} $ip -> is] && [regexp {set SYS_SEG\s+(0x[0-9A-Fa-f]+)} $cpt -> cs]
              && [regexp {#define SYS_GIC_ID0 (\d+)u} $ip -> gic]}]
if {$ok} {
  set ok [expr {$ib == $cb && $is == $cs && $gic == 61
                && [regexp {#define SYS_DEC_BASE \(SYS_GP0_BASE \+ 0u} $ip] && [regexp {#define SYS_ENC_BASE \(SYS_GP0_BASE \+ 1u} $ip]
                && [regexp {#define SYS_FER_BASE \(SYS_GP0_BASE \+ 0u} $ip]
                && [regexp {#define SYS_IRQ_DEC 0} $ip] && [regexp {#define SYS_IRQ_ENC 1} $ip] && [regexp {#define SYS_IRQ_FER 0} $ip]
                && [regexp {list dec_0 ldpc_dec_bd 0 0 0 } $cpt] && [regexp {list enc_0 ldpc_enc_bd 1 1 1 } $cpt]
                && [regexp {list fer_0 fer_bd 0 -1 0 } $cpt] && [regexp {61 \+ \$irqb} $cpt]}]
  report static_addr_irq $ok "gp0=$ib/$cb seg=$is/$cs gic=$gic"
} else {
  report static_addr_irq 0 "pattern not found"
}

# 2. shells: parameter names exist in the top with the same default (except P = Z of m128 and the shell-only
#    S_ADDR_W), the top's ADDR_W default is the shell's localparam, every top port is connected exactly once.
proc params_of {file} {
  set d [dict create]
  foreach {- n v} [regexp -all -inline {parameter\s+(?:int|integer)\s+(\w+)\s*=\s*([^,/\n]+?)\s*[,/\n)]} [slurp $file]] {
    dict set d $n [string trim $v]
  }
  return $d
}
proc ports_of_top {file} {
  set t [slurp $file]
  regexp {\n\)\s*\(\s*\n(.*?)\n\);} $t -> body
  set l {}
  foreach {- n} [regexp -all -inline -line {^\s*(?:input|output)\s+logic\s+(?:\[[^\]]*\]\s*)?(\w+)} $body] { lappend l $n }
  return $l
}
foreach {sh top} {ldpc_dec_bd ldpc_dec_top ldpc_enc_bd ldpc_enc_top fer_bd fer_top} {
  set shf [file join $sysdir src $sh.v]
  set tpf [file join $proj rtl l3 $top.sv]
  set sp [params_of $shf]
  set tp [params_of $tpf]
  set bad {}
  dict for {n v} $sp {
    if {$n eq "S_ADDR_W"} { continue }
    if {![dict exists $tp $n]} { lappend bad "$n:not_in_top"; continue }
    set tv [dict get $tp $n]
    if {$n eq "P"} { if {$tv ne "ldpc_code_pkg::Z" || $v != 128} { lappend bad "P:$v/$tv" }; continue }
    if {$tv ne $v} { lappend bad "$n:$v/$tv" }
  }
  if {[dict get $tp ADDR_W] != 12 || ![regexp {localparam integer ADDR_W = 12;} [slurp $shf]]} { lappend bad ADDR_W }
  set tports [ports_of_top $tpf]
  regexp {u_top \((.*)\);} [slurp $shf] -> body
  # .port (expression): an empty () does not count as a connection
  set conn [regexp -all -inline {\.(\w+)\s*\(\s*([^)\s][^)]*)\)} $body]
  set cn {}
  foreach {- n e} $conn { lappend cn $n }
  foreach p $tports { if {[llength [lsearch -all -exact $cn $p]] != 1} { lappend bad "port:$p" } }
  foreach n $cn { if {[lsearch -exact $tports $n] < 0} { lappend bad "extra:$n" } }
  report static_shell_$sh [expr {[llength $bad] == 0 && [llength $tports] > 20}] "top_ports=[llength $tports] conn=[llength $cn] bad=$bad"
}

puts "STUBCHECK runs=$n_run fail=$n_fail"
puts "STUBCHECK RESULT: [expr {$n_fail == 0 ? "PASS" : "FAIL"}]"
file delete -force $tmp_root
