#!/bin/sh
# make test, N4-0 part (hierarchy.md 5, G5 and G8). Run from model/ after make.
#   1. tools/romgen.py into build/gen and build/rom (events); the generated packages and ROM text must be
#      byte-identical to the committed ../rtl/gen (update them with "make rom" after an intended change)
#   2. tools/schedchk.py: schedule model against docs/spec/ip1calc.txt, s32 and t8
#   3. build/perm: column-order independence (G8) on m128, s32 and t8 with the ROM order
# Names and paths go to the programs in the environment, not as arguments (process-privacy.md).
set -e
rm -rf build/gen
CFG=cfg/rom.cfg pkg_dir=build/gen python3 -I -B tools/romgen.py
fail=0
for f in build/gen/*; do
  if ! cmp -s "$f" "../rtl/gen/${f##*/}"; then echo "rom: build/gen/${f##*/} differs from rtl/gen"; fail=1; fi
done
n=$(ls build/gen | wc -l); m=$(ls ../rtl/gen | wc -l)
[ "$n" = "$m" ] || { echo "rom: rtl/gen has $m files, generator writes $n"; fail=1; }
[ $fail = 0 ] && echo "rom: PASS ($n generated files equal rtl/gen)" || { echo "rom: FAIL"; exit 1; }
python3 -I -B tools/schedchk.py
for c in m128 s32 t8; do
  x=0; [ $c = m128 ] || x=1
  CODE=code/qc_$c.txt ORD=../rtl/gen/ldpc_rom_$c.txt PERM_EXTRA=$x ./build/perm > build/perm_$c.txt
  tail -2 build/perm_$c.txt | sed "s/^/$c: /"
done
