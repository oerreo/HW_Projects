# create_project.tcl: Vivado project + block design of the board builds A and F (docs/spec/system.md 1) on the
# Digilent Zybo Z7-20 (xc7z020clg400-1). The RTL tops enter the block design as module references through the
# Verilog shells of src/ (ldpc_dec_bd, ldpc_enc_bd, fer_bd).
# Structure, argument format and checks follow progress/2_llm-pim-soc/fpga/sys/create_project.tcl (same research
# workspace, own asset).
#
# UNVERIFIED: NOT RUN on the preparation machine (Vivado is not allowed there). Only a syntax / variable /
# control-flow check with stubbed Vivado commands was done (fpga/sys/test/stub_check.tcl). Lines marked
# "UNVERIFIED" depend on the Vivado version; "NEW" marks commands or properties that the llm-pim-soc scripts did
# not use (interrupts, a 1 -> 2 GP0 interconnect, xlconcat).
#
# Block design:
#   A: ps7 M_AXI_GP0 -> ic_ctrl (1 -> 2) -> dec_0/s_axi   0x43C0_0000, 64 KiB
#                                        -> enc_0/s_axi   0x43C1_0000, 64 KiB
#      dec_0/m_axi -> ic_hp0 -> ps7/S_AXI_HP0 (64 bit)    enc_0/m_axi -> ic_hp1 -> ps7/S_AXI_HP1 (64 bit)
#      dec_0/irq -> irq_cat/In0, enc_0/irq -> irq_cat/In1, irq_cat/dout -> ps7/IRQ_F2P[1:0] (GIC ID 61, 62)
#   F: ps7 M_AXI_GP0 -> ic_ctrl (1 -> 1) -> fer_0/s_axi   0x43C0_0000, 64 KiB
#      fer_0/irq -> ps7/IRQ_F2P[0] (GIC ID 61). No HP port.
#   FCLK_CLK0 (FCLK_MHZ) clocks everything, proc_sys_reset from FCLK_RESET0_N, peripheral_aresetn -> aresetn of
#   the IPs. One clock domain (system.md 1.4).
# AXI4 -> AXI3 (HP ports): the IP masters are AXI4 (AWLEN 8 bit, 1-bit LOCK, QOS) but never issue more than 16
# beats (axi_rd_eng / axi_wr_eng MAX_BURST 16: LEN <= 15), INCR only, no 4 KiB crossing, ID 0 (IDW 6). Each master
# reaches its HP port through its own 1 -> 1 interconnect (ic_hp<k>), which performs the AXI4 -> AXI3 protocol
# conversion (LEN / LOCK width, no WID on the master side), as in llm-pim-soc (its arch.md 2.1: "AXI4 master로
# 쓰되 AXI3에 맞는 부분만 쓰고, block design에서 interconnect/protocol 변환을 거친다"). Because LEN <= 15 the
# converter never splits a burst.
#
# Usage:
#   vivado -mode batch -source <repo>/fpga/sys/create_project.tcl -tclargs BUILD=A
#   vivado -mode batch -source <repo>/fpga/sys/create_project.tcl -tclargs BUILD=F
# Arguments (KEY=VALUE):
#   BUILD     A | F (required)
#   CODE      m128 | s32 | t8: code package in the file list (filelist.tcl). The board programs need m128;
#             s32 / t8 are for area / timing experiments only                                         (m128)
#   DEC_P     build A: ldpc_dec_top lanes P (power of two dividing Z; 0 = Z of the code)               (0)
#   FER_G     build F: chan_emu lanes G of fer_top (1, 2, 5, 10)                                       (10)
#   FER_P     build F: decoder lanes P of fer_top (power of two dividing Z; 0 = Z of the code)         (0)
#   FCLK_MHZ  requested FCLK_CLK0 in MHz (the PS PLL picks the nearest value); also the FCLK_MHZ parameter of
#             every IP (CONFIG[7:0], the programs convert CYCLES with it)                               (100)
#   BOARD     auto | yes | no   use the Digilent board files                                           (auto)
#   INTC      smartconnect | axi_interconnect                                                         (smartconnect)
#   NAME      project name     (sys_<a|f>[_<code> if not m128][_p<P> / _g<G>_p<P> if not default]_<fclk>m)
#   DIR       project directory (<repo>/fpga/sys/build/<NAME>)
#   PART      FPGA part        (xc7z020clg400-1)

