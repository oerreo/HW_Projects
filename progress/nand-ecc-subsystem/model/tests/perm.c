/* make test (G8, hierarchy.md 5): IP1 column-order independence test with the golden decoder.
 * Moved from docs/spec/ip1perm.c (ip1_arch.md 7.2) unchanged except for: inputs from the environment
 * CODE (QC table) and ORD (ROM text with "ORDER RD <layer> <columns>" lines: rtl/gen/ldpc_rom_<code>.txt
 * from tools/romgen.py, the same lines as docs/spec/ip1calc.txt [3] for m128), PERM_EXTRA = 1 adds two
 * higher-noise conditions for the short codes (s32, t8: at the m128 noise levels they rarely fail), and
 * the last line "perm: PASS|FAIL". Run by make test for m128, s32 and t8.
 *
 * The RTL reads the block columns of a layer in the ROM order, not in ascending order, and its CNU
 * therefore sees the edges of a check in that order (min1 index = read slot, ties resolved by "first in
 * read order"). The golden dec_fix processes the edges of a check in code_t.row_var order, so the same H
 * built with the edges of every check permuted is the golden of the RTL order. This program decodes every
 * frame with the reference (ascending) and with permuted orders, and compares:
 *   - APP of all n variables after every layer (DF_EV_LAYER_OUT), hashed (FNV-1a 32 over int16),
 *   - the check state after phase 1 (DF_EV_LAYER_IN): f1, f2, sgn, and the block column of idx when
 *     f1 != f2 (when f1 == f2 the stored idx may differ and R is the same: counted as "tie"),
 *   - final hard decisions, iters_used, ok, hard_changes.
 * Orders: rtl (ROM), rev (descending), rnd1, rnd2 (random per layer, fixed seeds). No arguments. */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "code.h"
#include "dec_fix.h"
#include "enc.h"
#include "plat.h"
#include "rng.h"

#define MAXEV 640
#define NORD 4

typedef struct {
  int mode;               /* 0 record, 1 compare */
  int nev_app, nev_cn;
  int rec_app, rec_cn;    /* events recorded by the reference (compare mode bound) */
  uint32_t app_h[MAXEV];
  int16_t *f1[MAXEV], *f2[MAXEV];
  uint8_t *sg[MAXEV];
  int16_t *icol[MAXEV];   /* block column of idx */
  /* compare counters */
  long app_cmp, app_bad, cn_cmp, cn_bad, ties, ev_count_bad;
} rec_t;

static uint32_t fnv16(const int16_t *a, int n)
{
  uint32_t h = 2166136261u;
  const uint8_t *p = (const uint8_t *)a;
  int i;
  for (i = 0; i < 2 * n; i++) { h ^= p[i]; h *= 16777619u; }
  return h;
}

static void hook(void *user, int ev, const dfix_t *d, int it, int L)
{
  rec_t *R = user;
  const code_t *c = d->c;
  int i, Z = c->Z;
  if (ev == DF_EV_LAYER_OUT) {
    uint32_t h = fnv16(d->app, c->n);
    if (R->nev_app >= MAXEV) return;
    if (R->mode == 0) R->app_h[R->nev_app] = h;
    else if (R->nev_app >= R->rec_app) R->ev_count_bad++;
    else { R->app_cmp++; if (R->app_h[R->nev_app] != h) R->app_bad++; }
    R->nev_app++;
  } else if (ev == DF_EV_LAYER_IN) {
    int e = R->nev_cn;
    if (e >= MAXEV) return;
    if (R->mode == 1 && e >= R->rec_cn) { R->ev_count_bad++; R->nev_cn++; return; }
    if (R->mode == 0) {
      R->f1[e] = malloc(sizeof(int16_t) * Z); R->f2[e] = malloc(sizeof(int16_t) * Z);
      R->sg[e] = malloc((size_t)Z); R->icol[e] = malloc(sizeof(int16_t) * Z);
    }
    for (i = 0; i < Z; i++) {
      int ck = L * Z + i;
      int col = c->row_var[c->row_ptr[ck] + d->idx[ck]] / Z;
      if (R->mode == 0) {
        R->f1[e][i] = d->min1[ck]; R->f2[e][i] = d->min2[ck]; R->sg[e][i] = d->sgn[ck]; R->icol[e][i] = col;
      } else {
        R->cn_cmp++;
        if (R->f1[e][i] != d->min1[ck] || R->f2[e][i] != d->min2[ck] || R->sg[e][i] != d->sgn[ck]) R->cn_bad++;
        else if (R->icol[e][i] != col) {
          if (d->min1[ck] != d->min2[ck]) R->cn_bad++;
          else R->ties++;
        }
      }
    }
    R->nev_cn++;
  }
}

