#!/bin/sh
# Generate the test vector sets into ../data/vec (not committed) and check them against the committed
# checksums ../data/scripts/vec.sha256. Run from model/ after make. VEC_UPDATE=1 rewrites the checksum
# file instead (only after an intended change of the generator or the golden model; review the diff).
set -e
mkdir -p ../data/vec
rm -f ../data/vec/*.txt
CFG=cfg/vec.cfg ./build/vgen
cd ../data/vec
if [ "${VEC_UPDATE:-0}" = 1 ]; then
  sha256sum *.txt > ../scripts/vec.sha256
  echo "vec: checksums written ($(wc -l < ../scripts/vec.sha256) files)"
elif sha256sum -c --quiet ../scripts/vec.sha256; then
  echo "vec: PASS ($(wc -l < ../scripts/vec.sha256) files equal the committed checksums)"
else
  echo "vec: FAIL (generated files differ from data/scripts/vec.sha256)"; exit 1
fi
