#!/bin/sh
# Host test of the N5 system programs (called by `make test`), docs/spec/system.md 9.1. One process at a
# time. Logs in build/logs/. Settings are environment variables (process-privacy.md). Last line:
# SYSHOST RESULT: PASS|FAIL.
#   A1  build A, t8, 4 extra noisy conditions + 2 board conditions, masks 0 1 3 7, fmt 1 2, batch sizes 1 2 3 7,
#       ITER_MAX 20 5 1 63, ET 1 0 2, wait poll/irq alternate, HCHG_TH 3: PASS, decoder failures present
#   A2  build A, s32: PASS               A3  build A, m128 (2 conditions, 8 frames): PASS
#   A4  build A, m128, out_info 1: PASS  A5  -m32 build of A1: every non-timing line equal
#   F1  build F, t8, noisy conditions: max_fe, stop, zero_cw, ET 0/1/2, ITER_MAX, wait alternate, long run: PASS,
#       frame errors and undetected frames present, at least one max_fe end and one stopped run
#   F2  build F, s32 and m128 short runs: PASS          F3  -m32 build of F1: every non-timing line equal
#   N1..N7 negative: missing flush, missing invalidate, one flipped hard bit (exactly 1 mismatch), hardware
#       with another code (HW mismatch), IP2 without IP1 (settings error), fer BE + 1 (one mismatch per run),
#       fer seed bit flipped on the bus (every replay MISMATCH)
#   X   Xilinx syntax check of the board files (make prerequisite)
set -u
cd "$(dirname "$0")" || exit 1
L=build/logs
mkdir -p "$L"
items=0
fail=0
ok() { items=$((items + 1)); echo "PASS: $*"; }
bad() { items=$((items + 1)); fail=$((fail + 1)); echo "FAIL: $*"; }
res() { tr -d '\r' < "$2" | sed -n "s/^RESULT.* $1=\([^ ]*\).*/\1/p" | tail -1; }
strip_t() { grep -v -E '^(BUILD|PLAT|RUN|TSPLIT|SPLIT|FTAB) ' "$1" | sed -e 's/ ticks=[0-9]*//g' -e 's/ run_ticks=[0-9]*//g'; }

M=../../../model/code
export SYS_TLC=../../../data/params/tlc_cui2021.txt SYS_WAIT_SCALE=100000
XCH="0:1:260/2:7:215/1:1:220/2:3:160"

# run <log> <binary> : environment already exported by the caller (subshell)
run() { timeout 1200 ./build/$2 > $L/$1.log 2>&1; echo $? > $L/$1.rc; }

echo "== A1 build A t8"
( export SYS_CODE=$M/qc_t8.txt SYS_XCH=$XCH SA_CONDS=6,7,8,9,2,5 SA_NF=24 SA_NCW=1,2,3,7 SA_ITERS=20,5,1,63 \
    SA_ET=1,0,2 SA_WAIT=2 SA_HCHG_TH=3; run a1 ta )
nfail=$(sed -n 's/^CHECK .* dec_fail=\([0-9]*\).*/\1/p' $L/a1.log | awk '{s += $1} END {print s + 0}')
nirq=$(grep -c '^CALL .*ip=dec.*wait=irq.* irq=1' $L/a1.log)
nskip=$(grep -c '^SKIP' $L/a1.log)
[ "$(cat $L/a1.rc)" = 0 ] && [ "$(res result $L/a1.log)" = PASS ] && [ "$(res cw $L/a1.log)" = 816 ] && [ "$nfail" -gt 0 ] &&
  [ "$nirq" -gt 0 ] && [ "$nskip" = 2 ] &&
  ok "A1: cw $(res cw $L/a1.log), checks $(res checks $L/a1.log), decoder failures $nfail, irq waits $nirq, fmt-1 skips $nskip" ||
  bad "A1: rc $(cat $L/a1.rc) result $(res result $L/a1.log) cw $(res cw $L/a1.log) fail $nfail irq $nirq skip $nskip"

echo "== A2 build A s32"
( export SYS_CODE=$M/qc_s32.txt SYS_XCH=$XCH SA_CONDS=6,9,5 SA_NF=10 SA_NCW=1,4,5 SA_ITERS=20,8 SA_ET=1,2; run a2 ta )
[ "$(cat $L/a2.rc)" = 0 ] && [ "$(res result $L/a2.log)" = PASS ] && [ "$(res cw $L/a2.log)" = 180 ] &&
  ok "A2: cw $(res cw $L/a2.log)" || bad "A2: rc $(cat $L/a2.rc) cw $(res cw $L/a2.log)"

echo "== A3 build A m128"
( export SYS_CODE=$M/qc_m128.txt SA_CONDS=2,5 SA_NF=8 SA_NCW=3,5; run a3 ta )
[ "$(cat $L/a3.rc)" = 0 ] && [ "$(res result $L/a3.log)" = PASS ] && [ "$(res cw $L/a3.log)" = 96 ] &&
  ok "A3: cw $(res cw $L/a3.log)" || bad "A3: rc $(cat $L/a3.rc) cw $(res cw $L/a3.log)"

