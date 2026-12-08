#!/usr/bin/env bash
# Questa compile and run for module testbenches.
#
#   export T=<name>; ./sim/run.sh   compile and run every run of sim/tests/<name>.cfg
#   ./sim/run.sh quick              quick tier: only the runs marked "q" in every cfg
#   ./sim/run.sh all                all runs of all tests in sim/tests/*.cfg
#   ./sim/run.sh list               list test names
#   ./sim/run.sh lint               vlog/vopt -lint=full of every RTL file (rtl/), one line
#                                   LINT: files=<n> tops=<n> warnings=<n> errors=<n>
#
# Copied from progress/2_llm-pim-soc/sim/run.sh (git f2b7919, 2026-11-23) in nand-ecc-subsystem N4-0
# (2026-11-30). Changes: the DPI golden sources (MODEL_C: model/src files of this project used by
# gapi.c, and tb/dpi/gdpi.c), -lm for the default DPI build, a private temporary directory per
# invocation that is removed at exit (tool temp files do not stay behind), the lint subcommand, and
# the example names in these comments. The run mechanics (argument files, T in the environment,
# expect rules, tiers, flock) are unchanged.
#
# Process privacy (.claude/rules/process-privacy.md): no project, module or test
# name appears on a command line. The test name comes in the environment
# variable T, never as an argument. Each test runs in sim/<name>/ (own work
# library); the script changes into that directory and starts the tools with
# argument files only: "vlog -f c.f", "vopt -f o.f" and "vsim -f r.f" (top,
# generics, plusargs, log and -do macro are inside the files). Elaboration is
# an explicit vopt into the generic design name "opt": when vsim starts vopt by
# itself, the child vopt shows the top module name on its command line. The
# vopt transcript is prefixed with "# " and put in front of r.log, so that
# elaboration errors count like simulator errors. DPI C sources are not given
# to vlog (its auto-compile passes the absolute work library path to gcc):
# the script builds dpi.so with Questa's gcc from a response file
# ("gcc @g.f", relative paths) and vsim loads it with "-sv_lib dpi". Every
# path in c.f, g.f and r.f
# is relative to sim/<name>/ (../../rtl, ../../tb, ../../model), so that the
# C compiler that vlog starts for DPI sources sees no project path either. The
# simulator log of a run is r.log, copied to <label>.log by shell redirection.
# The full transcript (compile + every run) is sim/<name>/run.log, one line per
# run is appended to sim/<name>/summary.txt and printed. quick / all run the
# tests strictly sequentially, print one final line
#   REGRESSION: tier=<tier> runs=<n> fails=<n> wall=<s>s
# and keep the whole transcript in sim/regression_<tier>.log.
# Start the script with a relative path from the project directory
# ("./sim/run.sh"), so that its own command line shows no project path.
#
# Test config (sim/tests/<name>.cfg, bash syntax):
#   TOP=tb_sync_fifo                       testbench top module
#   RTL_FILES="pkg/ldpc_pkg.sv gen/ldpc_code_pkg_t8.sv"   relative to $RTL_DIR
#   TB_FILES="common/tb_util_pkg.sv sync_fifo/tb_sync_fifo.sv"  relative to $TB_DIR
#   DPI=1                                  1: build dpi.so from the golden model C sources
#                                          (MODEL_C: model/src + tb/dpi/gdpi.c)
#   DPI_C="model/src/core.c ..."           optional (DPI=1): C sources of dpi.so
#                                          (relative to the project) instead of the
#                                          golden model + tb/dpi/gdpi.c; built with
#                                          the same flags plus DPI_DEFS and -I for
#                                          every directory of DPI_INC (relative to
#                                          the project), linked with -lm
#   NEED="model/build/rom/ev_t8_mix.txt"   files (relative to the project) that
#                                          must exist; missing -> compile FAIL with
#                                          a hint ("make test" in model/)
#   RUNS=( "label|vsim args|expect[|tier]" ... )
#     expect: pass          log has "TB_RESULT: PASS", no Error/Fatal lines
#             oor:<n>       as pass, but exactly <n> range assertion errors
#                           (Error lines whose message starts with a tag
#                           L<digit>_RANGE, any level) and no other Error lines
#             assert:<TAG>=<n>[,<TAG>=<n>...]
#                           as pass, but exactly <n> Error lines with each
#                           listed assertion tag, and the sum of the listed
#                           counts equals the number of all Error/Fatal lines
#             elab_fail:<pattern>  vsim must fail and the log must contain <pattern>
#     tier:   empty  run only by "all" (and by a single test)
#             q      also part of the quick tier
#   An assertion tag is the first word of the assertion message
#   ("# ** Error: L1_RANGE bfu: ..." has tag L1_RANGE).
#   vsim args are written to r.f one token per whitespace; they must not
#   contain quotes or spaces inside a token.
#
# Environment:
#   T         test name for a single-test run (sim/tests/$T.cfg).
#   RTL_DIR   RTL source root (default ../../rtl, i.e. <project>/rtl seen from
#             sim/<name>/). Used for mutation tests.
#   DPI_DIR   root of the DPI_C / DPI_INC paths seen from sim/<name>/ (default ../..,
#             the project); a copy of the C tree there is used for C mutation tests.
#   SIM_TAG   suffix of the run directory (sim/<name><SIM_TAG>), default empty.
#   ONLY      run only the runs whose label matches this regex.
#
# Only one simulation runs at a time: runs are sequential, and concurrent
# invocations of this script are serialized with flock on sim/.run.lock.
set -u -o pipefail

