#!/bin/sh
# Host test sequence of the ARM baseline program (called by `make test`). One process at a time.
# Logs in build/logs/. Last line: HOSTTEST RESULT: PASS|FAIL.
#   1. committed expected values (../expect) equal a fresh generation (detects model/src changes that
#      the header does not follow)
#   2. expected values equal model/tools/fer on the same frames (fixed and float decoders: frame
#      errors, undetected, total iterations; BCH frame errors) -- an independent sequencing
#   3. t   (64-bit) all conditions and runs: exit 0, RESULT PASS, parser PASS, mismatches 0
#   4. t32 (-m32: 32-bit pointers, long, size_t) the same, and its log equals t's apart from timing
#   5. tc  corrupted expected values: exactly 9 mismatches, FAIL
#   6. tt  corrupted LLR table (hash kept): TAB status=corrupt, FAIL
#   7. tk  corrupted code text (hash kept): CODE status not ok, FAIL
#   8. ts  reduced frame counts and conditions (NF_MAX 20, NF_FLOAT_MAX 4, NF_BCH_MAX 5, COND_MASK 0x9)
#   9. parser: truncated log INCOMPLETE, boot noise + earlier partial run PASS, tampered kernel time
#      INCOMPLETE, CSV rows
#  10. bplat_xil.c syntax check against stub BSP headers (make prerequisite)
#  11. XSCT script stub check (tclsh)
#  12. stack usage of the -m32 build and arena use (informational, build/logs/stack.txt)
set -u
cd "$(dirname "$0")" || exit 1
L=build/logs
P="python3 -I ../tools/parse_log.py"
mkdir -p "$L"
items=0
fail=0
ok() { items=$((items + 1)); echo "PASS: $*"; }
bad() { items=$((items + 1)); fail=$((fail + 1)); echo "FAIL: $*"; }
field() { sed -n "s/.* $1=\([^ ]*\).*/\1/p" | tail -1; }

echo "== 1. expected values up to date"
mkdir -p build/expn
if CFG=../tools/nb.cfg out=build/expn/exp_nb.h sum=build/expn/exp_nb.sum ./build/gen > $L/gen.log 2>&1 &&
   cmp -s build/expn/exp_nb.h ../expect/exp_nb.h && cmp -s build/expn/exp_nb.sum ../expect/exp_nb.sum; then
  ok "exp_nb.h and exp_nb.sum equal a fresh generation"
else
  bad "exp_nb.h differs from a fresh generation (run: make gen, review the diff)"
fi

echo "== 2. expected values against model/tools/fer"
rm -f build/fer_h.out build/fer_s.out
CFG=../tools/fer_h.cfg out=build/fer_h.out ./build/fer > $L/fer_h.log 2>&1
CFG=../tools/fer_s.cfg out=build/fer_s.out ./build/fer > $L/fer_s.log 2>&1
FC_SUM=../expect/exp_nb.sum FC_FER="build/fer_h.out build/fer_s.out" python3 -I ../tools/fercmp.py > $L/fercmp.log 2>&1
sed 's/^/   /' $L/fercmp.log
grep -q 'FERCMP RESULT: PASS' $L/fercmp.log && [ "$(grep -c '^FERCMP c=.* PASS$' $L/fercmp.log)" = 6 ] &&
  ok "6 conditions: fer frame errors, undetected, iterations (fix, float) and BCH frame errors equal" || bad "fer cross-check"

run_main() { # name binary expect_rc expect_result
  ./build/$2 > $L/$1.log 2>&1
  rc=$?
  $P $L/$1.log > $L/$1.parse 2>&1
  pl=$(grep '^PARSE' $L/$1.parse)
  echo "   $pl"
  if [ $rc -eq $3 ] && grep -q "^RESULT .*result=$4" $L/$1.log && echo "$pl" | grep -q "result=$4"; then
    ok "$1 rc=$rc result=$4"
  else
    bad "$1 rc=$rc (want $3), expected result=$4"; grep -E '^PROBLEM' $L/$1.parse
  fi
}
strip_t() { grep -v -E '^(CLK|OVH|MEM|KERN|RUN|DEC|BUILD|PLAT) ' "$1"; }

echo "== 3-4. full runs (64-bit, -m32)"
run_main t t 0 PASS
n=$(grep -c '^CHECK' $L/t.log)
cmp=$(sed -n 's/^CHECK .* compared=\([0-9]*\).*/\1/p' $L/t.log | awk '{s += $1} END {print s}')
[ "$(field mismatches < $L/t.parse)" = 0 ] && [ "$(field conds < $L/t.parse)" = 6 ] && [ "$n" = 21 ] &&
  ok "t: 6 conditions, $n CHECK lines, $cmp frame comparisons, mismatches 0" || bad "t: mismatch, condition or CHECK count ($n)"
