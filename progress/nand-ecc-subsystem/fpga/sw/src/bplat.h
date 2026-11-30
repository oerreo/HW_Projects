/*
 * Board platform layer of the ARM baseline program. Everything that differs between the host test build
 * (bplat_host.c, gcc on the PC) and the Zynq-7000 bare-metal build (bplat_xil.c, Xilinx standalone BSP)
 * is behind these functions. No other file of the program includes a Xilinx header.
 * (Named bplat_* because model/src already has plat.c / plat.h, the model memory layer; both are
 * copied into the same application source directory by xsct_build.tcl.)
 */
#ifndef BPLAT_H
#define BPLAT_H
#include <stdint.h>

void bp_init(void);
const char *bp_name(void);        /* "xil" or "host" */

/* free-running 64-bit time base: ticks and ticks per second.
 * xil: Cortex-A9 global timer (CPU clock / 2). host: CLOCK_MONOTONIC in ns. */
uint64_t bp_now(void);
uint64_t bp_tps(void);
/* 32-bit CPU cycle counter (xil: PMU PMCCNTR, host: low bits of the ns clock) */
uint32_t bp_cyc(void);

void bp_putc(int c);              /* console byte (xil: UART through outbyte) */
void bp_cache_flush(void);        /* write back and invalidate all data caches */
int bp_info(void);                /* prints the PLAT line; returns 0 */
uintptr_t bp_sp(void);            /* current stack pointer (stack use estimate) */
void bp_exit(int rc);

#endif