echo "== A4 build A m128 out_info"
( export SYS_CODE=$M/qc_m128.txt SA_CONDS=5 SA_MASKS=1,7 SA_FMTS=2 SA_NF=6 SA_NCW=2,4 SA_OUTINFO=1; run a4 ta )
[ "$(cat $L/a4.rc)" = 0 ] && [ "$(res result $L/a4.log)" = PASS ] && [ "$(res cw $L/a4.log)" = 12 ] &&
  ok "A4: cw $(res cw $L/a4.log)" || bad "A4: rc $(cat $L/a4.rc) cw $(res cw $L/a4.log)"

echo "== A5 -m32"
( export SYS_CODE=$M/qc_t8.txt SYS_XCH=$XCH SA_CONDS=6,7,8,9,2,5 SA_NF=24 SA_NCW=1,2,3,7 SA_ITERS=20,5,1,63 \
    SA_ET=1,0,2 SA_WAIT=2 SA_HCHG_TH=3; run a5 ta32 )
strip_t $L/a1.log > build/a1.s
strip_t $L/a5.log > build/a5.s
[ "$(cat $L/a5.rc)" = 0 ] && grep -q '^BUILD .*ptr_bits=32' $L/a5.log && cmp -s build/a1.s build/a5.s &&
  ok "A5: 32-bit build, non-timing lines equal to A1" || bad "A5: rc $(cat $L/a5.rc) or log differs"

echo "== F1 build F t8"
( export SYS_CODE=$M/qc_t8.txt SYS_XCH=$XCH SF_CONDS=6,7,8,9,5 SF_RUNS=6 SF_NFR=60,40,80,25,50,30 SF_MAXFE=0,3,0,0,5,0 \
    SF_STOP=0,0,6,0,0,0 SF_ZERO=0,0,0,1,0,0 SF_ITERS=20,5,63,1,10,20 SF_ET=1,2,0,1,1,2 SF_WAIT=2 SF_LONG_NFR=200 \
    SF_LONG_MAXFE=20; run f1 tf )
nfe=$(sed -n 's/^FRUN .* fe=\([0-9]*\) .*/\1/p' $L/f1.log | awk '{s += $1} END {print s + 0}')
nud=$(sed -n 's/^FRUN .* undet=\([0-9]*\) .*/\1/p' $L/f1.log | awk '{s += $1} END {print s + 0}')
nmfe=$(grep -c '^FRUN .* nfr=40 max_fe=3 .* fe=3 ' $L/f1.log)
nstop=$(grep '^FRUN .* stop=6 ' $L/f1.log | grep -vc ' frames=80 ')
nmatch=$(grep -c '^FCHK .*result=match' $L/f1.log)
nlong=$(grep -c '^FLONG' $L/f1.log)
[ "$(cat $L/f1.rc)" = 0 ] && [ "$(res result $L/f1.log)" = PASS ] && [ "$nmatch" = 30 ] && [ "$nfe" -gt 0 ] && [ "$nud" -gt 0 ] &&
  [ "$nmfe" -gt 0 ] && [ "$nstop" = 5 ] && [ "$nlong" = 5 ] &&
  ok "F1: replayed runs $nmatch, frames $(res frames_replayed $L/f1.log), frame errors $nfe, undetected $nud, max_fe ends $nmfe, stopped $nstop, long $nlong" ||
  bad "F1: rc $(cat $L/f1.rc) match $nmatch fe $nfe undet $nud mfe $nmfe stop $nstop long $nlong"

echo "== F2 build F s32, m128"
( export SYS_CODE=$M/qc_s32.txt SYS_XCH=$XCH SF_CONDS=6,8 SF_RUNS=2 SF_NFR=20,12 SF_MAXFE=0,2 SF_STOP=0,3; run f2 tf )
( export SYS_CODE=$M/qc_m128.txt SF_CONDS=2,5 SF_RUNS=1 SF_NFR=6; run f2m tf )
[ "$(cat $L/f2.rc)" = 0 ] && [ "$(res result $L/f2.log)" = PASS ] && [ "$(grep -c '^FCHK .*match' $L/f2.log)" = 4 ] &&
  [ "$(cat $L/f2m.rc)" = 0 ] && [ "$(res result $L/f2m.log)" = PASS ] && [ "$(grep -c '^FCHK .*match' $L/f2m.log)" = 2 ] &&
  ok "F2: s32 4 runs, m128 2 runs replayed" || bad "F2: s32 rc $(cat $L/f2.rc), m128 rc $(cat $L/f2m.rc)"

