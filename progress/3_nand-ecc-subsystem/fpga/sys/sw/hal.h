/*
 * Hardware layer of the N5 system programs (docs/spec/system.md 4.1). Everything that differs between
 * the board, the host test and the RTL system testbench is behind these functions; the drivers
 * (drv_*.c) and the programs (sys_a.c, sys_f.c) only call these and the model library.
 *
 *   board  hal_xil.c                 Xilinx standalone BSP (Xil_In32/Out32, Xil_DCache*Range), GIC
 *                                    pending bits for the PL interrupts. UNVERIFIED (no board here).
 *   host   ../test/hal_host.c        C register models of the three IPs (../test/ipm_*.c, written
 *                                    from the spec documents) + the cache model ../test/hal_cache.c
 *   RTL    ../../../tb/sys_com/hal_dpi.c  AXI4-Lite BFM transactions in Questa through exported DPI
 *                                    tasks; the AXI memory models of the HP ports read and write the
 *                                    DDR image of the same cache model (axi_mem_slave EXT_STORE)
 * Time, console output and stack: fpga/sw/src/bplat.h (bp_now, bp_tps, bp_putc), unchanged from N3;
 * the RTL testbench has its own implementation (tb/sys_com/plat_dpi.c: tick = PL cycle).
 */
#ifndef HAL_H
#define HAL_H
#include <stddef.h>
#include <stdint.h>

int hal_init(void);                         /* 0 = ok */
const char *hal_name(void);                 /* "xil", "host_model", "rtl_dpi" */

/* AXI4-Lite register access at a GP0 address (ipregs.h: SYS_*_BASE + offset) */
uint32_t hal_rd(uint32_t addr);
void hal_wr(uint32_t addr, uint32_t v);
void hal_dsb(void);                         /* barrier: buffer writes and flushes before a CTRL write */

/* IP-visible memory (DDR). Buffers come from one DMA region: 64-byte aligned, sizes rounded up to
 * 64 bytes, so that no cache line is shared by two buffers or by a buffer and other data. */
void *hal_dma_alloc(size_t n);              /* NULL if the region is full */
void hal_dma_reset(void);                   /* free every buffer (between runs) */
size_t hal_dma_cap(void);
uint32_t hal_pa(const void *p);             /* bus (HP port) address of a DMA buffer pointer */
void hal_flush(const void *p, size_t n);    /* clean + invalidate the D-cache lines of a range */
void hal_inval(const void *p, size_t n);    /* invalidate the D-cache lines of a range */

/* PL interrupt line k (build A: 0 = ldpc_dec_top, 1 = ldpc_enc_top; build F: 0 = fer_top).
 * hal_irq_level returns the current level (1 = asserted). The irq outputs of the IPs are levels
 * (= done_sticky), so a program can wait for a level after the start write. */
int hal_irq_setup(int k);                   /* 0 = ok (board: GIC trigger type), once per line */
int hal_irq_level(int k);
/* idle wait used between polls (board: nothing; RTL: lets simulation time pass) */
void hal_pause(uint32_t cycles);

/* run settings (host: environment variables, RTL: plusargs; board: always NULL, the programs then
 * use the compile-time defaults of scfg.h) */
const char *hal_env(const char *key);

#endif