SIM_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PRJ=$(cd "$SIM_ROOT/.." && pwd)
R=$(cd "$PRJ/../.." && pwd)
# paths written into c.f, relative to the run directory sim/<name>/
RTL_DIR=${RTL_DIR:-../../rtl}
TB_DIR=../../tb
MODEL_DIR=../../model
SIM_TAG=${SIM_TAG:-}
DPI_DIR=${DPI_DIR:-../..}
ONLY=${ONLY:-.}

# golden model C (model/src, no file I/O; the files gapi.c needs) + DPI wrapper; flags as model/Makefile
MODEL_C=""
for _f in plat rng code enc dec_fix chan sense llr gapi; do MODEL_C+="$MODEL_DIR/src/$_f.c "; done
MODEL_C+="$TB_DIR/dpi/gdpi.c"
unset _f
DPI_CCFLAGS="-std=gnu99 -O2 -ffp-contract=off -I$MODEL_DIR/src"

# run counters of the current invocation (all tests)
N_RUNS=0
N_FAILS=0

usage() { sed -n '2,9p' "${BASH_SOURCE[0]}"; exit 2; }

# env.sh is not nounset-clean: source it with -u off. It sets umask 077 and a
# private TMPDIR; neither is changed here.
set +u
# shellcheck disable=SC1091
source "$R/scripts/env.sh" questa >/dev/null 2>&1 || { echo "env.sh questa failed"; exit 2; }
set -u
command -v vsim >/dev/null || { echo "vsim not found after env.sh"; exit 2; }
# private temporary directory of this invocation (inside env.sh's TMPDIR), removed at exit
RUN_TMP=$(mktemp -d "${TMPDIR:-/tmp}/r.XXXXXX") || { echo "mktemp failed"; exit 2; }
export TMPDIR=$RUN_TMP TMP=$RUN_TMP TEMP=$RUN_TMP
trap 'rm -rf "$RUN_TMP"' EXIT
# Questa's own gcc and svdpi.h for the DPI library (same compiler vlog would use)
MTI_HOME_DIR=$(cd "$(dirname "$(command -v vsim)")/.." && pwd)
DPI_GCC=$(ls -d "$MTI_HOME_DIR"/gcc-*-linux_x86_64/bin/gcc 2>/dev/null | head -1)
MTI_INC=$MTI_HOME_DIR/include
[[ -x $DPI_GCC ]] || DPI_GCC=gcc

# Number of Error/Fatal lines of log $2 (relative name) whose assertion
# message starts with a tag matching the extended regex $1.
count_tag() {
  grep -cE "^# \*\* (Error|Fatal)[^:]*: ($1)( |\$)" "$2"
}

