# C model build. Serial only (shared server): no -j.
.NOTPARALLEL:
MAKEFLAGS += -j1

CC      ?= gcc
CFLAGS  ?= -O2 -g -Wall -Wextra -Wno-unused-parameter -ffp-contract=off
CORE_STD = -std=c99 -pedantic
TOOL_STD = -std=gnu99
B        = build

CORE = plat rng code enc dec_ref dec_fix chan sense llr bch policy gapi
CORE_O = $(addprefix $(B)/,$(addsuffix .o,$(CORE)))
HDRS = $(wildcard src/*.h) tools/io.h

all: $(B)/t $(B)/tg $(B)/tn4 $(B)/perm $(B)/fer $(B)/xdump $(B)/rtab $(B)/prof $(B)/dtr $(B)/pol $(B)/vgen

$(B):
	mkdir -p $(B)

$(B)/%.o: src/%.c $(HDRS) | $(B)
	$(CC) $(CORE_STD) $(CFLAGS) -c $< -o $@

$(B)/io.o: tools/io.c $(HDRS) | $(B)
	$(CC) $(TOOL_STD) $(CFLAGS) -c $< -o $@

$(B)/t: tests/t.c $(B)/io.o $(CORE_O)
	$(CC) $(TOOL_STD) $(CFLAGS) -o $@ tests/t.c $(B)/io.o $(CORE_O) -lm

# golden kernel-boundary API test (src/gapi.c, N3)
$(B)/tg: tests/tg.c $(B)/io.o $(CORE_O)
	$(CC) $(TOOL_STD) $(CFLAGS) -o $@ tests/tg.c $(B)/io.o $(CORE_O) -lm

# N4-0 golden additions (G1-G4, G6, G7, G9) and the column-order independence test (G8)
$(B)/tn4: tests/tn4.c $(B)/io.o $(CORE_O)
	$(CC) $(TOOL_STD) $(CFLAGS) -o $@ tests/tn4.c $(B)/io.o $(CORE_O) -lm

$(B)/perm: tests/perm.c $(CORE_O)
	$(CC) $(TOOL_STD) $(CFLAGS) -Isrc -o $@ tests/perm.c $(CORE_O) -lm

# test vector generator (data/README.md, N3)
$(B)/vgen: tools/vgen.c $(B)/io.o $(CORE_O)
	$(CC) $(TOOL_STD) $(CFLAGS) -o $@ tools/vgen.c $(B)/io.o $(CORE_O) -lm

$(B)/dexp.o: tools/dexp.c tools/dexp.h $(HDRS) | $(B)
	$(CC) $(TOOL_STD) $(CFLAGS) -c $< -o $@

$(B)/fer: tools/fer.c $(B)/io.o $(B)/dexp.o $(CORE_O)
	$(CC) $(TOOL_STD) $(CFLAGS) -o $@ tools/fer.c $(B)/io.o $(B)/dexp.o $(CORE_O) -lm

# read retry policy Monte Carlo
$(B)/pol: tools/pol.c $(B)/io.o $(CORE_O)
	$(CC) $(TOOL_STD) $(CFLAGS) -o $@ tools/pol.c $(B)/io.o $(CORE_O) -lm

# N2b mechanism probe (experimental decoder variants, tools/dexp.c)
$(B)/dtr: tools/dtr.c $(B)/io.o $(B)/dexp.o $(CORE_O)
	$(CC) $(TOOL_STD) $(CFLAGS) -o $@ tools/dtr.c $(B)/io.o $(B)/dexp.o $(CORE_O) -lm

$(B)/xdump: tools/xdump.c $(B)/io.o $(CORE_O)
	$(CC) $(TOOL_STD) $(CFLAGS) -o $@ tools/xdump.c $(B)/io.o $(CORE_O) -lm

$(B)/rtab: tools/rtab.c $(B)/io.o $(CORE_O)
	$(CC) $(TOOL_STD) $(CFLAGS) -o $@ tools/rtab.c $(B)/io.o $(CORE_O) -lm

$(B)/prof: tools/prof.c $(B)/io.o $(CORE_O)
	$(CC) $(TOOL_STD) $(CFLAGS) -o $@ tools/prof.c $(B)/io.o $(CORE_O) -lm

# external code matrices (data/third_party, fetched by data/scripts/fetch.sh) and alist exports
ext:
	cd .. && python3 -I data/scripts/c2_alist.py && python3 -I model/tools/qc2alist.py

# unit tests, golden API tests (tests/tg.c, tests/tn4.c), ROM/schedule/order tests (tools/n4.sh), fer determinism (two identical short runs), fixed-point
# cross-check against the independent Python implementation (tools/fixref.py), test vector reproduction
test: all
	CFG=test.cfg ./$(B)/t
	CFG=test.cfg ./$(B)/tg
	CFG=test.cfg ./$(B)/tn4
	sh tools/n4.sh
	sh tools/det.sh
	sh tools/xcheck.sh
	sh tools/vec.sh

# IP1 ROM packages and ROM text into ../rtl/gen (committed; make test checks they are up to date)
rom:
	CFG=cfg/rom.cfg python3 -I -B tools/romgen.py

# test vector sets into ../data/vec (not committed), checked against ../data/scripts/vec.sha256
vec: $(B)/vgen
	sh tools/vec.sh

clean:
	rm -rf $(B)

.PHONY: all ext test vec rom clean
