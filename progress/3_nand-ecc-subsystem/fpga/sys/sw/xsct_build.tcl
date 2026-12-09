# xsct_build.tcl: Vitis classic (XSCT) platform + bare-metal application of the system program of board build A
# (sys_a.c) or F (sys_f.c), optional JTAG run: program the PL (bitstream of that build), init the PS, download the
# ELF, start (docs/spec/system.md 2, 7). Same argument format, compiler options, linker-script patch and JTAG
# sequence as the N3 baseline fpga/sw/xsct_build.tcl, plus the PL programming of
# progress/2_llm-pim-soc/fpga/sys/sw/xsct_build.tcl (same research workspace, own assets).
#
# UNVERIFIED: NOT RUN on the preparation machine (no Vitis, no board). Only a syntax / variable / control-flow
# check with stubbed XSCT commands was done (fpga/sys/test/stub_check.tcl). The commands are those of Vitis
# classic 2019.2 to 2023.2; Vitis 2024.1 and later (Vitis Unified) need the manual procedure of
# fpga/sys/README.md. "NEW" marks what neither earlier script used (the DEFS header, see below).
#
# Usage:
#   xsct <repo>/fpga/sys/sw/xsct_build.tcl BUILD=A XSA=<reports>/sys_bd_wrapper.xsa [KEY=VALUE ...]
# Arguments:
#   BUILD   A | F: program sys_a.c + main_a.c or sys_f.c + main_f.c (required; the XSA must be of that build:
#           the program checks the IP IDs and stops with "HW ... status=mismatch" otherwise)
#   XSA     hardware platform from fpga/sys/build.tcl (required; bitstream inside)
#   WS      Vitis workspace                                   (<dir of XSA>/vitis_ws_sys<a|f>)
#   OPT     optimization level O0 O1 O2 O3 Os                 (O2)
#   FPU     -mfpu value: neon or vfpv3                        (neon)
#   STACK   stack size in bytes (>= 0x20000: enc_qc has a 32 KB frame, fpga/README.md "메모리")  (0x40000)
#   HEAP    heap size in bytes (no malloc; model memory is the static arena of main_<a|f>.c)       (0x10000)
#   DEFS    program settings, space separated KEY=VALUE, e.g. "SA_NF=8 SA_CONDS=0,3 SA_WAIT=2". KEY is a
#           setting of fpga/sys/sw/scfg.h (SA_* for build A, SF_* for build F) or ARENA_BYTES / DMA_BYTES.
#           Keys whose scfg.h default is a string (lists) get the value quoted. Written to sys_defs.h in the
#           application and force-included (-include), so no quoting reaches the compiler command line. ("")
#   RUN     1: program the PL, init the PS, download and start over JTAG                         (0)
#   BIT     bitstream for RUN=1                               (the one inside the platform)

set script_dir [file normalize [file dirname [info script]]]
set proj_dir   [file normalize [file join $script_dir .. .. ..]]

proc sys_parse_args {arglist defaults} {
  set cfg $defaults
  foreach a $arglist {
    if {![regexp {^([A-Z0-9_]+)=(.*)$} $a -> k v]} {
      error "argument '$a' is not KEY=VALUE"
    }
    if {![dict exists $defaults $k]} {
      error "unknown argument $k (known: [dict keys $defaults])"
    }
    dict set cfg $k $v
  }
  return $cfg
}

if {![info exists argv]} { set argv {} }
set A [sys_parse_args $argv [dict create BUILD "" XSA "" WS "" OPT O2 FPU neon STACK 0x40000 HEAP 0x10000 \
    DEFS "" RUN 0 BIT ""]]

set build [dict get $A BUILD]
if {$build ni {A F}} { error "BUILD=A or BUILD=F is required (got '$build')" }
set b [string tolower $build]
set xsa [dict get $A XSA]
if {$xsa eq "" || ![file exists $xsa]} {
  error "XSA=<file.xsa> is required and must exist (got '$xsa')"
}
set xsa [file normalize $xsa]
set ws [dict get $A WS]
if {$ws eq ""} { set ws [file join [file dirname $xsa] vitis_ws_sys$b] }
set ws [file normalize $ws]
set fpu [dict get $A FPU]
if {$fpu ni {neon vfpv3}} { error "FPU must be neon or vfpv3" }
foreach k {STACK HEAP} {
  if {![string is integer -strict [dict get $A $k]]} { error "$k must be an integer (got '[dict get $A $k]')" }
}
if {[dict get $A STACK] < 0x20000} { error "STACK below 0x20000 (enc_qc alone uses a 32 KB frame, fpga/README.md)" }
set opt_names [dict create O0 {None (-O0)} O1 {Optimize (-O1)} O2 {Optimize more (-O2)} \
                           O3 {Optimize most (-O3)} Os {Optimize for size (-Os)}]
