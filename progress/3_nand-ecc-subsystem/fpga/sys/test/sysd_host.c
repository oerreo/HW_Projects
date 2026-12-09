/*
 * sysd.h for the host test and the RTL system testbench (docs/spec/system.md 6):
 *   SYS_CODE   QC table file of the code (default: the m128 text of exp_nb.h)
 *   conditions 0..5: the six board conditions of exp_nb.h (H1 H2 H3 hard, S1 S2 S3 +6 soft, LSB page)
 *   SYS_XCH    extra conditions "page:levels:alpha_x100/..." (or ";" between them) built at run time with the model library
 *              (g_ch_new: TLC fit table at 30 days, P/E 3000, grid 15 points x 2.0, soft spacing 2,
 *              LLR width 6, soft scale 3.0, hard +-15; the setting of tb/fer_top), indices 6, 7, ...;
 *              needs SYS_TLC (path of data/params/tlc_cui2021.txt). Seed SYS_XSEED (default 4241),
 *              point = index.
 * Reading files and building tables with double / libm happen only here (never on the board).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "sysd.h"
#include "expect.h"
#include "gapi.h"
#include "hal.h"

#define NC 16
static sd_cond_t C[NC];
static char cname[NC][16];
static int nc, inited;
static char *code_txt;

static char *slurp(const char *path)
{
  FILE *f = fopen(path, "rb");
  long m;
  char *b;
  if (!f) return NULL;
  fseek(f, 0, SEEK_END);
  m = ftell(f);
  fseek(f, 0, SEEK_SET);
  b = malloc((size_t)m + 1u);
  if (b && fread(b, 1, (size_t)m, f) != (size_t)m) {
    free(b);
    b = NULL;
  }
  if (b) b[m] = 0;
  fclose(f);
  return b;
}

int sd_init(void)
{
  const char *cp, *xs;
  int i;
  if (inited) return 0;
  cp = hal_env("SYS_CODE");
  code_txt = cp ? slurp(cp) : NULL;
  if (cp && !code_txt) return -1;
  nc = EXP.ncond < 6 ? EXP.ncond : 6;
  for (i = 0; i < nc; i++) {
    const exp_cond_t *e = &EXP.c[i];
    C[i].name = e->name;
    C[i].levels = e->levels;
    C[i].seed = e->seed;
    C[i].point = e->point;
    C[i].g = e->g;
    C[i].rc = e->rc;
    C[i].L = e->L;
    C[i].tab_hash = e->tab_hash;
  }
  xs = hal_env("SYS_XCH");
  if (xs && *xs) {
    const char *tp = hal_env("SYS_TLC"), *sd = hal_env("SYS_XSEED");
    char *tlc = tp ? slurp(tp) : NULL;
    uint64_t seed = sd ? strtoull(sd, NULL, 0) : 4241u;
    if (!tlc) return -1;
    while (*xs && nc < NC) {
      int page = 0, lev = 1, am = 100;
      gch_t *h;
      if (sscanf(xs, "%d:%d:%d", &page, &lev, &am) != 3) return -1;
      h = g_ch_new(tlc, 30, 3000, am / 100.0, page, 15, 2.0, lev, 2, 6, 3.0, 15);
      if (!h) return -1;
      snprintf(cname[nc], sizeof cname[nc], "X%dp%dl%da%d", nc, page, lev, am);
      C[nc].name = cname[nc];
      C[nc].levels = lev;
      C[nc].seed = seed;
      C[nc].point = nc;
      C[nc].g = (const grid_t *)g_ch_grid(h);
      C[nc].rc = (const rdcfg_t *)g_ch_rdcfg(h);
      C[nc].L = (const llrlut_t *)g_ch_lut(h);
      C[nc].tab_hash = 0;
      nc++;
      while (*xs && *xs != ';' && *xs != '/') xs++;
      if (*xs == ';' || *xs == '/') xs++;
    }
    free(tlc);
  }
  inited = 1;
  return 0;
}

const char *sd_src(void) { return "host"; }
const char *sd_code_text(void) { return code_txt ? code_txt : EXP.code_txt; }
int sd_ncond(void) { return nc; }
const sd_cond_t *sd_cond(int i) { return (i >= 0 && i < nc) ? &C[i] : NULL; }
