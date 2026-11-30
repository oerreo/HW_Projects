# Host build and test of the ARM baseline program (fpga/sw). Shared server: serial only, no -j.
#
#   make gen     the expected-value header (../expect/exp_nb.h and exp_nb.sum, committed) from the PC
#                generator; only after model/src or tools/nb.cfg changes
#   make bins    host builds of the board program
#   make test    bins + run.sh (last line: HOSTTEST RESULT: PASS|FAIL)
#   make clean
# Settings reach the generator through CFG files and environment variables, not arguments.
.NOTPARALLEL:
MAKEFLAGS += -j1

PROJ   := ../../..
MSRC   := $(PROJ)/model/src
MTOOL  := $(PROJ)/model/tools
SW     := ..
B      := build

CC     ?= gcc
# -ffp-contract=off and no fast-math: the float reference decoder is bit-identical to the PC only under
# these flags (the board build uses them too). PLAT_ARENA: model memory from one static block, as on the board.
BASE   := -O2 -ffp-contract=off -DPLAT_ARENA
WARN   := -Wall -Wextra -Wno-unused-parameter
CORE   := plat rng code enc dec_ref dec_fix chan sense llr bch policy gapi
SRC    := main bench out nbtab exp bplat_host
SRCDEP := $(wildcard $(SW)/src/*.h) $(wildcard $(SW)/expect/*.h) $(wildcard $(MSRC)/*.h)
INC    := -I$(SW)/src -I$(SW)/expect -I$(MSRC)
# 32-bit build: SSE math so that double is IEEE as on the ARM VFP (x87 would keep excess precision)
M32    := -m32 -msse2 -mfpmath=sse

objs = $(addprefix $(1)/m_,$(addsuffix .o,$(CORE))) $(addprefix $(1)/s_,$(addsuffix .o,$(SRC)))

.PHONY: all gen bins test clean
all: bins

$(B) $(B)/o64 $(B)/o32 $(B)/oc $(B)/ot $(B)/ok $(B)/os $(B)/su $(B)/expc $(B)/expt $(B)/expk $(B)/logs:
	mkdir -p $@

# ---------------- generator ----------------
$(B)/gen: $(SW)/tools/gen_expect.c $(SW)/src/nbtab.c $(MTOOL)/io.c $(addprefix $(MSRC)/,$(addsuffix .c,$(CORE))) $(SRCDEP) | $(B)
	$(CC) -std=gnu99 -O2 -ffp-contract=off -Wall -I$(SW)/src -I$(MTOOL) -I$(MSRC) -o $@ $(SW)/tools/gen_expect.c \
	    $(SW)/src/nbtab.c $(MTOOL)/io.c $(addprefix $(MSRC)/,$(addsuffix .c,$(CORE))) -lm

gen: $(B)/gen
	CFG=$(SW)/tools/nb.cfg ./$(B)/gen

# corrupted variants (negative tests): same generator, other outputs
$(B)/expc/exp_nb.h: $(B)/gen $(SW)/tools/nb.cfg | $(B)/expc
	CFG=$(SW)/tools/nb.cfg corrupt=1 out=$@ sum=$(B)/expc/exp_nb.sum ./$(B)/gen
$(B)/expt/exp_nb.h: $(B)/gen $(SW)/tools/nb.cfg | $(B)/expt
	CFG=$(SW)/tools/nb.cfg corrupt=2 out=$@ sum=$(B)/expt/exp_nb.sum ./$(B)/gen
$(B)/expk/exp_nb.h: $(B)/gen $(SW)/tools/nb.cfg | $(B)/expk
	CFG=$(SW)/tools/nb.cfg corrupt=3 out=$@ sum=$(B)/expk/exp_nb.sum ./$(B)/gen

# ---------------- host builds of the board program ----------------
# t: 64-bit. t32: -m32. tc: corrupted expected values. tt: corrupted table. tk: corrupted code text.
# ts: reduced frame counts and conditions (frame-count options). su: -m32 with -fstack-usage.
define flavour
$(B)/$(1)/m_%.o: $(MSRC)/%.c $(SRCDEP) | $(B)/$(1)
	$(CC) -std=c99 -pedantic $(BASE) $(WARN) $(2) -c $$< -o $$@
$(B)/$(1)/s_%.o: $(SW)/src/%.c $(SRCDEP) $(3) | $(B)/$(1)
	$(CC) -std=c99 -pedantic $(BASE) $(WARN) -Werror $(2) $(4) $(INC) -c $$< -o $$@
endef
$(eval $(call flavour,o64,,,))
$(eval $(call flavour,o32,$(M32),,))
$(eval $(call flavour,oc,,$(B)/expc/exp_nb.h,-I$(B)/expc))
$(eval $(call flavour,ot,,$(B)/expt/exp_nb.h,-I$(B)/expt))
$(eval $(call flavour,ok,,$(B)/expk/exp_nb.h,-I$(B)/expk))
$(eval $(call flavour,os,,,-DNF_MAX=20 -DNF_FLOAT_MAX=4 -DNF_BCH_MAX=5 -DCOND_MASK=0x9 -DRUN_MASK=0xF))
$(eval $(call flavour,su,$(M32) -fstack-usage,,))

$(B)/t: $(call objs,$(B)/o64)
	$(CC) -o $@ $^ -lm
$(B)/t32: $(call objs,$(B)/o32)
	$(CC) $(M32) -o $@ $^ -lm
$(B)/tc: $(call objs,$(B)/oc)
	$(CC) -o $@ $^ -lm
$(B)/tt: $(call objs,$(B)/ot)
	$(CC) -o $@ $^ -lm
$(B)/tk: $(call objs,$(B)/ok)
	$(CC) -o $@ $^ -lm
$(B)/ts: $(call objs,$(B)/os)
	$(CC) -o $@ $^ -lm
$(B)/tsu: $(call objs,$(B)/su)
	$(CC) $(M32) -o $@ $^ -lm

# model fer (cross-check of the expected values with the model's own simulator)
$(B)/fer:
	$(MAKE) -C $(PROJ)/model build/fer
	cp $(PROJ)/model/build/fer $@

# syntax check of the Xilinx platform file against stub BSP headers (no ARM compiler here; inline asm
# is not assembled by -fsyntax-only)
$(B)/xilsyntax.ok: $(SW)/src/bplat_xil.c $(SRCDEP) $(wildcard xilstub/*.h) | $(B)
	$(CC) -std=c99 -pedantic -Wall -Wextra -Werror -fsyntax-only -Ixilstub -I$(SW)/src $(SW)/src/bplat_xil.c
	touch $@

bins: $(B)/t $(B)/t32 $(B)/tc $(B)/tt $(B)/tk $(B)/ts $(B)/tsu $(B)/fer $(B)/xilsyntax.ok

test: $(B)/gen bins | $(B)/logs
	sh ./run.sh

clean:
	rm -rf $(B)
