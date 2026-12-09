/*
 * hal.h for the RTL system testbenches tb_sys_a / tb_sys_f (docs/spec/system.md 9.2).
 *   hal_rd / hal_wr  exported SV tasks sv_axil_rd / sv_axil_wr: one AXI4-Lite transaction of an axil_bfm at
 *                    the board address (the testbench decodes the GP0 segment). Simulation time passes.
 *   memory           the cache model of fpga/sys/test/hal_cache.c (hal_dma_alloc, hal_pa, flush,
 *                    invalidate); its DDR image is the store of the AXI memory models of the HP ports
 *                    (axi_mem_slave EXT_STORE = 1): axm_rd64 / axm_wr64 below, called beat by beat
 *   irq              exported sv_irq (level of the top's irq_o); hal_pause = sv_wait (cycles pass)
 *   hal_env          plusargs (+KEY=value in the vsim argument file), the keys of the host test
 * The fault knob SYS_FAULT (hal_cache.h) also works here (negative runs).
 */
#include <stdlib.h>
#include <string.h>
#include "hal.h"
#include "hal_cache.h"
#include "sysd.h"

extern int sv_axil_wr(unsigned int a, unsigned int d);
extern int sv_axil_rd(unsigned int a, unsigned int *d);
extern int sv_wait(unsigned int n);
extern int sv_irq(int k);
extern int sv_plusarg(const char *k, const char **v);

static struct {
  char k[24];
  char *v;
} envc[64];
static int nenv;
long tb_bad_beats;

const char *hal_env(const char *key)
{
  int i;
  const char *v = NULL;
  for (i = 0; i < nenv; i++)
    if (!strcmp(envc[i].k, key)) return envc[i].v;
  if (nenv >= 64 || strlen(key) >= sizeof envc[0].k) return NULL;
  strcpy(envc[nenv].k, key);
  envc[nenv].v = NULL;
  if (sv_plusarg(key, &v) && v) {
    envc[nenv].v = malloc(strlen(v) + 1);
    if (envc[nenv].v) strcpy(envc[nenv].v, v);
  }
  return envc[nenv++].v;
}

int hal_init(void)
{
  hc_init(hal_env("SYS_FAULT"));
  tb_bad_beats = 0;
  return sd_init();
}

const char *hal_name(void) { return "rtl_dpi"; }

uint32_t hal_rd(uint32_t addr)
{
  unsigned int d = 0;
  sv_axil_rd(addr, &d);
  hc_note_rd(addr, d);
  return d;
}

void hal_wr(uint32_t addr, uint32_t v)
{
  hc_note_wr(addr, v);
  sv_axil_wr(addr, hc_xform_wr(addr, v));
}

void hal_dsb(void) {}
int hal_irq_setup(int k) { return k < 0 || k > 1; }
int hal_irq_level(int k) { return sv_irq(k); }
void hal_pause(uint32_t cycles) { sv_wait(cycles); }

/* ---------------- store of the AXI memory models (axi_mem_slave EXT_STORE) ---------------- */
int axm_rd64(unsigned long long a, unsigned long long *d)
{
  const uint8_t *p = a < 0x100000000ull && !(a & 7u) ? hc_ddr((uint32_t)a, 8u) : NULL;
  int i;
  if (!p) {
    *d = 0xDEADBEEFDEADBEEFull;
    tb_bad_beats++;
    return 1;
  }
  *d = 0;
  for (i = 0; i < 8; i++) *d |= (unsigned long long)p[i] << (8 * i);
  return 0;
}

int axm_wr64(unsigned long long a, unsigned long long d, unsigned int strb)
{
  uint8_t *p = a < 0x100000000ull && !(a & 7u) ? hc_ddr((uint32_t)a, 8u) : NULL;
  int i;
  if (!p) {
    tb_bad_beats++;
    return 1;
  }
  for (i = 0; i < 8; i++)
    if ((strb >> i) & 1u) p[i] = (uint8_t)(d >> (8 * i));
  return 0;
}