set opt [dict get $A OPT]
if {![dict exists $opt_names $opt]} { error "OPT must be one of [dict keys $opt_names] (got '$opt')" }
if {[dict get $A RUN] ni {0 1}} { error "RUN must be 0 or 1" }

# --- program settings (DEFS) -> sys_defs.h ---------------------------------------
# scfg.h keys and whether their default is a string ("..." list) or a number
proc sys_scfg_keys {path} {
  set fp [open $path r]
  set t [read $fp]
  close $fp
  set d [dict create]
  foreach {- k v} [regexp -all -inline -line {^#define\s+(S[AF]_[A-Z0-9_]+)\s+(\S+)} $t] {
    dict set d $k [expr {[string index $v 0] eq "\"" ? "str" : "num"}]
  }
  return $d
}
set scfg_keys [sys_scfg_keys [file join $script_dir scfg.h]]
dict set scfg_keys ARENA_BYTES num
dict set scfg_keys DMA_BYTES num
set defs_lines {}
foreach d [dict get $A DEFS] {
  if {![regexp {^([A-Z_][A-Z0-9_]*)=(.+)$} $d -> k v]} { error "DEFS entry '$d' is not KEY=VALUE" }
  if {![dict exists $scfg_keys $k]} {
    error "DEFS key $k is not a setting of fpga/sys/sw/scfg.h (or ARENA_BYTES, DMA_BYTES)"
  }
  if {[string match S?_* $k] && [string index $k 1] ne [string index $build 0]} {
    puts "WARNING: DEFS key $k is not used by the build $build program"
  }
  if {[dict get $scfg_keys $k] eq "str"} {
    if {![regexp {^(0[xX][0-9A-Fa-f]+|[0-9]+)(,(0[xX][0-9A-Fa-f]+|[0-9]+))*$} $v]} {
      error "DEFS $k: '$v' is not a comma-separated number list"
    }
    lappend defs_lines "#define $k \"$v\""
  } else {
    if {![regexp {^(0[xX][0-9A-Fa-f]+|[0-9]+)u?$} $v]} { error "DEFS $k: '$v' is not a number" }
    lappend defs_lines "#define $k $v"
  }
}

# --- sources --------------------------------------------------------------------
# docs/spec/system.md 2: model 8 files + bplat_xil.c out.c exp.c nbtab.c + hal_xil.c drv.c sys_com.c sysd_exp.c
# + sys_<a|f>.c main_<a|f>.c, every header of those directories, the N3 expected-value header (conditions, code
# text). All land in one application src directory: base names must be unique.
set srcs {}
foreach f [list hal_xil.c drv.c sys_com.c sysd_exp.c sys_$b.c main_$b.c] { lappend srcs [file join $script_dir $f] }
foreach f [lsort [glob -nocomplain -types f [file join $script_dir *.h]]] { lappend srcs $f }
set sw0 [file join $proj_dir fpga sw src]
foreach f {bplat_xil.c out.c exp.c nbtab.c} { lappend srcs [file join $sw0 $f] }
foreach f [lsort [glob -nocomplain -types f [file join $sw0 *.h]]] { lappend srcs $f }
lappend srcs [file join $proj_dir fpga sw expect exp_nb.h]
set msrc [file join $proj_dir model src]
foreach f {plat rng code enc dec_fix chan sense llr} { lappend srcs [file join $msrc $f.c] }
foreach f [lsort [glob -nocomplain -types f [file join $msrc *.h]]] { lappend srcs $f }
set seen [dict create]
foreach f $srcs {
  if {![file exists $f]} { error "source missing: $f" }
  set t [file tail $f]
  if {[dict exists $seen $t]} { error "source name clash: $t ([dict get $seen $t] and $f)" }
  dict set seen $t $f
}

file mkdir $ws
setws $ws
set plat sys${b}_plat
set proc_name ps7_cortexa9_0

# --- platform -------------------------------------------------------------------
# UNVERIFIED: default domain name (standalone_domain in 2019.2 .. 2022.x, standalone_ps7_cortexa9_0 in some later
# versions); both are tried.
platform create -name $plat -hw $xsa -proc $proc_name -os standalone -out $ws
platform active $plat
set dom ""
foreach d {standalone_domain standalone_ps7_cortexa9_0} {
  if {![catch {domain active $d}]} {
    set dom $d
    break
  }
}
if {$dom eq ""} { error "cannot find the standalone domain of $plat (check: domain list)" }
# UNVERIFIED: BSP instance name of the Zybo Z7 USB-UART (UART1)
bsp config stdin ps7_uart_1
bsp config stdout ps7_uart_1
bsp regenerate
platform generate

# --- application -------------------------------------------------------------------
# Patch the generated linker script: stack/heap size (same as fpga/sw/xsct_build.tcl). UNVERIFIED: the lscript.ld
# lines of the Cortex-A9 template. The same sizes are also passed with --defsym.
proc sys_patch_lscript {path stack heap} {
  if {![file exists $path]} {
    puts "WARNING: $path not found; only --defsym sets stack/heap"
    return 0
  }
  set fp [open $path r]
  set t [read $fp]
  close $fp
  set n 0
  incr n [regsub {(_STACK_SIZE\s*:\s*)0x[0-9A-Fa-f]+} $t "\\1[format 0x%X $stack]" t]
  incr n [regsub {(_HEAP_SIZE\s*:\s*)0x[0-9A-Fa-f]+} $t "\\1[format 0x%X $heap]" t]
  set fp [open $path w]
  puts -nonewline $fp $t
  close $fp
  if {$n != 2} { puts "WARNING: lscript.ld patched $n of 2 places; check $path by hand" }
  return $n
}

# UNVERIFIED: template name ("Empty Application" before 2022.1, "Empty Application(C)" after)
set app "sys${b}_[string tolower $opt]"
set made 0
foreach t {{Empty Application(C)} {Empty Application}} {
  if {![catch {app create -name $app -platform $plat -domain $dom -template $t -lang c}]} {
    set made 1
    break
  }
}
if {!$made} { error "app create failed for both template names ($app)" }
set app_src [file join $ws $app src]
file mkdir $app_src
foreach f $srcs { file copy -force $f $app_src }
sys_patch_lscript [file join $app_src lscript.ld] [dict get $A STACK] [dict get $A HEAP]
app config -name $app build-config release
app config -name $app compiler-optimization [dict get $opt_names $opt]
# -ffp-contract=off: same float evaluation as the PC golden (fpga/sw/xsct_build.tcl). No -ffast-math.
set misc "-mfpu=$fpu -mfloat-abi=hard -ffp-contract=off"
if {[llength $defs_lines] > 0} {
  # NEW, UNVERIFIED: -include of a generated header through compiler-misc (absolute path, no spaces allowed).
  set dh [file join $app_src sys_defs.h]
  if {[string first " " $dh] >= 0} { error "DEFS needs a workspace path without spaces (got $dh)" }
  set fp [open $dh w]
  puts $fp "/* generated by fpga/sys/sw/xsct_build.tcl from DEFS; overrides fpga/sys/sw/scfg.h defaults */"
  foreach l $defs_lines { puts $fp $l }
  close $fp
  append misc " -include $dh"
  puts "INFO: DEFS -> $dh: [join $defs_lines {; }]"
}
app config -name $app -add compiler-misc $misc
# PLAT_ARENA: model/src takes its memory from the static block of main_<a|f>.c (model/src/plat.h)
app config -name $app -add define-compiler-symbols PLAT_ARENA
app config -name $app -add define-compiler-symbols "BUILD_OPT=[string range $opt 1 end]"
app config -name $app -add libraries m
app config -name $app -add linker-misc "-Wl,--defsym=_STACK_SIZE=[dict get $A STACK] -Wl,--defsym=_HEAP_SIZE=[dict get $A HEAP]"
app build -name $app
set elf [file join $ws $app Release $app.elf]
if {![file exists $elf]} {
  set elf [lindex [glob -nocomplain [file join $ws $app * $app.elf]] 0]
}
if {$elf eq "" || ![file exists $elf]} { error "ELF of $app not found after build" }
puts "INFO: ELF $elf"

if {[dict get $A RUN] != 1} {
  puts "INFO: RUN=0, not downloading. To run: RUN=1 with the board in JTAG boot mode, terminal 115200 8N1."
  return
}

# --- JTAG: PL, PS init, download, run ---------------------------------------------------
# UNVERIFIED: target filter strings as in the Vitis-generated debugger scripts; location of ps7_init.tcl and of the
# bitstream inside the platform.
set ps7_init [lindex [glob -nocomplain [file join $ws $plat * ps7_init.tcl] \
                                       [file join $ws $plat * * ps7_init.tcl] \
                                       [file join $ws $plat * * * ps7_init.tcl]] 0]
if {$ps7_init eq ""} { error "ps7_init.tcl not found under the platform" }
set bit [dict get $A BIT]
if {$bit eq ""} {
  set bit [lindex [glob -nocomplain [file join [file dirname $ps7_init] *.bit]] 0]
}
if {$bit eq "" || ![file exists $bit]} { error "bitstream not found; pass BIT=<file.bit>" }

connect
targets -set -nocase -filter {name =~ "APU*"}
rst -system
after 2000
# the IPs are in the PL: program it before the PS touches the GP0 windows
targets -set -nocase -filter {name =~ "xc7z020*"}
fpga -file $bit
targets -set -nocase -filter {name =~ "APU*"}
loadhw -hw $xsa -mem-ranges [list {0x40000000 0xbfffffff}] -regs
configparams force-mem-access 1
source $ps7_init
ps7_init
ps7_post_config
targets -set -nocase -filter {name =~ "*A9*#0"}
dow $elf
configparams force-mem-access 0
con
puts "INFO: program started; read the UART (115200 8N1). The log ends with 'SYS[string toupper $b] END'."
