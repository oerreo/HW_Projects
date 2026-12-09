/*
 * Cache and DDR model shared by the host test (hal_host.c) and the RTL system testbench
 * (tb/sys_com/hal_dpi.c), docs/spec/system.md 9.1.
 *
 * The DMA region exists twice: the CPU view (what the program reads and writes through pointers) and
 * the DDR image (what the IPs read and write: the C register models here, the AXI memory models of the
 * HP ports in the RTL testbench). hal_flush copies 32-byte lines CPU -> DDR, hal_inval copies DDR -> CPU.
 * The DDR image starts as 0xA5 and the CPU view as 0, so a missing flush or invalidate gives wrong data
 * that the program's compare sees. Every line is treated as present in the cache (conservative).
 *
 * Fault knobs (environment / plusarg SYS_FAULT, negative tests):
 *   noflush   hal_flush does nothing            noinval   hal_inval does nothing
 *   flipdec   after the first ldpc_dec_top call that writes a hard image, one bit of codeword 0 of that
 *             image is flipped in the DDR image (before the program invalidates): exactly one hard image
 *             compare must fail
 *   ferseed   the SEED_LO value written to fer_top has bit 0 inverted (the program replays its own seed):
 *             counter compares must fail
 */
#ifndef HAL_CACHE_H
#define HAL_CACHE_H
#include <stddef.h>
#include <stdint.h>

#define HC_PA_BASE 0x10000000u
#define HC_CAP (4u * 1024u * 1024u)

void hc_init(const char *fault);
/* DDR image bytes [pa, pa + n), NULL if outside the region */
uint8_t *hc_ddr(uint32_t pa, size_t n);
/* register traffic seen by the hal (for the flipdec fault): every write and every read with its value */
void hc_note_wr(uint32_t addr, uint32_t v);
/* value actually written for a register write (identity unless a fault changes it) */
uint32_t hc_xform_wr(uint32_t addr, uint32_t v);
void hc_note_rd(uint32_t addr, uint32_t v);
long hc_faults_applied(void);
long hc_flushes(void);
long hc_invals(void);

#endif