# True if cfg $1 has at least one run of tier $2 (empty tier: any run).
has_tier() {
  local cfg=$1 tier=$2
  [[ -z $tier ]] && return 0
  local -a RUNS=()
  local TOP="" RTL_FILES="" TB_FILES="" DPI=0 NEED="" DPI_C="" DPI_INC="" DPI_DEFS=""
  # shellcheck disable=SC1090
  source "$cfg"
  local entry label args expect rtier
  for entry in "${RUNS[@]}"; do
    IFS='|' read -r label args expect rtier <<<"$entry"
    [[ ${rtier:-} == "$tier" ]] && return 0
  done
  return 1
}

# run_test <name> [tier]: tier empty = every run of the cfg. Runs inside
# sim/<name><SIM_TAG>/ and leaves the shell there.
run_test() {
  local name=$1 tier=${2:-}
  local cfg=$SIM_ROOT/tests/$name.cfg
  [[ -f $cfg ]] || { echo "no config for test '$name'"; N_FAILS=$((N_FAILS + 1)); return 2; }

  local TOP="" RTL_FILES="" TB_FILES="" DPI=0 NEED="" DPI_C="" DPI_INC="" DPI_DEFS=""
  local -a RUNS=()
  # shellcheck disable=SC1090
  source "$cfg"

  cd "$SIM_ROOT" || return 2
  mkdir -p "$name$SIM_TAG"
  cd "$name$SIM_TAG" || return 2
  : > run.log
  : > summary.txt

  # compile argument file
  {
    echo "-sv -lint -work work"
    echo "+incdir+$RTL_DIR"
    local f
    for f in $RTL_FILES; do echo "$RTL_DIR/$f"; done
    for f in $TB_FILES;  do echo "$TB_DIR/$f"; done
  } > c.f
  if [[ $DPI == 1 ]]; then
    {
      if [[ -n $DPI_C ]]; then
        echo "-shared -fPIC -std=gnu99 -O2 -ffp-contract=off $DPI_DEFS -I$MTI_INC"
        for f in $DPI_INC; do echo "-I$DPI_DIR/$f"; done
        for f in $DPI_C; do echo "$DPI_DIR/$f"; done
        echo "-lm"
      else
        echo "-shared -fPIC $DPI_CCFLAGS -I$MTI_INC"
        for f in $MODEL_C; do echo "$f"; done
        echo "-lm"
      fi
      echo "-o dpi.so"
    } > g.f
  fi

  echo "### $name: compile (RTL_DIR=$RTL_DIR)" | tee -a run.log
  local nf missing=""
  for nf in $NEED; do [[ -e $PRJ/$nf ]] || missing+=" $nf"; done
  if [[ -n $missing ]]; then
    echo "$name compile FAIL: missing$missing (run \"make test\" in model/)" | tee -a summary.txt | tee -a run.log
    N_RUNS=$((N_RUNS + 1))
    N_FAILS=$((N_FAILS + 1))
    return 1
  fi
  rm -rf work
  vlib work >>run.log 2>&1
  local t0=$SECONDS
  rm -f dpi.so
  if [[ $DPI == 1 ]] && ! "$DPI_GCC" @g.f >>run.log 2>&1; then
    echo "$name DPI compile FAIL (see sim/$name$SIM_TAG/run.log)" | tee -a summary.txt
    N_RUNS=$((N_RUNS + 1))
    N_FAILS=$((N_FAILS + 1))
    return 1
  fi
  if ! vlog -f c.f >>run.log 2>&1; then
    echo "$name compile FAIL (see sim/$name$SIM_TAG/run.log)" | tee -a summary.txt
    N_RUNS=$((N_RUNS + 1))
    N_FAILS=$((N_FAILS + 1))
    return 1
  fi
  echo "### $name: compile done in $((SECONDS - t0)) s" | tee -a run.log

  local fails=0 entry label args expect rtier
  for entry in "${RUNS[@]}"; do
    IFS='|' read -r label args expect rtier <<<"$entry"
    [[ $label =~ $ONLY ]] || continue
    [[ -n $tier && ${rtier:-} != "$tier" ]] && continue
    echo "### $name/$label: vsim $TOP $args (expect $expect)" | tee -a run.log
    # elaboration (generics) and run (plusargs) argument files
    local a
    {
      echo "-work work"
      echo "-j 1"
      echo "work.$TOP"
      echo "-o opt"
      for a in $args; do [[ $a == -[gG]* ]] && echo "$a"; done
    } > o.f
    {
      echo "-c"
      echo "-l r.log"
      echo "-onfinish exit"
      echo "opt"
      [[ $DPI == 1 ]] && echo "-sv_lib dpi"
      for a in $args; do [[ $a == -[gG]* ]] || echo "$a"; done
      echo "-do \"../common/batch.do\""
    } > r.f
    rm -f r.log o.log
    t0=$SECONDS
    local rc
    vopt -f o.f >o.log 2>&1
    rc=$?
    if [[ $rc == 0 ]]; then
      vsim -f r.f >/dev/null 2>&1
      rc=$?
      [[ -f r.log ]] || : > r.log
      { sed 's/^/# /' o.log; cat r.log; } > r.tmp && mv r.tmp r.log
    else
      sed 's/^/# /' o.log > r.log
    fi
    local dt=$((SECONDS - t0))
    cat r.log >>run.log
    cat r.log >"$label.log"

    local verdict=FAIL n_err n_range
    n_err=$(grep -cE '^# \*\* (Error|Fatal)' r.log)
    n_range=$(count_tag 'L[0-9]_RANGE' r.log)
    local detail=""
    case $expect in
      pass)
        [[ $rc == 0 && $n_err == 0 ]] && grep -q 'TB_RESULT: PASS' r.log && verdict=PASS ;;
      oor:*)
        local want=${expect#oor:}
        [[ $rc == 0 && $n_range == "$want" && $n_err == "$want" ]] \
          && grep -q 'TB_RESULT: PASS' r.log && verdict=PASS ;;
      assert:*)
        local spec=${expect#assert:} item tag want_n got sum=0 ok=1
        local -a items
        IFS=',' read -r -a items <<<"$spec"
        for item in "${items[@]}"; do
          tag=${item%%=*}
          want_n=${item#*=}
          if [[ ! $tag =~ ^[A-Z][A-Z0-9_]*$ || ! $want_n =~ ^[0-9]+$ ]]; then
            echo "bad assert item '$item' in $name/$label"
            ok=0
            continue
          fi
          got=$(count_tag "$tag" r.log)
          detail+=" $tag=$got"
          [[ $got == "$want_n" ]] || ok=0
          sum=$((sum + want_n))
        done
        [[ $ok == 1 && $rc == 0 && $n_err == "$sum" ]] \
          && grep -q 'TB_RESULT: PASS' r.log && verdict=PASS ;;
      elab_fail:*)
        local pat=${expect#elab_fail:}
        # pattern matched in the shell, not as a grep argument (it names modules)
        local logtxt
        logtxt=$(<r.log)
        [[ $rc != 0 && $logtxt == *"$pat"* ]] \
          && ! grep -q 'TB_RESULT' r.log && verdict=PASS ;;
      *) echo "unknown expect '$expect'" ;;
    esac
    local line
    line="$name/$label: $verdict (rc=$rc errors=$n_err RANGE=$n_range${detail} wall=${dt}s) $(grep -h 'CHECKS \[' r.log | sed 's/^# //' | tr '\n' ' ')"
    echo "$line" | tee -a summary.txt | tee -a run.log
    N_RUNS=$((N_RUNS + 1))
    [[ $verdict == PASS ]] || { fails=$((fails + 1)); N_FAILS=$((N_FAILS + 1)); }
  done
  return $((fails > 0))
}

