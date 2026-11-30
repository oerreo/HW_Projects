/*
 * PC generator of the ARM baseline expected-value header (../expect/exp_nb.h) and its summary
 * (../expect/exp_nb.sum). Straight model calls in the frame order of model/tools/fer.c (not the board
 * program's probe code), so the host test compares two independent sequencings.
 * No arguments; CFG keys (tools/nb.cfg):
 *   code, tlc_tab          paths (relative to the working directory)
 *   days, pe, page         TLC condition of all conditions                 [30, 3000, 0]
 *   nf                     LDPC frames per condition (fixed and float)     [200]
 *   nf_bch                 BCH frames per hard condition                   [200]
 *   cond1 .. cond8         "<name> <levels 1|7> <alpha> <seed> <point>"
 *   out, sum               output paths
 *   corrupt                0 normal; 1 five expected entries changed (9 mismatches on the board);
 *                          2 one LUT entry of condition 2 changed, table hash kept (TAB corrupt);
 *                          3 one shift of the code text changed, code hash kept (CODE corrupt)
 */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "io.h"
#include "bch.h"
#include "chan.h"
#include "code.h"
#include "dec_fix.h"
#include "dec_ref.h"
#include "enc.h"
#include "expect.h"
#include "llr.h"
#include "rng.h"
#include "sense.h"

#define NC 8
#define NMAX 9216

typedef struct {
  char name[16];
  int levels, point;
  double alpha;
  uint64_t seed;
  chan_t ch;
  grid_t g;
  rdcfg_t rc;
  llrlut_t L;
  double rber;
  exp_fr_t *fix, *flt;
  exp_bch_t *bch;
  int nf, nfb;
  long fe, ud, it, fe_f, ud_f, it_f, fe_b, fail_b;
  uint32_t th;
} gc_t;

static void pr_dbl(FILE *f, double x)
{
  if (isinf(x)) fprintf(f, "%sHUGE_VAL", x < 0 ? "-" : "");
  else fprintf(f, "%a", x);
}

static void emit_grid(FILE *f, int i, const grid_t *g)
{
  int s, j;
  fprintf(f, "static const grid_t G%d = {%d, %d, %d, %d, %d, %d, ", i, g->page, g->B, g->G, g->npt, g->nstate, g->other_bits);
  pr_dbl(f, g->step);
  fprintf(f, ",\n  {%d, %d, %d, %d}, {", g->bstate[0], g->bstate[1], g->bstate[2], g->bstate[3]);
  for (j = 0; j < 4; j++) { pr_dbl(f, g->ref[j]); fprintf(f, j < 3 ? ", " : "},\n  {"); }
  for (j = 0; j < GRID_MAX; j++) { pr_dbl(f, g->e[j]); fprintf(f, j < GRID_MAX - 1 ? ", " : "},\n  {"); }
  for (s = 0; s < 8; s++) {
    fprintf(f, "{");
    for (j = 0; j < GRID_MAX; j++) fprintf(f, "0x%08xu%s", g->T[s][j], j < GRID_MAX - 1 ? ", " : "");
    fprintf(f, "}%s", s < 7 ? ",\n   " : "},\n  {");
  }
  for (s = 0; s < 8; s++) fprintf(f, "%d%s", g->pbit[s], s < 7 ? ", " : "}, {");
  fprintf(f, "{%d, %d, %d, %d}, {%d, %d, %d, %d}}};\n", g->state_of[0][0], g->state_of[0][1], g->state_of[0][2],
          g->state_of[0][3], g->state_of[1][0], g->state_of[1][1], g->state_of[1][2], g->state_of[1][3]);
}

static void emit_u8(FILE *f, const uint8_t *a, int n)
{
  int j;
  fprintf(f, "{");
  for (j = 0; j < n; j++) fprintf(f, "%d%s", a[j], j < n - 1 ? ", " : "}");
}

static void emit_rc(FILE *f, int i, const rdcfg_t *rc)
{
  fprintf(f, "static const rdcfg_t R%d = {%d, %d, %d,\n  ", i, rc->levels, rc->nthr, rc->nreg);
  emit_u8(f, rc->gidx, GRID_MAX);
  fprintf(f, ",\n  ");
  emit_u8(f, rc->map, GRID_MAX + 1);
  fprintf(f, ",\n  ");
  emit_u8(f, rc->hbit, GRID_MAX + 1);
  fprintf(f, "};\n");
}