set script_dir [file normalize [file dirname [info script]]]
set proj_root  [file normalize [file join $script_dir .. ..]]
source [file join $script_dir filelist.tcl]

# GP0 windows: same values as fpga/sys/sw/ipregs.h SYS_GP0_BASE + k * SYS_SEG (system.md 1.3).
set SYS_GP0_BASE 0x43C00000
set SYS_SEG      0x10000
# DDR region of the board program (linker script ps7_ddr_0 of the Zybo Z7-20 standalone application:
# ORIGIN 0x00100000, LENGTH 0x3FF00000). Every IP buffer is a static array of the program (hal_xil.c, .bss), so
# the DDR segment of each HP master must cover this region (system.md 1.3, UNVERIFIED 4).
set SYS_DDR_LO 0x00100000
set SYS_DDR_HI 0x40000000

proc sys_parse_args {arglist defaults} {
  set cfg $defaults
  foreach a $arglist {
    if {![regexp {^([A-Z_]+)=(.*)$} $a -> k v]} { error "argument '$a' is not KEY=VALUE" }
    if {![dict exists $defaults $k]} { error "unknown argument $k (known: [dict keys $defaults])" }
    dict set cfg $k $v
  }
  return $cfg
}

set defaults [dict create BUILD "" CODE m128 DEC_P 0 FER_G 10 FER_P 0 FCLK_MHZ 100 BOARD auto \
                          INTC smartconnect NAME "" DIR "" PART xc7z020clg400-1]
if {![info exists argv]} { set argv {} }
set A [sys_parse_args $argv $defaults]

set build [dict get $A BUILD]
if {$build ni {A F}} { error "BUILD=A or BUILD=F is required (got '$build')" }
set code [dict get $A CODE]
if {[lsearch -exact $SYS_CODES $code] < 0} { error "CODE must be one of $SYS_CODES, got $code" }
set z [dict get $SYS_CODE_Z $code]

# P: 0 -> Z; otherwise a power of two dividing Z (ldpc_dec_core / fer_loop requirement)
proc sys_lanes {name v z} {
  if {![string is integer -strict $v] || $v < 0} { error "$name must be a non-negative integer, got '$v'" }
  if {$v == 0} { return $z }
  if {($v & ($v - 1)) != 0 || $v > $z || $z % $v != 0} {
    error "$name=$v must be a power of two dividing Z=$z"
  }
  return $v
}
set dec_p [sys_lanes DEC_P [dict get $A DEC_P] $z]
set fer_p [sys_lanes FER_P [dict get $A FER_P] $z]
set fer_g [dict get $A FER_G]
if {$fer_g ni {1 2 5 10}} { error "FER_G must be 1, 2, 5 or 10, got $fer_g" }
if {$build eq "A" && ([dict get $A FER_G] != 10 || [dict get $A FER_P] != 0)} {
  error "FER_G / FER_P apply to BUILD=F only"
}
if {$build eq "F" && [dict get $A DEC_P] != 0} { error "DEC_P applies to BUILD=A only" }

set fclk [dict get $A FCLK_MHZ]
if {![string is double -strict $fclk] || $fclk < 10 || $fclk > 250} {
  error "FCLK_MHZ must be in \[10, 250\], got $fclk"
}
set fclk_int [expr {int(round($fclk))}]
set intc [dict get $A INTC]
if {$intc ni {smartconnect axi_interconnect}} { error "INTC must be smartconnect or axi_interconnect" }
set board_mode [dict get $A BOARD]
if {$board_mode ni {auto yes no}} { error "BOARD must be auto, yes or no" }

