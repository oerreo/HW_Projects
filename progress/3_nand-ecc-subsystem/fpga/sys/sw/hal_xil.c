/*
 * Zynq-7000 (Cortex-A9, Xilinx standalone BSP) implementation of hal.h (docs/spec/system.md 4.1).
 *
 * UNVERIFIED (no board, no ARM compiler and no Xilinx BSP on the preparation machine; only a host
 * syntax check against stub headers, fpga/sys/test/Makefile target xilsyntax):
 *  - Xil_In32 / Xil_Out32 on the GP0 windows of ipregs.h (the block design address map, N5-2);
 *  - Xil_DCacheFlushRange / Xil_DCacheInvalidateRange: L1 and PL310 L2 by 32-byte lines. The DMA
 *    buffers are 64-byte aligned and padded (no shared lines), so partial-line behaviour does not matter;
 *  - the DMA region is an ordinary cacheable static array; HP port addresses equal the physical
 *    addresses, and the standalone MMU table maps DDR flat (virtual = physical);
 *  - interrupts: no handler is installed. hal_irq_setup sets the GIC trigger type of IRQ_F2P[k]
 *    (ID 61 + k) to level-high (ICDICFR) and hal_irq_level reads its pending bit (ICDISPR). For a
 *    level-sensitive interrupt that is not active the pending bit follows the line, whether or not the
 *    interrupt is enabled or forwarded (GIC architecture v1). The programs count irq_seen; a board run
 *    in irq mode with irq_seen = 0 means this assumption failed (system.md 11).
 */
#include <stdint.h>
#include "hal.h"
#include "ipregs.h"
#include "xil_cache.h"
#include "xil_io.h"

#ifndef DMA_BYTES
#define DMA_BYTES (2u * 1024u * 1024u)
#endif
#define GIC_DIST 0xF8F01000u          /* Cortex-A9 MPCore distributor (Zynq-7000 TRM, appendix B) */
#define GIC_ISPR (GIC_DIST + 0x200u)  /* ICDISPR: set-pending, 1 bit per ID */
#define GIC_ICFR (GIC_DIST + 0xC00u)  /* ICDICFR: 2 bits per ID, b01 level-high, b11 rising edge */

static uint8_t dma[DMA_BYTES] __attribute__((aligned(64)));
static size_t dma_used;

int hal_init(void)
{
  dma_used = 0;
  return 0;
}

const char *hal_name(void) { return "xil"; }
uint32_t hal_rd(uint32_t addr) { return Xil_In32((UINTPTR)addr); }
void hal_wr(uint32_t addr, uint32_t v) { Xil_Out32((UINTPTR)addr, v); }
void hal_dsb(void) { __asm__ volatile("dsb" : : : "memory"); }

void *hal_dma_alloc(size_t n)
{
  size_t a = (n + 63u) & ~(size_t)63u;
  void *p;
  if (a > DMA_BYTES - dma_used) return (void *)0;
  p = dma + dma_used;
  dma_used += a;
  return p;
}

void hal_dma_reset(void) { dma_used = 0; }
size_t hal_dma_cap(void) { return DMA_BYTES; }
uint32_t hal_pa(const void *p) { return (uint32_t)(uintptr_t)p; }
void hal_flush(const void *p, size_t n) { Xil_DCacheFlushRange((INTPTR)(uintptr_t)p, (u32)n); }
void hal_inval(const void *p, size_t n) { Xil_DCacheInvalidateRange((INTPTR)(uintptr_t)p, (u32)n); }

int hal_irq_setup(int k)
{
  uint32_t id = SYS_GIC_ID0 + (uint32_t)k, a = GIC_ICFR + 4u * (id / 16u), sh = 2u * (id % 16u);
  uint32_t v = Xil_In32((UINTPTR)a);
  v = (v & ~(3u << sh)) | (1u << sh);
  Xil_Out32((UINTPTR)a, v);
  return 0;
}

int hal_irq_level(int k)
{
  uint32_t id = SYS_GIC_ID0 + (uint32_t)k;
  return (int)((Xil_In32((UINTPTR)(GIC_ISPR + 4u * (id / 32u))) >> (id % 32u)) & 1u);
}

void hal_pause(uint32_t cycles) { (void)cycles; }

const char *hal_env(const char *key)
{
  (void)key;
  return (const char *)0;
}