run_main t32 t32 0 PASS
strip_t $L/t.log > build/t.s
strip_t $L/t32.log > build/t32.s
grep -q '^BUILD .*ptr_bits=32' $L/t32.log && [ "$(field mismatches < $L/t32.parse)" = 0 ] && cmp -s build/t.s build/t32.s &&
  ok "t32: 32-bit build, mismatches 0, every non-timing line equal to the 64-bit log" || bad "t32: not 32-bit, mismatches, or log differs"

echo "== 5. corrupted expected values"
run_main tc tc 1 FAIL
[ "$(field mismatches < $L/tc.parse)" = 9 ] && [ "$(grep -c '^MIS ' $L/tc.log)" = 9 ] &&
  ok "tc: 9 mismatches (fix hash/iterations/syndrome x runs E and P, float hash, BCH flag x whole and steps)" ||
  bad "tc: mismatches $(field mismatches < $L/tc.parse)"

echo "== 6. corrupted LLR table"
run_main tt tt 1 FAIL
grep -q '^TAB c=S1 .*status=corrupt' $L/tt.log && [ "$(grep -c 'status=corrupt' $L/tt.log)" = 1 ] &&
  ok "tt: TAB c=S1 status=corrupt (only that table), errors $(field errors < $L/tt.parse), mismatches $(field mismatches < $L/tt.parse)" ||
  bad "tt: table check"

echo "== 7. corrupted code text"
run_main tk tk 1 FAIL
grep -q '^CODE .*status=\(corrupt\|parse_error\)' $L/tk.log &&
  ok "tk: $(grep '^CODE' $L/tk.log | sed 's/.*status=/CODE status=/')" || bad "tk: code check"

echo "== 8. reduced frame counts"
run_main ts ts 0 PASS
grep -q '^COND i=0 c=H1 .*nf=20 nf_float=4 nf_bch=5' $L/ts.log && grep -q '^COND i=3 c=S1 .*nf=20 nf_float=4 nf_bch=0' $L/ts.log &&
  [ "$(grep -c '^COND' $L/ts.log)" = 2 ] && grep -q '^CHECK c=H1 run=B what=bch compared=10 ' $L/ts.log &&
  ok "ts: conditions 0 and 3 only, 20 / 4 / 5 frames" || bad "ts: frame-count options"

echo "== 9. parser"
head -n 30 $L/t.log > build/trunc.log
$P build/trunc.log > $L/p_trunc.log 2>&1
[ $? -eq 2 ] && ok "parser: truncated log INCOMPLETE" || bad "parser: truncated log"
{ printf 'Xilinx First Stage Boot Loader\r\nLDPCBASE BEGIN fmt=1\r\nBUILD plat=xil\r\n'; cat $L/t.log; } > build/noise.log
$P build/noise.log > $L/p_noise.log 2>&1
[ $? -eq 0 ] && ok "parser: boot noise and earlier partial run ignored" || bad "parser: noise log"
sed '0,/^KERN c=S2 run=P k=dec_iter calls=\([0-9]*\) ticks=\([0-9]*\)/s//KERN c=S2 run=P k=dec_iter calls=\1 ticks=1\2/' $L/t.log > build/tamper.log
$P build/tamper.log > $L/p_tamper.log 2>&1
[ $? -eq 2 ] && grep -q 'KERN ticks sum' $L/p_tamper.log && ok "parser: tampered kernel time INCOMPLETE" || bad "parser: tamper"
$P --csv build/k.csv $L/t.log $L/t32.log > $L/p_csv.log 2>&1
nk=$(($(wc -l < build/k.csv) - 1))
nkern=$(grep -c '^KERN' $L/t.log)
[ "$nk" -eq $((2 * nkern)) ] && ok "parser: CSV rows $nk" || bad "parser: CSV rows $nk (want $((2 * nkern)))"

echo "== 10. bplat_xil.c syntax (stub BSP headers)"
[ -f build/xilsyntax.ok ] && ok "bplat_xil.c compiles with -fsyntax-only -Werror" || bad "bplat_xil.c syntax"

echo "== 11. XSCT stub check"
if command -v tclsh > /dev/null 2>&1; then
  tclsh stub_check.tcl > $L/stub.log 2>&1
  grep -q 'STUBCHECK RESULT: PASS' $L/stub.log && ok "xsct_build.tcl stub check ($(grep -c '^STUB scenario' $L/stub.log) scenarios)" ||
    { bad "xsct_build.tcl stub check"; grep 'result=FAIL' $L/stub.log; }
else
  echo "SKIP: no tclsh"
fi

echo "== 12. stack and arena (-m32, informational)"
./build/tsu > $L/tsu.log 2>&1
sort -t'	' -k2 -n -r build/su/*.su 2> /dev/null | head -n 15 > $L/stack.txt
echo "   top frames (build/logs/stack.txt):"
head -n 6 $L/stack.txt | sed 's/^/     /'
echo "   $(grep '^MEM' $L/tsu.log)"

echo "HOSTTEST items=$items fail=$fail"
echo "HOSTTEST RESULT: $([ $fail -eq 0 ] && echo PASS || echo FAIL)"
[ $fail -eq 0 ]