# Build table (system.md 1.1, 1.2): cells, shells, parameters, GP0 slot, HP port, IRQ_F2P bit.
#   cells: {cell shell slot hp irq params}; hp = -1: no AXI master
if {$build eq "A"} {
  set cells [list \
    [list dec_0 ldpc_dec_bd 0 0 0 [list FCLK_MHZ $fclk_int P $dec_p IDW 6 S_ADDR_W 16]] \
    [list enc_0 ldpc_enc_bd 1 1 1 [list FCLK_MHZ $fclk_int IDW 6 S_ADDR_W 16]]]
  set tag [expr {$dec_p == $z ? "" : "_p$dec_p"}]
} else {
  set cells [list \
    [list fer_0 fer_bd 0 -1 0 [list FCLK_MHZ $fclk_int G $fer_g P $fer_p S_ADDR_W 16]]]
  set tag [expr {$fer_g == 10 && $fer_p == $z ? "" : "_g${fer_g}_p$fer_p"}]
}
set hp_used {}
foreach c $cells { if {[lindex $c 3] >= 0} { lappend hp_used [lindex $c 3] } }
set n_irq [llength $cells]

set fclk_tag [string map {. p} $fclk]
set name [dict get $A NAME]
if {$name eq ""} {
  set name "sys_[string tolower $build][expr {$code eq "m128" ? "" : "_$code"}]${tag}_${fclk_tag}m"
}
set dir [dict get $A DIR]
if {$dir eq ""} { set dir [file join $script_dir build $name] }
set part [dict get $A PART]

puts "INFO: sys create_project name=$name BUILD=$build CODE=$code HP=$hp_used FCLK_MHZ=$fclk INTC=$intc"
if {$code ne "m128"} {
  puts "WARNING: CODE=$code: the board programs (fpga/sys/sw) expect code m128 and stop at the HW check"
}

proc sys_latest_vlnv {ipname} {
  set defs [get_ipdefs -all -quiet "xilinx.com:ip:${ipname}:*"]
  if {[llength $defs] == 0} { error "IP $ipname not found in the IP catalog (get_ipdefs)" }
  set best ""
  set bestv {}
  foreach d $defs {
    set v [split [lindex [split $d :] end] .]
    if {$best eq "" || [sys_version_gt $v $bestv]} { set best $d; set bestv $v }
  }
  return $best
}
proc sys_version_gt {a b} {
  foreach x $a y $b {
    if {$x eq ""} { set x 0 }
    if {$y eq ""} { set y 0 }
    if {$x > $y} { return 1 }
    if {$x < $y} { return 0 }
  }
  return 0
}
# Set one CONFIG.* property; warn instead of failing when the name is unknown.
proc sys_set_cfg {cell prop value} {
  if {[catch {set_property CONFIG.$prop $value $cell} msg]} {
    puts "WARNING: could not set CONFIG.$prop = $value on $cell: $msg"
    return 0
  }
  return 1
}

# ---------------------------------------------------------------------------
# Project and sources
# ---------------------------------------------------------------------------
file mkdir $dir
create_project -force $name $dir -part $part

set board_part ""
if {$board_mode ne "no"} {
  # UNVERIFIED: Digilent board part name (digilentinc.com:zybo-z7-20:part0:<ver>).
  set bps [get_board_parts -quiet -latest_file_version {*zybo-z7-20*}]
  if {[llength $bps] > 0} {
    set board_part [lindex [lsort $bps] end]
    set_property board_part $board_part [current_project]
    puts "INFO: board part $board_part"
  } elseif {$board_mode eq "yes"} {
    error "BOARD=yes but no Zybo Z7-20 board files found (install the Digilent vivado-boards repository)"
  } else {
    puts "WARNING: Zybo Z7-20 board files not found, using part $part and manual PS7 settings (DDR board delays not set)"
  }
}

set_property target_language Verilog [current_project]
set srcs [sys_filelist $proj_root $build $code]
add_files -norecurse -fileset sources_1 $srcs
foreach f $srcs {
  if {[string match *.sv $f]} {
    set_property file_type SystemVerilog [get_files -of_objects [get_filesets sources_1] $f]
  }
}
add_files -norecurse -fileset constrs_1 [file join $script_dir zybo_z7_20.xdc]
update_compile_order -fileset sources_1

# ---------------------------------------------------------------------------
# Block design
# ---------------------------------------------------------------------------
set bd_name sys_bd
create_bd_design $bd_name

