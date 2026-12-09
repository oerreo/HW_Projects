/*
 * Cache and DDR model (hal_cache.h): the DMA part of hal.h for the host test and the RTL testbench.
 */
#include <string.h>
#include "hal_cache.h"
#include "hal.h"
#include "ipregs.h"

static uint8_t cpu[HC_CAP] __attribute__((aligned(64)));
static uint8_t ddr[HC_CAP] __attribute__((aligned(64)));
static size_t used;
static int f_noflush, f_noinval, f_flipdec, f_ferseed;
static long n_fault, n_flush, n_inval;
static uint32_t dec_out, dec_flags;
static int dec_started;

void hc_init(const char *fault)
{
  memset(cpu, 0, sizeof cpu);
  memset(ddr, 0xA5, sizeof ddr);
  used = 0;
  f_noflush = fault && !strcmp(fault, "noflush");
  f_noinval = fault && !strcmp(fault, "noinval");
  f_flipdec = fault && !strcmp(fault, "flipdec");
  f_ferseed = fault && !strcmp(fault, "ferseed");
  n_fault = n_flush = n_inval = 0;
  dec_started = 0;
}

void *hal_dma_alloc(size_t n)
{
  size_t a = (n + 63u) & ~(size_t)63u;
  void *p;
  if (a > HC_CAP - used) return NULL;
  p = cpu + used;
  used += a;
  return p;
}

void hal_dma_reset(void) { used = 0; }
size_t hal_dma_cap(void) { return HC_CAP; }

uint32_t hal_pa(const void *p)
{
  const uint8_t *b = (const uint8_t *)p;
  if (b < cpu || b >= cpu + HC_CAP) return 0xFFFFFFF8u; /* not a DMA buffer: an address outside the region */
  return HC_PA_BASE + (uint32_t)(b - cpu);
}

static int range(const void *p, size_t n, size_t *o0, size_t *o1)
{
  const uint8_t *b = (const uint8_t *)p;
  if (b < cpu || b + n > cpu + HC_CAP || n == 0) return -1;
  *o0 = (size_t)(b - cpu) & ~(size_t)31u;
  *o1 = ((size_t)(b - cpu) + n + 31u) & ~(size_t)31u;
  return 0;
}

void hal_flush(const void *p, size_t n)
{
  size_t a, e;
  n_flush++;
  if (f_noflush) {
    n_fault++;
    return;
  }
  if (!range(p, n, &a, &e)) memcpy(ddr + a, cpu + a, e - a);
}

void hal_inval(const void *p, size_t n)
{
  size_t a, e;
  n_inval++;
  if (f_noinval) {
    n_fault++;
    return;
  }
  if (!range(p, n, &a, &e)) memcpy(cpu + a, ddr + a, e - a);
}

uint8_t *hc_ddr(uint32_t pa, size_t n)
{
  if (pa < HC_PA_BASE || (uint64_t)pa + n > (uint64_t)HC_PA_BASE + HC_CAP) return NULL;
  return ddr + (pa - HC_PA_BASE);
}

void hc_note_wr(uint32_t addr, uint32_t v)
{
  if (addr == SYS_DEC_BASE + DEC_OUT_ADDR) dec_out = v;
  if (addr == SYS_DEC_BASE + DEC_FLAGS) dec_flags = v;
  if (addr == SYS_DEC_BASE + R_CTRL && (v & 1u)) dec_started = 1;
}

void hc_note_rd(uint32_t addr, uint32_t v)
{
  if (addr == SYS_DEC_BASE + R_STATUS && dec_started && !(v & ST_BUSY)) {
    dec_started = 0;
    if (f_flipdec && (dec_flags & DEC_F_OUT_EN)) {
      uint8_t *p = hc_ddr(dec_out, 1);
      if (p) {
        *p ^= 1u;
        n_fault++;
      }
      f_flipdec = 0;
    }
  }
}

uint32_t hc_xform_wr(uint32_t addr, uint32_t v)
{
  if (f_ferseed && addr == SYS_FER_BASE + FER_SEED_LO) {
    n_fault++;
    return v ^ 1u;
  }
  return v;
}

long hc_faults_applied(void) { return n_fault; }
long hc_flushes(void) { return n_flush; }
long hc_invals(void) { return n_inval; }