static void emit_lut(FILE *f, int i, const llrlut_t *L)
{
  int j;
  fprintf(f, "static const llrlut_t L%d = {%d, %d, ", i, L->nreg, L->w);
  pr_dbl(f, L->scale);
  fprintf(f, ",\n  {");
  for (j = 0; j <= GRID_MAX; j++) { pr_dbl(f, L->llr[j]); fprintf(f, j < GRID_MAX ? ", " : "},\n  {"); }
  for (j = 0; j <= GRID_MAX; j++) fprintf(f, "%d%s", L->lut[j], j < GRID_MAX ? ", " : "},\n  {");
  for (j = 0; j <= GRID_MAX; j++) fprintf(f, "%d%s", L->full[j], j < GRID_MAX ? ", " : "}};\n");
}

static void emit_fr(FILE *f, const char *nm, int i, const exp_fr_t *a, int n)
{
  int j;
  fprintf(f, "static const exp_fr_t %s%d[%d] = {\n", nm, i, n);
  for (j = 0; j < n; j++)
    fprintf(f, "  {0x%08xu, %d, %d, %d, %d}%s", a[j].h, a[j].it, a[j].ok, a[j].synd, a[j].nerr, j < n - 1 ? ",\n" : "};\n");
}

static void emit_text(FILE *f, const char *t)
{
  fprintf(f, "static const char CODE_TXT[] =\n  \"");
  for (; *t; t++) {
    if (*t == '\n') fprintf(f, "\\n\"\n  \"");
    else if (*t == '"' || *t == '\\') fprintf(f, "\\%c", *t);
    else fputc(*t, f);
  }
  fprintf(f, "\";\n");
}

