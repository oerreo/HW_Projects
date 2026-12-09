#!/bin/sh
# lint.sh: Questa lint of the module reference shells (fpga/sys/src/*.v) over the RTL lists of filelist.tcl, with the
# same options as ./sim/run.sh lint (vlog -lint=full, vopt -lint=full -j 1). No arguments.
#
#   source <research>/scripts/env.sh questa; sh fpga/sys/test/lint.sh     (from the project directory)
#
# Work directory sim/bdl/ (simulation outputs, not committed), one library per (build, code) because every code
# package declares the same package name. RTL with -sv, shells as Verilog-2001. vopt elaborates each shell with
# the parameter sets create_project.tcl can pass. Tools are started with argument files only (c.f, o.f).
# Prints one BDLINT line per elaboration and "BDLINT: configs=<n> warnings=<n> errors=<n> (sim/bdl/run.log)";
# exit status 0 only with no warning and no error.
set -u
[ -f fpga/sys/filelist.tcl ] || { echo "lint.sh: start in the project directory"; exit 2; }
command -v vlog >/dev/null 2>&1 || { echo "lint.sh: vlog not found (source scripts/env.sh questa)"; exit 2; }
rm -rf sim/bdl
mkdir -p sim/bdl
cd sim/bdl || exit 2
: > run.log

# rtl-relative list of one build and code from filelist.tcl (tclsh reads the script on stdin)
rtl_list() {
  printf 'source ../../fpga/sys/filelist.tcl\nputs [join [sys_rtl_list %s %s] "\\n"]\n' "$1" "$2" | tclsh
}

nconf=0
# lib build code: compile the RTL list and the build's shells into library "lib"
compile() {
  lib=$1; b=$2; code=$3
  vlib "$lib" >>run.log 2>&1
  { echo "-sv -lint=full -work $lib"; echo "+incdir+../../rtl"
    rtl_list "$b" "$code" | sed 's|^|../../rtl/|'; } > c.f
  echo "### vlog $lib rtl" >>run.log
  vlog -f c.f >>run.log 2>&1 || echo "** Error: vlog failed ($lib rtl)" >>run.log
  { echo "-lint=full -work $lib"
    if [ "$b" = A ]; then echo ../../fpga/sys/src/ldpc_dec_bd.v; echo ../../fpga/sys/src/ldpc_enc_bd.v
    else echo ../../fpga/sys/src/fer_bd.v; fi; } > c.f
  echo "### vlog $lib shells" >>run.log
  vlog -f c.f >>run.log 2>&1 || echo "** Error: vlog failed ($lib shells)" >>run.log
}
# elab lib top [generics...]
elab() {
  lib=$1; top=$2; shift 2
  { echo "-work $lib"; echo "-lint=full"; echo "-j 1"; for g in "$@"; do echo "-G$g"; done
    echo "$lib.$top"; echo "-o opt$nconf"; } > o.f
  echo "### vopt $lib $top $*" >>run.log
  vopt -f o.f > v.log 2>&1 || echo "** Error: vopt failed" >> v.log
  cat v.log >>run.log
  w=$(grep -cE '^\*\* Warning' v.log); e=$(grep -cE '^\*\* (Error|Fatal)' v.log)
  echo "BDLINT lib=$lib top=$top generics=$(echo "$*" | tr ' ' ',') warnings=$w errors=$e"
  nconf=$((nconf + 1))
}

compile a_m128 A m128
elab a_m128 ldpc_dec_bd
elab a_m128 ldpc_enc_bd
elab a_m128 ldpc_dec_bd P=64 FCLK_MHZ=75
compile f_m128 F m128
elab f_m128 fer_bd
elab f_m128 fer_bd G=5 P=64
compile a_t8 A t8
elab a_t8 ldpc_dec_bd P=8
elab a_t8 ldpc_enc_bd
compile f_t8 F t8
elab f_t8 fer_bd P=8 G=2

nw=$(grep -cE '^\*\* Warning' run.log)
ne=$(grep -cE '^\*\* (Error|Fatal)' run.log)
echo "BDLINT: configs=$nconf warnings=$nw errors=$ne (sim/bdl/run.log)"
rm -f c.f o.f v.log
[ "$nw" = 0 ] && [ "$ne" = 0 ]