static void rec_free(rec_t *R)
{
  int e;
  for (e = 0; e < MAXEV; e++) { free(R->f1[e]); free(R->f2[e]); free(R->sg[e]); free(R->icol[e]); }
  memset(R, 0, sizeof *R);
}

static char *slurp(const char *path)
{
  FILE *f = fopen(path, "rb");
  long n;
  char *b;
  if (!f) return NULL;
  fseek(f, 0, SEEK_END); n = ftell(f); fseek(f, 0, SEEK_SET);
  b = malloc((size_t)n + 1);
  if (fread(b, 1, (size_t)n, f) != (size_t)n) { fclose(f); free(b); return NULL; }
  b[n] = 0;
  fclose(f);
  return b;
}

/* same H, edges of check (r, i) in the block-column order perm[r][0..dc-1] */
static int build_perm(code_t *cp, const code_t *c, int perm[][80], const int *dcs)
{
  int mb = c->mb, nb = c->nb, Z = c->Z, r, i, j, e = 0;
  int *rp = malloc(sizeof(int) * (c->m + 1)), *rv = malloc(sizeof(int) * (c->nedge + 1));
  short *Sc;
  for (r = 0; r < mb; r++)
    for (i = 0; i < Z; i++) {
      rp[r * Z + i] = e;
      for (j = 0; j < dcs[r]; j++) {
        int col = perm[r][j], s = c->S[r * nb + col];
        rv[e++] = col * Z + (i + s) % Z;
      }
    }
  rp[c->m] = e;
  if (e != c->nedge || code_from_rows(cp, c->n, c->m, rp, rv)) { free(rp); free(rv); return -1; }
  free(rp); free(rv);
  Sc = plat_alloc(sizeof(short) * mb * nb);
  memcpy(Sc, c->S, sizeof(short) * mb * nb);
  cp->qc = 1; cp->mb = mb; cp->nb = nb; cp->Z = Z; cp->S = Sc; cp->k = c->k; cp->ddiag = c->ddiag;
  return 0;
}

typedef struct { const char *name; int type; double par; int iters, et, aupd, frames; } tcfg_t;