int main(void)
{
  gc_t gc[NC];
  int nc = 0, i, f, corrupt;
  char *tab, *ctxt;
  code_t c;
  bch_t b;
  dfix_cfg_t fc = {6, 7, 8, DF_NMS, 12, 0, 20, DF_ET_A, DF_AUPD_EXACT};
  dref_cfg_t rcf = {DR_NMS, 1, 20, 0.75, 0.0, 1};
  dfix_t df;
  dref_t dr;
  static uint8_t u[NMAX], cw[NMAX], q[NMAX], hard[NMAX];
  static int8_t lq[NMAX];
  static double lf[NMAX];
  FILE *fo, *fs;
  uint32_t ch;
  int days, pe, page, nf, nfb;
  if (cfg_load()) { fprintf(stderr, "no config (CFG)\n"); return 1; }
  tab = io_read(cfg_s("tlc_tab", ""), NULL);
  ctxt = io_read(cfg_s("code", ""), NULL);
  if (!tab || !ctxt || code_parse_qc(&c, ctxt) || !c.ddiag) { fprintf(stderr, "inputs\n"); return 1; }
  days = (int)cfg_i("days", 30); pe = (int)cfg_i("pe", 3000); page = (int)cfg_i("page", 0);
  nf = (int)cfg_i("nf", 200); nfb = (int)cfg_i("nf_bch", 200);
  corrupt = (int)cfg_i("corrupt", 0);
  ch = nb_code_hash(&c);
  if (dfix_init(&df, &c, &fc) || dref_init(&dr, &c, &rcf) || bch_init(&b, 14, 0x4443, 73, 8192)) return 1;
  for (i = 1; i <= NC; i++) {
    char key[8];
    const char *v;
    double mu[8], sg[8];
    gc_t *x = &gc[nc];
    unsigned long long sd;
    snprintf(key, sizeof key, "cond%d", i);
    v = cfg_s(key, NULL);
    if (!v) continue;
    memset(x, 0, sizeof *x);
    if (sscanf(v, "%15s %d %lf %llu %d", x->name, &x->levels, &x->alpha, &sd, &x->point) != 5) { fprintf(stderr, "bad %s\n", key); return 1; }
    x->seed = sd;
    if (chan_tlc_lookup(tab, days, pe, mu, sg) || chan_tlc(&x->ch, mu, sg, x->alpha) ||
        grid_build(&x->g, &x->ch, page, 15, 2.0, NULL) || rdcfg_make(&x->rc, &x->g, x->levels, 2, NULL)) return 1;
    if (x->levels == 1) llr_build_hard(&x->L, &x->rc, 6, 15);
    else llr_build(&x->L, &x->g, &x->ch, &x->rc, 6, 3.0);
    {
      rdcfg_t rch;
      rdcfg_make(&rch, &x->g, 1, 1, NULL);
      x->rber = rber_analytic(&x->g, &x->ch, &rch);
    }
    x->th = nb_tab_hash(&x->g, &x->rc, &x->L);
    x->nf = nf;
    x->nfb = x->levels == 1 ? nfb : 0;
    x->fix = calloc(nf, sizeof(exp_fr_t));
    x->flt = calloc(nf, sizeof(exp_fr_t));
    x->bch = calloc(x->nfb + 1, sizeof(exp_bch_t));
    for (f = 0; f < nf; f++) {
      rng_t r;
      int j, ok, ne = 0;
      rng_seed(&r, x->seed ^ ((uint64_t)x->point << 48), (uint64_t)f);
      for (j = 0; j < c.k; j += 32) {
        uint32_t w = rng_next(&r);
        int t;
        for (t = 0; t < 32 && j + t < c.k; t++) u[j + t] = (w >> t) & 1;
      }
      enc_qc(&c, u, cw);
      chan_sample(&x->g, cw, c.n, &r, q);
      llr_map(&x->L, q, c.n, lq);
      ok = dfix_decode(&df, lq);
      for (j = 0; j < c.n; j++) ne += df.hard[j] != cw[j];
      x->fix[f].h = nb_fnv(0x811C9DC5u, df.hard, (uint32_t)c.n);
      x->fix[f].it = (uint8_t)df.iters_used;
      x->fix[f].ok = (uint8_t)ok;
      x->fix[f].synd = (uint16_t)code_syndrome(&c, df.hard);
      x->fix[f].nerr = (uint16_t)ne;
      x->fe += ne > 0; x->ud += ok && ne > 0; x->it += df.iters_used;
      llr_map_f(&x->L, &x->rc, q, c.n, lf);
      ok = dref_decode(&dr, lf, hard);
      ne = 0;
      for (j = 0; j < c.n; j++) ne += hard[j] != cw[j];
      x->flt[f].h = nb_fnv(0x811C9DC5u, hard, (uint32_t)c.n);
      x->flt[f].it = (uint8_t)dr.iters_used;
      x->flt[f].ok = (uint8_t)ok;
      x->flt[f].synd = (uint16_t)code_syndrome(&c, hard);
      x->flt[f].nerr = (uint16_t)ne;
      x->fe_f += ne > 0; x->ud_f += ok && ne > 0; x->it_f += dr.iters_used;
    }
    for (f = 0; f < x->nfb; f++) {
      rng_t r2;
      int j, fail, ne = 0;
      rng_seed(&r2, x->seed ^ ((uint64_t)x->point << 48) ^ 0xBC4ull, (uint64_t)f);
      for (j = 0; j < b.k; j++) u[j] = rng_next(&r2) & 1;
      bch_encode(&b, u, cw);
      chan_sample(&x->g, cw, b.n, &r2, q);
      for (j = 0; j < b.n; j++) q[j] = x->L.full[q[j]] < 0;
      fail = bch_decode(&b, q, NULL);
      for (j = 0; j < b.n; j++) ne += q[j] != cw[j];
      x->bch[f].h = nb_fnv(0x811C9DC5u, q, (uint32_t)b.n);
      x->bch[f].fail = (uint8_t)fail;
      x->bch[f].nerr = (uint16_t)ne;
      x->fe_b += ne > 0; x->fail_b += fail;
    }
    nc++;
  }
  if (nc == 0) { fprintf(stderr, "no conditions\n"); return 1; }
  /* negative-test variants (host test only) */
  if (corrupt == 1) {
    gc[0].fix[3].h ^= 1u;
    gc[nc > 1 ? 1 : 0].fix[5].it++;
    gc[nc > 2 ? 2 : 0].fix[7].synd++;
    gc[0].flt[1].h ^= 0x100u;
    if (gc[0].nfb > 2) gc[0].bch[2].fail ^= 1u;
  } else if (corrupt == 2) {
    gc[nc > 3 ? 3 : 0].L.lut[3] = (int8_t)(gc[nc > 3 ? 3 : 0].L.lut[3] + 1);
  } else if (corrupt == 3) {
    /* first non-negative shift of the last base row + 1 */
    char *end = ctxt + strlen(ctxt), *ls, *p;
    while (end > ctxt && (end[-1] == '\n' || end[-1] == '\r' || end[-1] == ' ' || end[-1] == '\t')) end--;
    ls = end;
    while (ls > ctxt && ls[-1] != '\n') ls--;
    for (p = ls; p < end; p++)
      if (*p >= '0' && *p <= '9' && (p == ls || p[-1] == ' ' || p[-1] == '\t')) { *p = *p == '9' ? '8' : (char)(*p + 1); break; }
  }
  fo = fopen(cfg_s("out", "exp_nb.h"), "w");
  fs = fopen(cfg_s("sum", "exp_nb.sum"), "w");
  if (!fo || !fs) return 1;
  fprintf(fo, "/* GENERATED by fpga/sw/tools/gen_expect.c from tools/nb.cfg; do not edit. Regenerate only after model/src\n"
              " * changes (make -C fpga/sw/test gen) and review the diff. corrupt=%d. */\n", corrupt);
  emit_text(fo, ctxt);
  for (i = 0; i < nc; i++) {
    emit_grid(fo, i, &gc[i].g);
    emit_rc(fo, i, &gc[i].rc);
    emit_lut(fo, i, &gc[i].L);
    emit_fr(fo, "FIX", i, gc[i].fix, gc[i].nf);
    emit_fr(fo, "FLT", i, gc[i].flt, gc[i].nf);
    if (gc[i].nfb) {
      fprintf(fo, "static const exp_bch_t BCH%d[%d] = {\n", i, gc[i].nfb);
      for (f = 0; f < gc[i].nfb; f++)
        fprintf(fo, "  {0x%08xu, %d, %d}%s", gc[i].bch[f].h, gc[i].bch[f].fail, gc[i].bch[f].nerr, f < gc[i].nfb - 1 ? ",\n" : "};\n");
    }
  }
  fprintf(fo, "static const exp_cond_t CONDS[%d] = {\n", nc);
  for (i = 0; i < nc; i++) {
    char bn[16];
    if (gc[i].nfb) snprintf(bn, sizeof bn, "BCH%d", i); else snprintf(bn, sizeof bn, "0");
    fprintf(fo, "  {\"%s\", %d, %d, %uu, %lluull, %d, &G%d, &R%d, &L%d, 0x%08xu, %d, %d, FIX%d, FLT%d, %s}%s\n", gc[i].name,
            gc[i].levels, (int)(gc[i].alpha * 1000 + 0.5), (unsigned)(gc[i].rber * 1e9 + 0.5), (unsigned long long)gc[i].seed,
            gc[i].point, i, i, i, gc[i].th, gc[i].nf, gc[i].nfb, i, i, bn, i < nc - 1 ? "," : "};");
  }
  fprintf(fo, "const exp_set_t EXP = {CODE_TXT, 0x%08xu,\n  {%d, %d, %d, %d, %d, %d, %d, %d, %d},\n  {%d, %d, %d, %a, %a, %d},\n"
              "  14, 0x4443, 73, 8192, %d, CONDS, \"nf %d nf_bch %d days %d pe %d page %d\"};\n",
          ch, fc.wc, fc.wm, fc.wa, fc.corr, fc.nms_num, fc.oms_beta, fc.iters, fc.et, fc.aupd, rcf.rule, rcf.layered,
          rcf.iters, rcf.norm, rcf.offset, rcf.et, nc, nf, nfb, days, pe, page);
  fclose(fo);
  fprintf(fs, "# cond name levels alpha seed point rber nf fix_fe fix_undet fix_iters flt_fe flt_undet flt_iters nf_bch bch_fe bch_fail\n");
  for (i = 0; i < nc; i++)
    fprintf(fs, "cond %s %d %.3f %llu %d %.4e %d %ld %ld %ld %ld %ld %ld %d %ld %ld\n", gc[i].name, gc[i].levels, gc[i].alpha,
            (unsigned long long)gc[i].seed, gc[i].point, gc[i].rber, gc[i].nf, gc[i].fe, gc[i].ud, gc[i].it, gc[i].fe_f,
            gc[i].ud_f, gc[i].it_f, gc[i].nfb, gc[i].fe_b, gc[i].fail_b);
  fclose(fs);
  return 0;
}