echo "== F3 -m32"
( export SYS_CODE=$M/qc_t8.txt SYS_XCH=$XCH SF_CONDS=6,7,8,9,5 SF_RUNS=6 SF_NFR=60,40,80,25,50,30 SF_MAXFE=0,3,0,0,5,0 \
    SF_STOP=0,0,6,0,0,0 SF_ZERO=0,0,0,1,0,0 SF_ITERS=20,5,63,1,10,20 SF_ET=1,2,0,1,1,2 SF_WAIT=2 SF_LONG_NFR=200 \
    SF_LONG_MAXFE=20; run f3 tf32 )
strip_t $L/f1.log > build/f1.s
strip_t $L/f3.log > build/f3.s
[ "$(cat $L/f3.rc)" = 0 ] && cmp -s build/f1.s build/f3.s && ok "F3: 32-bit build, non-timing lines equal to F1" ||
  bad "F3: rc $(cat $L/f3.rc) or log differs"

echo "== N negative tests (each must FAIL with its own evidence)"
( export SYS_CODE=$M/qc_t8.txt SA_CONDS=5 SA_MASKS=1 SA_NF=6 SYS_FAULT=noflush; run n1 ta )
[ "$(cat $L/n1.rc)" = 1 ] && [ "$(res result $L/n1.log)" = FAIL ] && grep -q '^MIS what=dec_hard' $L/n1.log &&
  ok "N1 missing flush: FAIL, mismatches $(res mismatches $L/n1.log), errors $(res errors $L/n1.log)" || bad "N1 missing flush not detected"
( export SYS_CODE=$M/qc_t8.txt SA_CONDS=5 SA_MASKS=7 SA_FMTS=2 SA_NF=6 SYS_FAULT=noinval; run n2 ta )
[ "$(cat $L/n2.rc)" = 1 ] && [ "$(res result $L/n2.log)" = FAIL ] && grep -q '^MIS what=enc_cw' $L/n2.log &&
  ok "N2 missing invalidate: FAIL, mismatches $(res mismatches $L/n2.log)" || bad "N2 missing invalidate not detected"
( export SYS_CODE=$M/qc_t8.txt SA_CONDS=5 SA_MASKS=1 SA_NF=6 SA_NCW=3 SYS_FAULT=flipdec; run n3 ta )
[ "$(cat $L/n3.rc)" = 1 ] && [ "$(res mismatches $L/n3.log)" = 1 ] && [ "$(res errors $L/n3.log)" = 0 ] &&
  grep -q '^MIS what=dec_hard got=0 want=1' $L/n3.log &&
  ok "N3 flipped hard bit: exactly 1 mismatch (dec_hard frame 0, 1 bit)" || bad "N3 flipped bit: mismatches $(res mismatches $L/n3.log)"
( export SYS_CODE=$M/qc_t8.txt SYS_HWCODE=$M/qc_s32.txt SA_NF=2; run n4 ta )
[ "$(cat $L/n4.rc)" = 1 ] && grep -q '^HW ip=dec .*status=mismatch' $L/n4.log && [ "$(res cw $L/n4.log)" = 0 ] &&
  ok "N4 hardware code differs: HW mismatch, no run" || bad "N4 hardware code check"
( export SYS_CODE=$M/qc_t8.txt SA_MASKS=2 SA_NF=2; run n5 ta )
[ "$(cat $L/n5.rc)" = 1 ] && grep -q '^ERROR what=mask_ip2_without_ip1' $L/n5.log && ok "N5 IP2 without IP1 rejected" ||
  bad "N5 mask check"
( export SYS_CODE=$M/qc_t8.txt SYS_XCH=$XCH SF_CONDS=6 SF_RUNS=3 SF_NFR=20 SYS_FAULT=fer_be; run n6 tf )
[ "$(cat $L/n6.rc)" = 1 ] && [ "$(res mismatches $L/n6.log)" = 3 ] && [ "$(grep -c '^MIS what=be ' $L/n6.log)" = 3 ] &&
  ok "N6 fer BE + 1: 3 mismatches (be, one per run)" || bad "N6 fer counter fault: mismatches $(res mismatches $L/n6.log)"

( export SYS_CODE=$M/qc_t8.txt SYS_XCH=$XCH SF_CONDS=6 SF_RUNS=2 SF_NFR=30 SYS_FAULT=ferseed; run n7 tf )
[ "$(cat $L/n7.rc)" = 1 ] && [ "$(res mismatches $L/n7.log)" -gt 0 ] && [ "$(grep -c 'result=MISMATCH' $L/n7.log)" = 2 ] &&
  ok "N7 seed written to fer differs from the replayed seed: both runs MISMATCH" || bad "N7 seed fault: mismatches $(res mismatches $L/n7.log)"

echo "== X Xilinx syntax"
[ -f build/xilsyntax.ok ] && ok "board files (hal_xil.c, drivers, programs, bplat_xil.c) -fsyntax-only -Werror with stub BSP headers" ||
  bad "Xilinx syntax"

echo "SYSHOST items=$items fail=$fail"
echo "SYSHOST RESULT: $([ $fail -eq 0 ] && echo PASS || echo FAIL)"
[ $fail -eq 0 ]