set ps [create_bd_cell -type ip -vlnv [sys_latest_vlnv processing_system7] ps7]
# UNVERIFIED: rule and option names of the PS7 automation (stable since 2014.x).
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
  -config [list make_external "FIXED_IO, DDR" apply_board_preset [expr {$board_part ne "" ? 1 : 0}] \
                Master Disable Slave Disable] $ps

if {$board_part eq ""} {
  # UNVERIFIED: values from the Zybo Z7 reference manual, DDR board delays not set (training on). Same list as
  # llm-pim-soc fpga/sys/create_project.tcl.
  foreach {p v} {
    PCW_PRESET_BANK0_VOLTAGE          {LVCMOS 3.3V}
    PCW_PRESET_BANK1_VOLTAGE          {LVCMOS 1.8V}
    PCW_CRYSTAL_PERIPHERAL_FREQMHZ    33.333333
    PCW_APU_PERIPHERAL_FREQMHZ        667
    PCW_UIPARAM_DDR_MEMORY_TYPE       {DDR 3 (Low Voltage)}
    PCW_UIPARAM_DDR_PARTNO            {MT41K256M16 RE-125}
    PCW_UIPARAM_DDR_BUS_WIDTH         {32 Bit}
    PCW_UIPARAM_DDR_TRAIN_WRITE_LEVEL 1
    PCW_UIPARAM_DDR_TRAIN_READ_GATE   1
    PCW_UIPARAM_DDR_TRAIN_DATA_EYE    1
  } {
    sys_set_cfg $ps $p $v
  }
}
# UNVERIFIED: property names PCW_USE_S_AXI_HPn, PCW_S_AXI_HPn_DATA_WIDTH (as llm-pim-soc).
# NEW, UNVERIFIED: PCW_USE_FABRIC_INTERRUPT, PCW_IRQ_F2P_INTR (PL -> PS interrupts, IRQ_F2P port).
set ps_cfg [list \
    PCW_UART1_PERIPHERAL_ENABLE 1 \
    PCW_UART1_UART1_IO          {MIO 48 .. 49} \
    PCW_UART1_BAUD_RATE         115200 \
    PCW_USE_M_AXI_GP0           1 \
    PCW_EN_CLK0_PORT            1 \
    PCW_EN_RST0_PORT            1 \
    PCW_FPGA0_PERIPHERAL_FREQMHZ $fclk \
    PCW_USE_FABRIC_INTERRUPT    1 \
    PCW_IRQ_F2P_INTR            1]
foreach k $hp_used {
  lappend ps_cfg PCW_USE_S_AXI_HP$k 1 PCW_S_AXI_HP${k}_DATA_WIDTH 64
}
foreach {p v} $ps_cfg {
  if {![sys_set_cfg $ps $p $v] && ([string match PCW_*S_AXI_HP* $p] || [string match PCW_*_INT* $p])} {
    error "cannot enable $p on the PS7 (property name differs in this Vivado version?)"
  }
}

set rst [create_bd_cell -type ip -vlnv [sys_latest_vlnv proc_sys_reset] rst_ps7]
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins rst_ps7/slowest_sync_clk]
connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins rst_ps7/ext_reset_in]

set clk [get_bd_pins ps7/FCLK_CLK0]
# one interconnect with 1 SI and nmi MI
proc sys_ic {name intc clk nmi} {
  set ic [create_bd_cell -type ip -vlnv [sys_latest_vlnv $intc] $name]
  sys_set_cfg $ic NUM_SI 1
  sys_set_cfg $ic NUM_MI $nmi
  if {$intc eq "smartconnect"} {
    connect_bd_net $clk [get_bd_pins $name/aclk]
    connect_bd_net [get_bd_pins rst_ps7/interconnect_aresetn] [get_bd_pins $name/aresetn]
  } else {
    set clkp [list ACLK S00_ACLK]
    set rstp [list S00_ARESETN]
    for {set m 0} {$m < $nmi} {incr m} {
      lappend clkp [format M%02d_ACLK $m]
      lappend rstp [format M%02d_ARESETN $m]
    }
    foreach p $clkp { connect_bd_net $clk [get_bd_pins $name/$p] }
    connect_bd_net [get_bd_pins rst_ps7/interconnect_aresetn] [get_bd_pins $name/ARESETN]
    foreach p $rstp { connect_bd_net [get_bd_pins rst_ps7/peripheral_aresetn] [get_bd_pins $name/$p] }
  }
  return $ic
}