int main(void)
{
  const char *cpath = getenv("CODE"), *opath = getenv("ORD");
  char *txt, *otxt, *p;
  code_t c, cp[NORD];
  int perm[NORD][8][80], dcs[8], cols[8][80];
  const char *oname[NORD] = {"rtl", "rev", "rnd1", "rnd2"};
  int r, j, o, f, v;
  static const tcfg_t T[] = {
    {"hard p 6.0e-3, ET-A 20, EXACT", 0, 6.0e-3, 20, DF_ET_A, DF_AUPD_EXACT, 300},
    {"hard p 7.5e-3, ET-A 20, EXACT", 0, 7.5e-3, 20, DF_ET_A, DF_AUPD_EXACT, 300},
    {"AWGN 3.8 dB x1.5, ET-A 20, EXACT", 1, 3.8, 20, DF_ET_A, DF_AUPD_EXACT, 300},
    {"hard p 6.0e-3, ET-B 20, EXACT", 0, 6.0e-3, 20, DF_ET_B, DF_AUPD_EXACT, 200},
    {"hard p 5.5e-3, no ET 40, EXACT", 0, 5.5e-3, 40, DF_ET_NONE, DF_AUPD_EXACT, 100},
    {"hard p 5.5e-3, no ET 40, SAT", 0, 5.5e-3, 40, DF_ET_NONE, DF_AUPD_SAT, 100},
    {"erasure (all LLR 0), ET-A 20", 2, 0, 20, DF_ET_A, DF_AUPD_EXACT, 1},
    {"all +-31 correct, ET-A 20", 3, 31, 20, DF_ET_A, DF_AUPD_EXACT, 1},
    {"all +-1 correct, no ET 20", 3, 1, 20, DF_ET_NONE, DF_AUPD_EXACT, 1},
    /* PERM_EXTRA only */
    {"hard p 3.0e-2, ET-A 20, EXACT", 0, 3.0e-2, 20, DF_ET_A, DF_AUPD_EXACT, 300},
    {"hard p 3.0e-2, no ET 40, SAT", 0, 3.0e-2, 40, DF_ET_NONE, DF_AUPD_SAT, 100},
  };
  const int nT = (int)(sizeof T / sizeof T[0]) - (getenv("PERM_EXTRA") && atoi(getenv("PERM_EXTRA")) ? 0 : 2);
  long tot_frames = 0, tot_bad = 0, tot_ties = 0, tot_app = 0, tot_cn = 0;
  uint8_t *u, *cw, *hard_ref;
  int8_t *llr;
  rec_t R;

  if (!cpath || !opath) { fprintf(stderr, "set CODE and ORD\n"); return 2; }
  txt = slurp(cpath); otxt = slurp(opath);
  if (!txt || !otxt || code_parse_qc(&c, txt)) { fprintf(stderr, "input error\n"); return 2; }
  for (r = 0; r < c.mb; r++) {
    dcs[r] = 0;
    for (j = 0; j < c.nb; j++) if (c.S[r * c.nb + j] >= 0) cols[r][dcs[r]++] = j;
  }
  /* rtl order from ip1calc.txt */
  for (r = 0; r < c.mb; r++) {
    char key[32];
    int cnt = 0;
    snprintf(key, sizeof key, "ORDER RD %d ", r);
    p = strstr(otxt, key);
    if (!p) { fprintf(stderr, "no %s\n", key); return 2; }
    p += strlen(key);
    while (*p && *p != '\n') {
      perm[0][r][cnt++] = (int)strtol(p, &p, 10);
      while (*p == ' ') p++;
    }
    if (cnt != dcs[r]) { fprintf(stderr, "layer %d: %d columns in ORDER, dc %d\n", r, cnt, dcs[r]); return 2; }
    /* must be a permutation of the layer's columns */
    for (j = 0; j < cnt; j++) {
      int k2, found = 0;
      for (k2 = 0; k2 < cnt; k2++) if (cols[r][k2] == perm[0][r][j]) found++;
      if (found != 1) { fprintf(stderr, "layer %d: bad column %d\n", r, perm[0][r][j]); return 2; }
    }
  }
  for (r = 0; r < c.mb; r++) {
    for (j = 0; j < dcs[r]; j++) perm[1][r][j] = cols[r][dcs[r] - 1 - j];
    for (o = 2; o < NORD; o++) {
      rng_t g;
      rng_seed(&g, 77 + o, (uint64_t)r);
      for (j = 0; j < dcs[r]; j++) perm[o][r][j] = cols[r][j];
      for (j = dcs[r] - 1; j > 0; j--) {
        int k2 = (int)(rng_next(&g) % (uint32_t)(j + 1)), t = perm[o][r][j];
        perm[o][r][j] = perm[o][r][k2]; perm[o][r][k2] = t;
      }
    }
  }
  for (o = 0; o < NORD; o++)
    if (build_perm(&cp[o], &c, perm[o], dcs)) { fprintf(stderr, "build %s failed\n", oname[o]); return 2; }

  printf("# ip1perm: golden dec_fix with the edges of every check in permuted block-column order vs ascending\n");
  printf("# code %s: n %d m %d mb %d Z %d edges %d; orders rtl (ip1calc ROM), rev, rnd1, rnd2\n",
         strrchr(cpath, '/') ? strrchr(cpath, '/') + 1 : cpath, c.n, c.m, c.mb, c.Z, c.nedge);
  printf("# rtl order layer 0: ");
  for (j = 0; j < dcs[0]; j++) printf("%d ", perm[0][0][j]);
  printf("\n");
  u = malloc((size_t)c.k); cw = malloc((size_t)c.n); llr = malloc((size_t)c.n); hard_ref = malloc((size_t)c.n);
  memset(&R, 0, sizeof R);

  for (v = 0; v < nT; v++) {
    dfix_cfg_t cfg = {6, 7, 8, DF_NMS, 12, 0, 20, DF_ET_A, DF_AUPD_EXACT};
    dfix_t dref, dp[NORD];
    long fbad[NORD] = {0}, ties[NORD] = {0}, appc = 0, cnc = 0, nfail = 0, sumit = 0, hch = 0;
    cfg.iters = T[v].iters; cfg.et = T[v].et; cfg.aupd = T[v].aupd;
    if (dfix_init(&dref, &c, &cfg)) { fprintf(stderr, "init\n"); return 2; }
    for (o = 0; o < NORD; o++) if (dfix_init(&dp[o], &cp[o], &cfg)) { fprintf(stderr, "init p\n"); return 2; }
    for (f = 0; f < T[v].frames; f++) {
      rng_t g;
      int it_ref, ok_ref;
      long hc_ref;
      rng_seed(&g, 2026 + v, (uint64_t)f);
      for (j = 0; j < c.k; j++) u[j] = (uint8_t)(rng_next(&g) & 1);
      if (enc_qc(&c, u, cw)) { fprintf(stderr, "enc\n"); return 2; }
      for (j = 0; j < c.n; j++) {
        int x;
        if (T[v].type == 0) {
          int b = cw[j] ^ (rng_next(&g) < (uint32_t)(T[v].par * 4294967296.0));
          x = b ? -15 : 15;
        } else if (T[v].type == 1) {
          double R8 = (double)c.k / c.n, s2 = 1.0 / (2.0 * R8 * pow(10.0, T[v].par / 10.0));
          double y = (cw[j] ? -1.0 : 1.0) + sqrt(s2) * rng_gauss(&g);
          double l = 1.5 * 2.0 * y / s2;
          x = (int)floor(fabs(l) + 0.5);
          if (x > 31) x = 31;
          if (l < 0) x = -x;
        } else if (T[v].type == 2) {
          x = 0;
        } else {
          x = cw[j] ? -(int)T[v].par : (int)T[v].par;
        }
        llr[j] = (int8_t)x;
      }
      rec_free(&R);
      R.mode = 0;
      dref.hook = hook; dref.user = &R;
      ok_ref = dfix_decode(&dref, llr);
      it_ref = dref.iters_used; hc_ref = dref.hard_changes;
      memcpy(hard_ref, dref.hard, (size_t)c.n);
      nfail += !ok_ref || memcmp(hard_ref, cw, (size_t)c.n) != 0;
      sumit += it_ref; hch += hc_ref;
      for (o = 0; o < NORD; o++) {
        int okp, nev_app = R.nev_app, nev_cn = R.nev_cn;
        R.mode = 1; R.rec_app = nev_app; R.rec_cn = nev_cn; R.nev_app = 0; R.nev_cn = 0;
        R.app_cmp = R.app_bad = R.cn_cmp = R.cn_bad = R.ties = R.ev_count_bad = 0;
        dp[o].hook = hook; dp[o].user = &R;
        okp = dfix_decode(&dp[o], llr);
        appc += R.app_cmp; cnc += R.cn_cmp;
        if (okp != ok_ref || dp[o].iters_used != it_ref || dp[o].hard_changes != hc_ref ||
            memcmp(dp[o].hard, hard_ref, (size_t)c.n) != 0 || R.app_bad || R.cn_bad ||
            R.nev_app != nev_app || R.nev_cn != nev_cn || R.ev_count_bad)
          fbad[o]++;
        ties[o] += R.ties;
        R.mode = 0; R.nev_app = nev_app; R.nev_cn = nev_cn;
      }
    }
    printf("%-34s frames %4d  ref: frame errors %3ld, avg iter %.2f, avg hard changes %.0f | layer APP compared %7ld,"
           " check states %9ld | mismatching frames rtl %ld rev %ld rnd1 %ld rnd2 %ld | ties (idx differs, f1 == f2)"
           " rtl %ld rev %ld rnd1 %ld rnd2 %ld\n",
           T[v].name, T[v].frames, nfail, (double)sumit / T[v].frames, (double)hch / T[v].frames, appc, cnc,
           fbad[0], fbad[1], fbad[2], fbad[3], ties[0], ties[1], ties[2], ties[3]);
    tot_frames += T[v].frames;
    for (o = 0; o < NORD; o++) { tot_bad += fbad[o]; tot_ties += ties[o]; }
    tot_app += appc; tot_cn += cnc;
    dfix_free(&dref);
    for (o = 0; o < NORD; o++) dfix_free(&dp[o]);
  }
  /* negative control: the same comparison against a decoder that differs on purpose (NMS 13/16 in the
   * rtl order, SAT instead of EXACT in the rtl order). Both must report mismatching frames. */
  {
    static const int ctl_num[2] = {13, 12}, ctl_aupd[2] = {DF_AUPD_EXACT, DF_AUPD_SAT};
    int q;
    for (q = 0; q < 2; q++) {
      dfix_cfg_t cr = {6, 7, 8, DF_NMS, 12, 0, 20, DF_ET_NONE, DF_AUPD_EXACT}, cq = cr;
      dfix_t a, b;
      long bad = 0;
      cr.iters = cq.iters = 40;
      cq.nms_num = ctl_num[q]; cq.aupd = ctl_aupd[q];
      dfix_init(&a, &c, &cr); dfix_init(&b, &cp[0], &cq);
      for (f = 0; f < 20; f++) {
        rng_t g;
        int okr, nev_app, nev_cn;
        rng_seed(&g, 4242, (uint64_t)f);
        for (j = 0; j < c.k; j++) u[j] = (uint8_t)(rng_next(&g) & 1);
        enc_qc(&c, u, cw);
        for (j = 0; j < c.n; j++) llr[j] = (int8_t)((cw[j] ^ (rng_next(&g) < (uint32_t)(5.5e-3 * 4294967296.0))) ? -15 : 15);
        rec_free(&R); R.mode = 0; a.hook = hook; a.user = &R;
        okr = dfix_decode(&a, llr);
        nev_app = R.nev_app; nev_cn = R.nev_cn;
        R.mode = 1; R.rec_app = nev_app; R.rec_cn = nev_cn; R.nev_app = R.nev_cn = 0;
        R.app_bad = R.cn_bad = R.ev_count_bad = 0;
        b.hook = hook; b.user = &R;
        if (dfix_decode(&b, llr) != okr || memcmp(a.hard, b.hard, (size_t)c.n) || R.app_bad || R.cn_bad ||
            R.ev_count_bad || a.hard_changes != b.hard_changes)
          bad++;
      }
      printf("negative control (rtl order, %s, no ET 40, hard p 5.5e-3, 20 frames): mismatching frames %ld (must be > 0)\n",
             q == 0 ? "NMS 13/16 instead of 12/16" : "SAT instead of EXACT", bad);
      if (bad == 0) tot_bad++;
      dfix_free(&a); dfix_free(&b);
    }
  }
  printf("TOTAL frames %ld x %d orders: mismatching frames %ld, layer APP states compared %ld, check states compared"
         " %ld, ties %ld -> %s\n", tot_frames, NORD, tot_bad, tot_app, tot_cn, tot_ties, tot_bad ? "FAIL" : "PASS");
  printf("perm: %s\n", tot_bad ? "FAIL" : "PASS");
  rec_free(&R);
  return tot_bad ? 1 : 0;
}
