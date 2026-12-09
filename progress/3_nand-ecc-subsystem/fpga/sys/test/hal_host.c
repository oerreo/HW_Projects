/*
 * Host implementation of hal.h (docs/spec/system.md 9.1): register accesses go to the C register models
 * (ipm.c) by the address map of the build (HAL_BUILD 'A': ldpc_dec_top + ldpc_enc_top, 'F': fer_top,
 * defined by the host main file), memory to the cache model (hal_cache.c), settings from the environment.
 */
#include <stdio.h>
#include <stdlib.h>
#include "hal.h"
#include "hal_cache.h"
#include "ipm.h"
#include "ipregs.h"
#include "sysd.h"

extern const char HAL_BUILD;
static long n_bad;

int hal_init(void)
{
  const char *hw = getenv("SYS_HWCODE");
  hc_init(getenv("SYS_FAULT"));
  n_bad = 0;
  if (sd_init()) return -1;
  if (hw) { /* modelled hardware with another code than the program's (negative test) */
    FILE *f = fopen(hw, "rb");
    static char txt[1 << 16];
    size_t m;
    if (!f) return -1;
    m = fread(txt, 1, sizeof txt - 1, f);
    fclose(f);
    txt[m] = 0;
    return ipm_init(txt);
  }
  return ipm_init(sd_code_text());
}

const char *hal_name(void) { return "host_model"; }

uint32_t hal_rd(uint32_t addr)
{
  uint32_t off = addr & 0xFFFFu, seg = addr - off, v = 0;
  if (HAL_BUILD == 'A' && seg == SYS_DEC_BASE) v = ipm_dec_rd(off);
  else if (HAL_BUILD == 'A' && seg == SYS_ENC_BASE) v = ipm_enc_rd(off);
  else if (HAL_BUILD == 'F' && seg == SYS_FER_BASE) v = ipm_fer_rd(off);
  else n_bad++;
  hc_note_rd(addr, v);
  return v;
}

void hal_wr(uint32_t addr, uint32_t v)
{
  uint32_t off = addr & 0xFFFFu, seg = addr - off;
  hc_note_wr(addr, v);
  v = hc_xform_wr(addr, v);
  if (HAL_BUILD == 'A' && seg == SYS_DEC_BASE) ipm_dec_wr(off, v);
  else if (HAL_BUILD == 'A' && seg == SYS_ENC_BASE) ipm_enc_wr(off, v);
  else if (HAL_BUILD == 'F' && seg == SYS_FER_BASE) ipm_fer_wr(off, v);
  else n_bad++;
}

void hal_dsb(void) {}
int hal_irq_setup(int k) { return k < 0 || k > 1; }

int hal_irq_level(int k)
{
  if (HAL_BUILD == 'A') return k == 0 ? ipm_dec_irq() : ipm_enc_irq();
  return ipm_fer_irq();
}

void hal_pause(uint32_t cycles) { (void)cycles; }
const char *hal_env(const char *key) { return getenv(key); }