# IPs (module references). UNVERIFIED: module reference of a Verilog shell whose sub-modules are SystemVerilog
# (same risk as llm-pim-soc), interface inference from the port names (s_axi, m_axi, irq).
foreach c $cells {
  lassign $c cell shell slot hp irqb params
  set obj [create_bd_cell -type module -reference $shell $cell]
  foreach {p v} $params {
    if {![sys_set_cfg $obj $p $v]} { error "cannot set parameter $p of $shell ($cell)" }
  }
  set want [list s_axi]
  if {$hp >= 0} { lappend want m_axi }
  foreach ifn $want {
    if {[llength [get_bd_intf_pins -quiet $cell/$ifn]] != 1} {
      error "interface $cell/$ifn was not inferred from the port names"
    }
  }
  connect_bd_net $clk [get_bd_pins $cell/aclk]
  connect_bd_net [get_bd_pins rst_ps7/peripheral_aresetn] [get_bd_pins $cell/aresetn]
}

# GP0 -> IP register windows
sys_ic ic_ctrl $intc $clk [llength $cells]
connect_bd_net $clk [get_bd_pins ps7/M_AXI_GP0_ACLK]
connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] [get_bd_intf_pins ic_ctrl/S00_AXI]
foreach c $cells {
  set cell [lindex $c 0]
  set slot [lindex $c 2]
  connect_bd_intf_net [get_bd_intf_pins [format ic_ctrl/M%02d_AXI $slot]] [get_bd_intf_pins $cell/s_axi]
}

# IP masters -> HP ports (AXI4 -> AXI3 in the interconnect)
foreach c $cells {
  set cell [lindex $c 0]
  set k [lindex $c 3]
  if {$k < 0} { continue }
  sys_ic ic_hp$k $intc $clk 1
  connect_bd_net $clk [get_bd_pins ps7/S_AXI_HP${k}_ACLK]
  connect_bd_intf_net [get_bd_intf_pins $cell/m_axi] [get_bd_intf_pins ic_hp$k/S00_AXI]
  connect_bd_intf_net [get_bd_intf_pins ic_hp$k/M00_AXI] [get_bd_intf_pins ps7/S_AXI_HP$k]
}

# Interrupts: IRQ_F2P[irq bit] (GIC ID 61 + bit, fpga/sys/sw/ipregs.h SYS_GIC_ID0).
# NEW, UNVERIFIED: xlconcat cell and its CONFIG.NUM_PORTS; IRQ_F2P width follows the connected net.
if {$n_irq == 1} {
  connect_bd_net [get_bd_pins [lindex $cells 0 0]/irq] [get_bd_pins ps7/IRQ_F2P]
} else {
  set cat [create_bd_cell -type ip -vlnv [sys_latest_vlnv xlconcat] irq_cat]
  if {![sys_set_cfg $cat NUM_PORTS $n_irq]} { error "cannot set NUM_PORTS of irq_cat" }
  foreach c $cells {
    connect_bd_net [get_bd_pins [lindex $c 0]/irq] [get_bd_pins irq_cat/In[lindex $c 4]]
  }
  connect_bd_net [get_bd_pins irq_cat/dout] [get_bd_pins ps7/IRQ_F2P]
}