# run_tier <quick|all>: every cfg (quick: only runs of tier q), one summary line.
run_tier() {
  local tname=$1 tier=""
  [[ $tname == quick ]] && tier=q
  local t_start c n
  t_start=$(date +%s.%N)
  cd "$SIM_ROOT" || return 2
  {
    echo "### regression tier=$tname started $(date '+%Y-%m-%d %H:%M:%S')"
    for c in "$SIM_ROOT"/tests/*.cfg; do
      n=${c##*/}
      n=${n%.cfg}
      has_tier "$c" "$tier" || continue
      run_test "$n" "$tier"
    done
    local wall
    wall=$(awk -v a="$t_start" -v b="$(date +%s.%N)" 'BEGIN { printf "%.1f", b - a }')
    echo "REGRESSION: tier=$tname runs=$N_RUNS fails=$N_FAILS wall=${wall}s"
    [[ $N_FAILS == 0 ]]
  } > >(tee "regression_$tname.log") 2>&1
  local rc=$? tee_pid=$!
  # let tee flush the transcript before the script exits
  wait "$tee_pid" 2>/dev/null
  return $rc
}

# run_lint: vlog -lint=full of every RTL file and vopt -lint=full of every RTL module (default
# parameters) in sim/lint/. Generated code packages (rtl/gen, all named ldpc_code_pkg) are compiled
# one per library. Prints LINT: files=<n> tops=<n> warnings=<n> errors=<n>; fails on any warning.
run_lint() {
  cd "$SIM_ROOT" || return 2
  mkdir -p lint
  cd lint || return 2
  rm -rf work gen_* ./*.log
  local -a pk=() rt=() gn=()
  local f m nw ne ntop=0 i=0
  while IFS= read -r f; do pk+=("${f#"$PRJ"/rtl/}"); done < <(ls "$PRJ"/rtl/pkg/*.sv 2>/dev/null)
  while IFS= read -r f; do rt+=("${f#"$PRJ"/rtl/}"); done < <(ls "$PRJ"/rtl/l*/*.sv 2>/dev/null)
  while IFS= read -r f; do gn+=("${f#"$PRJ"/rtl/}"); done < <(ls "$PRJ"/rtl/gen/*.sv 2>/dev/null)
  vlib work >run.log 2>&1
  # modules that import ldpc_code_pkg (dec_rom, dec_ctrl) are linted with the main code m128 (N4-4)
  { echo "-sv -lint=full -work work"; echo "+incdir+../../rtl"
    for f in "${pk[@]}" gen/ldpc_code_pkg_m128.sv "${rt[@]}"; do echo "../../rtl/$f"; done; } > c.f
  vlog -f c.f >vlog.log 2>&1 || echo "** Error: vlog failed" >>vlog.log
  : > vopt.log
  for f in "${rt[@]}"; do
    for m in $(sed -n 's/^module[[:space:]]\{1,\}\([A-Za-z_][A-Za-z0-9_]*\).*/\1/p' "$PRJ/rtl/$f"); do
      { echo "-work work"; echo "-lint=full"; echo "-j 1"; echo "work.$m"; echo "-o opt"; } > o.f
      echo "### vopt top $((ntop + 1))" >>vopt.log
      vopt -f o.f >>vopt.log 2>&1 || echo "** Error: vopt failed" >>vopt.log
      ntop=$((ntop + 1))
    done
  done
  for f in "${gn[@]}"; do
    i=$((i + 1))
    vlib "gen_$i" >>run.log 2>&1
    { echo "-sv -lint=full -work gen_$i"; for m in "${pk[@]}"; do echo "../../rtl/$m"; done; echo "../../rtl/$f"; } > c.f
    vlog -f c.f >>vlog.log 2>&1 || echo "** Error: vlog failed" >>vlog.log
  done
  nw=$(cat vlog.log vopt.log | grep -cE '^\*\* Warning')
  ne=$(cat vlog.log vopt.log | grep -cE '^\*\* (Error|Fatal)')
  cat vlog.log vopt.log >>run.log
  echo "LINT: files=$(( ${#pk[@]} + ${#rt[@]} + ${#gn[@]} )) tops=$ntop warnings=$nw errors=$ne (sim/lint/run.log)"
  [[ $nw == 0 && $ne == 0 ]]
}

exec 9>"$SIM_ROOT/.run.lock"
flock 9

case ${1:-} in
  lint) [[ $# -eq 1 ]] || usage; run_lint; exit $? ;;
  list) for c in "$SIM_ROOT"/tests/*.cfg; do n=${c##*/}; echo "${n%.cfg}"; done ;;
  quick|all) [[ $# -eq 1 ]] || usage; run_tier "$1"; exit $? ;;
  -h|--help) usage ;;
  "")
    [[ -n ${T:-} ]] || usage
    run_test "$T"; exit $? ;;
  *) echo "run.sh: test names are passed in the environment (export T=<name>), not as arguments"; exit 2 ;;
esac
