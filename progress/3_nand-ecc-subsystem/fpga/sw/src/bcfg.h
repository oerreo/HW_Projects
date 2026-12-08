/*
 * Build-time options of the ARM baseline program. Override with -D on the compiler command line
 * (XSCT: define-compiler-symbols, host test: CFLAGS).
 *
 * The conditions, the frames and the expected values are fixed by the expected-value header
 * ../expect/exp_nb.h (generated on the PC by tools/gen_expect.c from tools/nb.cfg). The options below
 * only run fewer of them.
 */
#ifndef BCFG_H
#define BCFG_H

/* frames per condition, at most the count in the expected header (each run = E and P) */
#ifndef NF_MAX
#define NF_MAX 200
#endif
/* frames per condition for the float reference decoder (slow on the ARM: set lower if needed) */
#ifndef NF_FLOAT_MAX
#define NF_FLOAT_MAX 50
#endif
/* frames per hard condition for BCH (E and P) */
#ifndef NF_BCH_MAX
#define NF_BCH_MAX 200
#endif
/* conditions to run: bit i = condition i of the expected header */
#ifndef COND_MASK
#define COND_MASK 0xFFu
#endif
/* runs: bit 0 E (frame timer only), bit 1 P (kernel probes), bit 2 F (float reference), bit 3 B (BCH) */
#ifndef RUN_MASK
#define RUN_MASK 0xFu
#endif
/* model memory block (static, .bss): the measured need is printed as MEM arena_used (fpga/README.md) */
#ifndef ARENA_BYTES
#define ARENA_BYTES (8u * 1024u * 1024u)
#endif
/* repetitions of the probe overhead measurements */
#ifndef OVH_N
#define OVH_N 2000
#endif
/* optimization tag printed in the log (set by xsct_build.tcl, e.g. 2 or 3) */
#ifndef BUILD_OPT
#define BUILD_OPT -1
#endif

#endif