# Addresses. UNVERIFIED: segment names differ between versions; looked up by filter.
assign_bd_address
set addr_lines {}
foreach c $cells {
  set cell [lindex $c 0]
  set base [format 0x%08X [expr {$SYS_GP0_BASE + [lindex $c 2] * $SYS_SEG}]]
  set seg [get_bd_addr_segs -quiet -of_objects [get_bd_addr_spaces ps7/Data] -filter "NAME =~ \"*${cell}*\""]
  if {[llength $seg] != 1} { set seg [get_bd_addr_segs -quiet ps7/Data/*${cell}*] }
  if {[llength $seg] != 1} { error "cannot find the address segment of $cell in ps7/Data (found '$seg')" }
  set_property range  $SYS_SEG $seg
  set_property offset $base    $seg
  if {[expr {[get_property offset $seg]}] != [expr {$base}]} {
    error "address of $cell is [get_property offset $seg], expected $base"
  }
  if {[expr {[get_property range $seg]}] != [expr {$SYS_SEG}]} {
    error "range of $cell is [get_property range $seg], expected $SYS_SEG"
  }
  lappend addr_lines "$cell $base [format 0x%X $SYS_SEG]"
  puts "INFO: $cell GP0 window $base range [format 0x%X $SYS_SEG]"
}
# the DDR segment seen by each master must cover the program's DDR region
set ddr_segs {}
foreach c $cells {
  set cell [lindex $c 0]
  set k [lindex $c 3]
  if {$k < 0} { continue }
  set ddr [get_bd_addr_segs -quiet -of_objects [get_bd_addr_spaces $cell/m_axi] -filter {NAME =~ "*DDR*"}]
  if {[llength $ddr] < 1} { error "$cell/m_axi has no DDR segment after assign_bd_address" }
  set d [lindex $ddr 0]
  set off [expr {[get_property offset $d]}]
  set rng [expr {[get_property range $d]}]
  if {$off > $SYS_DDR_LO || $off + $rng < $SYS_DDR_HI} {
    error "$cell/m_axi DDR segment [format 0x%08X $off] + [format 0x%X $rng] does not cover the program region\
           [format 0x%08X $SYS_DDR_LO]..[format 0x%08X $SYS_DDR_HI]"
  }
  lappend ddr_segs "HP$k $cell [format 0x%08X $off] [format 0x%X $rng]"
  puts "INFO: $cell/m_axi (HP$k) DDR segment [format 0x%08X $off] range [format 0x%X $rng]"
}

validate_bd_design
save_bd_design

set bd_file [get_files -of_objects [get_filesets sources_1] ${bd_name}.bd]
generate_target all $bd_file
set wrapper [make_wrapper -files $bd_file -top]
add_files -norecurse -fileset sources_1 $wrapper
set_property top ${bd_name}_wrapper [get_filesets sources_1]
update_compile_order -fileset sources_1

# UNVERIFIED: property name PCW_ACT_FPGA0_PERIPHERAL_FREQMHZ.
set fclk_act "unknown"
catch {set fclk_act [get_property CONFIG.PCW_ACT_FPGA0_PERIPHERAL_FREQMHZ $ps]}

set fp [open [file join $dir sys_build_config.txt] w]
puts $fp "name $name"
puts $fp "build $build"
puts $fp "code $code"
puts $fp "part $part"
puts $fp "board_part $board_part"
puts $fp "hp_used $hp_used"
foreach c $cells {
  lassign $c cell shell slot hp irqb params
  puts $fp "cell $cell shell=$shell slot=$slot hp=$hp irq_f2p=$irqb gic_id=[expr {61 + $irqb}]"
  foreach {p v} $params { puts $fp "param $cell $p $v" }
}
foreach s $addr_lines { puts $fp "gp0 $s" }
foreach s $ddr_segs { puts $fp "hp_ddr_segment $s" }
puts $fp "fclk_mhz_requested $fclk"
puts $fp "fclk_mhz_actual $fclk_act"
puts $fp "intc $intc"
puts $fp "vivado [version -short]"
close $fp

puts "INFO: sys project ready: [file join $dir $name.xpr]"
puts "INFO: FCLK_CLK0 requested $fclk MHz, actual $fclk_act MHz (IP parameter FCLK_MHZ = $fclk_int)"
if {$fclk_act ne "unknown" && [string is double -strict $fclk_act] && abs($fclk_act - $fclk_int) > 0.5} {
  puts "WARNING: actual FCLK $fclk_act MHz differs from the IP parameter FCLK_MHZ $fclk_int: the programs' time\
        conversion (CONFIG FCLK) will be off by that ratio"
}
puts "INFO: next: vivado -mode batch -source [file join $script_dir build.tcl] -tclargs PROJ=[file join $dir $name.xpr]"
