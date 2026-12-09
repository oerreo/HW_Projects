# Host build and test of the N5 system programs (fpga/sys/sw), docs/spec/system.md 9.1. Shared server:
# serial only (no -j).
#
#   make bins    host builds: build/ta, build/tf (64-bit), build/ta32, build/tf32 (-m32), the Xilinx syntax
#                check of the board files against stub BSP headers
#   make test    bins + run.sh (last line: SYSHOST RESULT: PASS|FAIL)
#   make stub    Vivado / XSCT script check with stubbed commands (N5-2, stub_check.tcl; STUBCHECK RESULT)
#   make flcheck filelist.tcl against the regression RTL lists (N5-2, flcheck.py; FLCHECK RESULT)
#   make clean
# Run settings reach the programs through environment variables (run.sh), not arguments.
.NOTPARALLEL:
MAKEFLAGS += -j1

PROJ  := ../../..
MSRC  := $(PROJ)/model/src
SW0   := $(PROJ)/fpga/sw/src
EXPD  := $(PROJ)/fpga/sw/expect
SW    := ../sw
B     := build

CC    ?= gcc
BASE  := -O2 -ffp-contract=off
WARN  := -Wall -Wextra -Wno-unused-parameter
INC   := -I$(SW) -I. -I$(SW0) -I$(EXPD) -I$(MSRC)
M32   := -m32 -msse2 -mfpmath=sse
# model library (gapi: run-time channel tables of sysd_host.c only), N3 sources reused unchanged,
# system sources, host-only sources
MOD   := plat rng code enc dec_fix chan sense llr gapi
SW0S  := bplat_host out exp nbtab
SYSC  := drv sys_com
TST   := hal_host hal_cache ipm sysd_host
DEP   := $(wildcard $(SW)/*.h) $(wildcard *.h) $(wildcard $(SW0)/*.h) $(wildcard $(MSRC)/*.h) $(EXPD)/exp_nb.h

# objs <dir> <program sources> <build file>
objs = $(addprefix $(1)/m_,$(addsuffix .o,$(MOD))) $(addprefix $(1)/n_,$(addsuffix .o,$(SW0S))) \
       $(addprefix $(1)/s_,$(addsuffix .o,$(SYSC) $(2))) $(addprefix $(1)/t_,$(addsuffix .o,$(TST) $(3)))

.PHONY: all bins test clean stub flcheck
all: bins

$(B) $(B)/o64 $(B)/o32 $(B)/logs:
	mkdir -p $@

define flavour
$(B)/$(1)/m_%.o: $(MSRC)/%.c $(DEP) | $(B)/$(1)
	$(CC) -std=c99 -pedantic $(BASE) $(WARN) $(2) -c $$< -o $$@
$(B)/$(1)/n_%.o: $(SW0)/%.c $(DEP) | $(B)/$(1)
	$(CC) -std=c99 -pedantic $(BASE) $(WARN) $(2) $(INC) -c $$< -o $$@
$(B)/$(1)/s_%.o: $(SW)/%.c $(DEP) | $(B)/$(1)
	$(CC) -std=c99 -pedantic $(BASE) $(WARN) -Werror $(2) $(INC) -c $$< -o $$@
$(B)/$(1)/t_%.o: %.c $(DEP) | $(B)/$(1)
	$(CC) -std=gnu99 $(BASE) $(WARN) -Werror $(2) $(INC) -c $$< -o $$@
endef
$(eval $(call flavour,o64,))
$(eval $(call flavour,o32,$(M32)))

$(B)/ta: $(call objs,$(B)/o64,sys_a main_a,build_a)
	$(CC) -o $@ $^ -lm
$(B)/tf: $(call objs,$(B)/o64,sys_f main_f,build_f)
	$(CC) -o $@ $^ -lm
$(B)/ta32: $(call objs,$(B)/o32,sys_a main_a,build_a)
	$(CC) $(M32) -o $@ $^ -lm
$(B)/tf32: $(call objs,$(B)/o32,sys_f main_f,build_f)
	$(CC) $(M32) -o $@ $^ -lm

# board files against stub BSP headers (no ARM compiler here; inline asm is not assembled by -fsyntax-only).
# Every board source of the two ELFs, with the board defines (PLAT_ARENA).
XS := $(SW)/hal_xil.c $(SW)/drv.c $(SW)/sys_com.c $(SW)/sysd_exp.c $(SW)/sys_a.c $(SW)/sys_f.c $(SW)/main_a.c \
      $(SW)/main_f.c $(SW0)/bplat_xil.c
$(B)/xilsyntax.ok: $(XS) $(DEP) $(wildcard xilstub/*.h) | $(B)
	for f in $(XS); do $(CC) -std=c99 -pedantic -Wall -Wextra -Werror -DPLAT_ARENA -fsyntax-only -Ixilstub $(INC) $$f || exit 1; done
	touch $@

bins: $(B)/ta $(B)/tf $(B)/ta32 $(B)/tf32 $(B)/xilsyntax.ok

test: bins | $(B)/logs
	sh ./run.sh

stub:
	tclsh stub_check.tcl

flcheck:
	python3 flcheck.py

clean:
	rm -rf $(B)
