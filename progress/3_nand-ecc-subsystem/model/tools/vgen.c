/* Test vector generator (G2, data/README.md): directed and random decoder vector sets with golden
 * expected values, the LLR map table (IP2), the cell sampler boundary table and raw RNG words (IP5).
 * Everything goes through the golden API (src/gapi.h). No arguments; CFG keys:
 *   out_dir       output directory                                   [../data/vec]
 *   m128 s32 t8   QC tables;  tlc_tab  TLC fit table
 *   rand_frames   frames per m128 random set                          [100]
 *   search        frames searched per searched set (itcap, undet, deg2) [3000]
 * Set file format (one record per line, data/README.md "vector file format"):
 *   # comments
 *   C <code> <wc> <wm> <wa> <corr> <par> <iters> <et> <aupd>        decoder config of the whole set
 *   F <index> <tag>                                                  frame start
 *   L <llr hex>             n int8 values, two hex digits each (two's complement), index order
 *   W <codeword hex>        transmitted codeword, bits packed by g_bits_hex (nibble k = bits 4k..4k+3, LSB first)
 *   E it=<iters used> ok=<flag> synd=<unsatisfied checks> nerr=<bits != W> undet=<ok and nerr > 0> hh=<FNV-1a 32 of hard>
 *   H <hard hex>            decoder output, same packing
 *   END frames=<N>
 * All values are integers; the channel tables are built in double on this machine (see data/README.md). */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "io.h"
#include "../src/gapi.h"

#define NMAX 9216
#define MAXSET 64

typedef struct {
  char name[32], code[8], cfg[64], purpose[160];
  long frames, ok, fail, undet, itsum, nerrmax;
  int itmin, itmax;
} sum_t;

static sum_t sums[MAXSET];
static int nsum;
static const char *odir;
static char *tab;

typedef struct {
  FILE *f;
  gctx_t *g;
  sum_t *s;
  int n;
} vset_t;

static FILE *ofile(const char *name)
{
  char p[512];
  FILE *f;
  snprintf(p, sizeof p, "%s/%s", odir, name);
  f = fopen(p, "w");
  if (!f) { fprintf(stderr, "cannot write %s\n", p); exit(1); }
  return f;
}

static void vs_open(vset_t *v, const char *name, const char *code, gctx_t *g, const char *purpose)
{
  char fn[64];
  memset(v, 0, sizeof *v);
  if (nsum >= MAXSET) exit(1);
  v->s = &sums[nsum++];
  memset(v->s, 0, sizeof *v->s);
  snprintf(v->s->name, sizeof v->s->name, "%s", name);
  snprintf(v->s->code, sizeof v->s->code, "%s", code);
  snprintf(v->s->purpose, sizeof v->s->purpose, "%s", purpose);
  snprintf(v->s->cfg, sizeof v->s->cfg, "%d,%d,%d %s%d it%d et%s %s", g_info(g, G_WC), g_info(g, G_WM), g_info(g, G_WA),
           "c", 0, g_info(g, G_ITERS), g_info(g, G_ET) == 0 ? "none" : g_info(g, G_ET) == 1 ? "A" : "B",
           g_info(g, G_AUPD) ? "EXACT" : "SAT");
  v->s->itmin = 1 << 30;
  v->g = g;
  v->n = g_info(g, G_N);
  snprintf(fn, sizeof fn, "%s.txt", name);
  v->f = ofile(fn);
  fprintf(v->f, "# set %s: %s\n", name, purpose);
  fprintf(v->f, "# format: data/README.md (vector file format); generator model/tools/vgen.c\n");
}

/* decoder config line: the generator knows it from the g_cfg call, passed as text */
static void vs_cfg(vset_t *v, int wc, int wm, int wa, int corr, int par, int it, int et, int aupd)
{
  if (g_cfg(v->g, wc, wm, wa, corr, par, it, et, aupd)) { fprintf(stderr, "bad cfg\n"); exit(1); }
  fprintf(v->f, "C %s %d %d %d %d %d %d %d %d\n", v->s->code, wc, wm, wa, corr, par, it, et, aupd);
  snprintf(v->s->cfg, sizeof v->s->cfg, "(%d,%d,%d) %s%d it%d ET-%s %s", wc, wm, wa, corr ? "OMS" : "NMS", par, it,
           et == 0 ? "none" : et == 1 ? "A" : "B", aupd ? "EXACT" : "SAT");
}

static void vs_frame(vset_t *v, const char *tag, const int8_t *llr, const uint8_t *cw)
{
  static uint8_t hard[NMAX];
  static char hx[NMAX / 4 + 8];
  int i, it, synd, ok, nerr = 0;
  sum_t *s = v->s;
  ok = g_decode(v->g, llr, hard, &it, &synd);
  for (i = 0; i < v->n; i++) nerr += hard[i] != cw[i];
  fprintf(v->f, "F %ld %s\nL ", s->frames, tag);
  for (i = 0; i < v->n; i++) fprintf(v->f, "%02x", (unsigned)(uint8_t)llr[i]);
  g_bits_hex(cw, v->n, hx);
  fprintf(v->f, "\nW %s\n", hx);
  fprintf(v->f, "E it=%d ok=%d synd=%d nerr=%d undet=%d hh=0x%08x\n", it, ok, synd, nerr, ok && nerr > 0, g_hash(hard, v->n));
  g_bits_hex(hard, v->n, hx);
  fprintf(v->f, "H %s\n", hx);
  s->frames++;
  s->ok += ok && !nerr;
  s->fail += nerr > 0;
  s->undet += ok && nerr > 0;
  s->itsum += it;
  if (it < s->itmin) s->itmin = it;
  if (it > s->itmax) s->itmax = it;
  if (nerr > s->nerrmax) s->nerrmax = nerr;
}

static void vs_close(vset_t *v)
{
  fprintf(v->f, "END frames=%ld\n", v->s->frames);
  fclose(v->f);
}

/* random codeword from raw RNG words (message bit j = word j/32 bit j%32) */
static void rand_cw(gctx_t *g, uint64_t seed, uint64_t stream, uint8_t *cw)
{
  static uint32_t w[NMAX / 32 + 1];
  static uint8_t u[NMAX];
  int k = g_info(g, G_K), i;
  g_rng_words(seed, stream, w, (k + 31) / 32);
  for (i = 0; i < k; i++) u[i] = (w[i / 32] >> (i % 32)) & 1;
  g_encode(g, u, cw);
}

static void hard_llr(const uint8_t *cw, int n, int A, int8_t *l)
{
  int i;
  for (i = 0; i < n; i++) l[i] = (int8_t)(cw[i] ? -A : A);
}

static gch_t *chn(double alpha, int lev, int w, double scale)
{
  gch_t *h = g_ch_new(tab, 30, 3000, alpha, 0, 15, 2.0, lev, 2, w, scale, 15);
  if (!h) { fprintf(stderr, "channel\n"); exit(1); }
  return h;
}

/* ----------------------------------------------------------------------------------- sets */
static void set_zero(gctx_t *g)
{
  vset_t v;
  static int8_t l[NMAX];
  static uint8_t cw[NMAX];
  int n = g_info(g, G_N);
  const int mags[3] = {31, 15, 1};
  int i;
  vs_open(&v, "d_zero", "m128", g, "all-zero codeword: LLR +31 (max), +15 (hard A), +1 (min), 0 (all zero LLR: hard 0 is the codeword, ok at iteration 1)");
  vs_cfg(&v, 6, 7, 8, 0, 12, 20, 1, 1);
  memset(cw, 0, (size_t)n);
  for (i = 0; i < 3; i++) {
    char tag[64];
    memset(l, mags[i], (size_t)n);
    snprintf(tag, sizeof tag, "all+%d", mags[i]);
    vs_frame(&v, tag, l, cw);
  }
  memset(l, 0, (size_t)n);
  vs_frame(&v, "zero-llr", l, cw);
  vs_close(&v);
}

static void set_maxmin(gctx_t *g)
{
  vset_t v;
  static int8_t l[NMAX];
  static uint8_t cw[NMAX], z[NMAX];
  static uint32_t w[NMAX];
  int n = g_info(g, G_N), i;
  if (n <= 0 || n > NMAX) exit(1);
  vs_open(&v, "d_maxmin", "m128", g, "random codeword with +-31, +-1, +-15 (no error), all -31 / all -1 (all-ones word), uniform noise LLR, magnitude ramp 1..31, all-zero LLR (erasure: hard 0 is a codeword, so ok with the wrong word = undetected)");
  vs_cfg(&v, 6, 7, 8, 0, 12, 20, 1, 1);
  rand_cw(g, 11, 0, cw);
  hard_llr(cw, n, 31, l); vs_frame(&v, "max", l, cw);
  hard_llr(cw, n, 1, l); vs_frame(&v, "min", l, cw);
  hard_llr(cw, n, 15, l); vs_frame(&v, "hardA", l, cw);
  memset(z, 1, (size_t)n);
  memset(l, -31, (size_t)n); vs_frame(&v, "all-31", l, z);
  memset(l, -1, (size_t)n); vs_frame(&v, "all-1", l, z);
  g_rng_words(11, 1, w, n);
  for (i = 0; i < n; i++) l[i] = (int8_t)((int)(w[i] % 63u) - 31);
  vs_frame(&v, "noise", l, cw);
  for (i = 0; i < n; i++) l[i] = (int8_t)((cw[i] ? -1 : 1) * (1 + i % 31));
  vs_frame(&v, "ramp", l, cw);
  memset(l, 0, (size_t)n);
  vs_frame(&v, "erasure", l, cw);
  vs_close(&v);
}

/* Q and APP saturation: no early termination, 8 iterations, strong inputs; same LLRs for both rules */
static void set_sat(gctx_t *g, int aupd)
{
  vset_t v;
  static int8_t l[NMAX];
  static uint8_t cw[NMAX];
  int n = g_info(g, G_N), i, k;
  const int nerr[4] = {1, 4, 16, 64};
  vs_open(&v, aupd ? "d_sat" : "d_sat_sat", "m128", g,
          aupd ? "saturation: ET none 8 iterations, |LLR| 29..31 with 0..64 strong (-31) errors; Q and APP saturate"
               : "same LLRs as d_sat with the SAT rule (AUPD = 0 regression)");
  vs_cfg(&v, 6, 7, 8, 0, 12, 8, 0, aupd);
  rand_cw(g, 12, 0, cw);
  hard_llr(cw, n, 31, l); vs_frame(&v, "max-noerr", l, cw);
  hard_llr(cw, n, 30, l); vs_frame(&v, "30-noerr", l, cw);
  for (k = 0; k < 4; k++) {
    char tag[64];
    hard_llr(cw, n, 31, l);
    for (i = 0; i < nerr[k]; i++) { int p = (int)((i * 2654435761u + 17u) % (unsigned)n); l[p] = (int8_t)(cw[p] ? 31 : -31); }
    snprintf(tag, sizeof tag, "max-%derr", nerr[k]);
    vs_frame(&v, tag, l, cw);
  }
  for (i = 0; i < n; i++) l[i] = (int8_t)((cw[i] ? -1 : 1) * (29 + i % 3));
  for (i = 0; i < 8; i++) { int p = 1000 * i + 7; l[p] = (int8_t)-l[p]; }
  vs_frame(&v, "29to31-8err", l, cw);
  vs_close(&v);
}

static void set_single(gctx_t *g)
{
  vset_t v;
  static int8_t l[NMAX];
  static uint8_t cw[NMAX];
  int n = g_info(g, G_N), Z = g_info(g, G_Z), nb = g_info(g, G_NB), c, e;
  vs_open(&v, "d_single", "m128", g, "hard +-15, one error at lane 0 and lane Z-1 of every block column (info 0..63, p0 64, dual diagonal 65..71)");
  vs_cfg(&v, 6, 7, 8, 0, 12, 20, 1, 1);
  rand_cw(g, 13, 0, cw);
  for (c = 0; c < nb; c++)
    for (e = 0; e < 2; e++) {
      char tag[64];
      int p = c * Z + (e ? Z - 1 : 0);
      hard_llr(cw, n, 15, l);
      l[p] = (int8_t)-l[p];
      snprintf(tag, sizeof tag, "col%d-lane%d", c, e ? Z - 1 : 0);
      vs_frame(&v, tag, l, cw);
    }
  vs_close(&v);
}

static void set_check(gctx_t *g)
{
  vset_t v;
  static int8_t l[NMAX];
  static uint8_t cw[NMAX];
  int n = g_info(g, G_N), Z = g_info(g, G_Z), mb = g_info(g, G_MB), L, cols[128], k;
  vs_open(&v, "d_layer", "m128", g, "per layer L: two errors on the same check (edges 0, 1 of check L*Z), and one error on each of 8 checks of layer L");
  vs_cfg(&v, 6, 7, 8, 0, 12, 20, 1, 1);
  rand_cw(g, 14, 0, cw);
  for (L = 0; L < mb; L++) {
    int dc = g_layer_cols(g, L, cols);
    char tag[64];
    /* variable of check (L, i) at edge j: block column cols[j], lane (i + s) mod Z */
#define VAR(i, j) (cols[j] * Z + ((i) + g_shift(g, L, cols[j])) % Z)
    hard_llr(cw, n, 15, l);
    l[VAR(0, 0)] = (int8_t)-l[VAR(0, 0)];
    l[VAR(0, 1)] = (int8_t)-l[VAR(0, 1)];
    snprintf(tag, sizeof tag, "L%d-samecheck", L);
    vs_frame(&v, tag, l, cw);
    hard_llr(cw, n, 15, l);
    for (k = 0; k < 8; k++) { int p = VAR(16 * k, k % dc); l[p] = (int8_t)-l[p]; }
    snprintf(tag, sizeof tag, "L%d-8checks", L);
    vs_frame(&v, tag, l, cw);
#undef VAR
  }
  vs_close(&v);
}

/* searched frames: decode with gs (search config), keep frames passing keep(); returns count */
typedef int (*keep_fn)(gctx_t *gs, const int8_t *l, const uint8_t *cw, int *cls);

static void set_deg2(gctx_t *g, int search)
{
  vset_t v;
  static int8_t l[NMAX];
  static uint8_t cw[NMAX], hard[NMAX];
  int n = g_info(g, G_N), Z = g_info(g, G_Z), r, i, f, kept = 0, p0 = 64;
  gch_t *h;
  vs_open(&v, "d_deg2", "m128", g, "parity part: adjacent dual-diagonal pairs, chains p1..p7, p0 + p1 (hard +-15), and searched failures with residual errors only in parity columns");
  vs_cfg(&v, 6, 7, 8, 0, 12, 20, 1, 1);
  rand_cw(g, 15, 0, cw);
  for (r = 1; r <= 6; r++)
    for (i = 0; i < 2; i++) {
      char tag[64];
      int lane = i ? 64 : 0;
      hard_llr(cw, n, 15, l);
      l[(p0 + r) * Z + lane] = (int8_t)-l[(p0 + r) * Z + lane];
      l[(p0 + r + 1) * Z + lane] = (int8_t)-l[(p0 + r + 1) * Z + lane];
      snprintf(tag, sizeof tag, "p%d+p%d-lane%d", r, r + 1, lane);
      vs_frame(&v, tag, l, cw);
    }
  for (i = 0; i < 2; i++) {
    char tag[64];
    int lane = i ? Z - 1 : 0;
    hard_llr(cw, n, 15, l);
    for (r = 1; r <= 7; r++) l[(p0 + r) * Z + lane] = (int8_t)-l[(p0 + r) * Z + lane];
    snprintf(tag, sizeof tag, "chain-p1..p7-lane%d", lane);
    vs_frame(&v, tag, l, cw);
    hard_llr(cw, n, 15, l);
    l[p0 * Z + lane] = (int8_t)-l[p0 * Z + lane];
    l[(p0 + 1) * Z + lane] = (int8_t)-l[(p0 + 1) * Z + lane];
    snprintf(tag, sizeof tag, "p0+p1-lane%d", lane);
    vs_frame(&v, tag, l, cw);
  }
  /* search: +6 soft at a high raw BER, failures whose residual errors are all in columns >= 64 */
  h = chn(2.15, 7, 6, 3.0);
  for (f = 0; f < search && kept < 4; f++) {
    int ok, it, nerr = 0, npar = 0;
    g_frame(g, h, 21, (uint64_t)f, 0, NULL, cw, NULL, l);
    ok = g_decode(g, l, hard, &it, NULL);
    for (i = 0; i < n; i++) if (hard[i] != cw[i]) { nerr++; npar += i >= p0 * Z; }
    if (!ok && nerr > 0 && nerr <= 8 && npar == nerr) {
      char tag[64];
      snprintf(tag, sizeof tag, "search-seed21-frame%d", f);
      vs_frame(&v, tag, l, cw);
      kept++;
    }
  }
  fprintf(v.f, "# search: +6 soft alpha 2.15 seed 21, frames tried %d, kept %d\n", f, kept);
  g_ch_del(h);
  vs_close(&v);
}

/* frames by iterations: cap-exact (converges at exactly the cap) and cap+1.. (fails at the cap) */
static void set_itcap(gctx_t *g, int cap, double alpha, int lev, uint64_t seed, int search, const char *name)
{
  vset_t v;
  static int8_t l[NMAX];
  static uint8_t cw[NMAX];
  int f, ne = 0, nm = 0, it, ok;
  char purpose[160];
  gch_t *h = chn(alpha, lev, 6, 3.0);
  snprintf(purpose, sizeof purpose, "iteration cap %d: frames that converge at exactly iteration %d and frames that need %d..%d (fail at the cap); searched with cap 40",
           cap, cap, cap + 1, cap + 10);
  vs_open(&v, name, "m128", g, purpose);
  for (f = 0; f < search && (ne < 4 || nm < 4); f++) {
    g_cfg(g, 6, 7, 8, 0, 12, 40, 1, 1);
    g_frame(g, h, seed, (uint64_t)f, 0, NULL, cw, NULL, l);
    ok = g_decode(g, l, NULL, &it, NULL);
    if (ok && ((it == cap && ne < 4) || (it > cap && it <= cap + 10 && nm < 4))) {
      char tag[64];
      if (v.s->frames == 0) vs_cfg(&v, 6, 7, 8, 0, 12, cap, 1, 1);
      else g_cfg(g, 6, 7, 8, 0, 12, cap, 1, 1);
      snprintf(tag, sizeof tag, "it40=%d-seed%llu-frame%d", it, (unsigned long long)seed, f);
      vs_frame(&v, tag, l, cw);
      if (it == cap) ne++; else nm++;
    }
  }
  if (v.s->frames == 0) vs_cfg(&v, 6, 7, 8, 0, 12, cap, 1, 1);
  fprintf(v.f, "# search: levels %d alpha %.2f seed %llu, frames tried %d, cap-exact %d, cap-exceeded %d\n", lev, alpha,
          (unsigned long long)seed, f, ne, nm);
  g_ch_del(h);
  vs_close(&v);
  g_cfg_default(g);
}

/* SAT collapse: (6,7,8) SAT, no ET, 40 iterations gives ok with a wrong codeword; EXACT decodes */
static void set_undet(gctx_t *g, gctx_t *g2, int search)
{
  vset_t vs, vx;
  static int8_t l[64][NMAX];
  static uint8_t cw[64][NMAX], hard[NMAX];
  int f, kept = 0, it, ok, i, n = g_info(g, G_N);
  gch_t *h = chn(2.0, 7, 6, 3.0);
  g_cfg(g2, 6, 7, 8, 0, 12, 40, 0, 1);
  vs_open(&vs, "d_undet_sat", "m128", g, "SAT rule collapse: (6,7,8) SAT, ET none, 40 iterations; frames where the output is a wrong codeword (undetected)");
  vs_cfg(&vs, 6, 7, 8, 0, 12, 40, 0, 0);
  for (f = 0; f < search && kept < 4; f++) {
    int nerr = 0, nerr2 = 0;
    g_frame(g, h, 25, (uint64_t)f, 0, NULL, cw[kept], NULL, l[kept]);
    ok = g_decode(g, l[kept], hard, &it, NULL);
    for (i = 0; i < n; i++) nerr += hard[i] != cw[kept][i];
    if (!ok || !nerr) continue;
    g_decode(g2, l[kept], hard, &it, NULL);
    for (i = 0; i < n; i++) nerr2 += hard[i] != cw[kept][i];
    if (!nerr2) {
      char tag[64];
      snprintf(tag, sizeof tag, "seed25-frame%d", f);
      vs_frame(&vs, tag, l[kept], cw[kept]);
      kept++;
    }
  }
  fprintf(vs.f, "# search: +6 soft alpha 2.0 seed 25, frames tried %d, kept %d\n", f, kept);
  vs_close(&vs);
  vs_open(&vx, "d_undet_exact", "m128", g, "same LLRs as d_undet_sat with the EXACT rule (decodes correctly)");
  vs_cfg(&vx, 6, 7, 8, 0, 12, 40, 0, 1);
  for (i = 0; i < kept; i++) {
    char tag[64];
    snprintf(tag, sizeof tag, "k%d", i);
    vs_frame(&vx, tag, l[i], cw[i]);
  }
  vs_close(&vx);
  g_ch_del(h);
  g_cfg_default(g);
}

/* reduced codes: every single and double error (t8), every single and random doubles (s32) */
static void set_small(gctx_t *g, const char *name, const char *code, int ndouble_rand)
{
  vset_t v;
  static int8_t l[NMAX];
  static uint8_t cw[NMAX];
  static uint32_t w[4096];
  int n = g_info(g, G_N), a, b, i;
  char purpose[160];
  if (ndouble_rand)
    snprintf(purpose, sizeof purpose, "%s hard +-15 random codeword: all %d single errors and %d random double errors (seed 32)", code, n, ndouble_rand);
  else
    snprintf(purpose, sizeof purpose, "%s hard +-15 random codeword: all %d single and all %d double errors (exhaustive up to weight 2)", code, n, n * (n - 1) / 2);
  vs_open(&v, name, code, g, purpose);
  vs_cfg(&v, 6, 7, 8, 0, 12, 20, 1, 1);
  rand_cw(g, 31, 0, cw);
  for (a = 0; a < n; a++) {
    char tag[64];
    hard_llr(cw, n, 15, l);
    l[a] = (int8_t)-l[a];
    snprintf(tag, sizeof tag, "e%d", a);
    vs_frame(&v, tag, l, cw);
  }
  if (!ndouble_rand) {
    for (a = 0; a < n; a++)
      for (b = a + 1; b < n; b++) {
        char tag[64];
        hard_llr(cw, n, 15, l);
        l[a] = (int8_t)-l[a]; l[b] = (int8_t)-l[b];
        snprintf(tag, sizeof tag, "e%d,%d", a, b);
        vs_frame(&v, tag, l, cw);
      }
  } else {
    for (i = 0; i < ndouble_rand; i++) {
      char tag[64];
      g_rng_words(32, (uint64_t)i, w, 2);
      a = (int)(w[0] % (uint32_t)n);
      b = (int)(w[1] % (uint32_t)(n - 1));
      if (b >= a) b++;
      hard_llr(cw, n, 15, l);
      l[a] = (int8_t)-l[a]; l[b] = (int8_t)-l[b];
      snprintf(tag, sizeof tag, "e%d,%d", a, b);
      vs_frame(&v, tag, l, cw);
    }
  }
  vs_close(&v);
}

/* random NAND frames: the frame of tools/fer.c with seed ^ (point << 48) */
static void set_rand(gctx_t *g, const char *name, const char *code, int lev, double alpha, int point, uint64_t seed,
                     int frames, int aupd)
{
  vset_t v;
  static int8_t l[NMAX];
  static uint8_t cw[NMAX];
  char purpose[200];
  gch_t *h = chn(alpha, lev, 6, 3.0);
  int f;
  uint64_t s = seed ^ ((uint64_t)point << 48);
  snprintf(purpose, sizeof purpose, "random: TLC P/E 3000 30 d LSB, %s, alpha %.2f (raw BER %.3e), frame f = rng_seed(%llu ^ (%d << 48), f), %d frames",
           lev == 1 ? "hard +-15" : lev == 7 ? "+6 soft (7 levels) LUT scale 3" : "soft", alpha, g_ch_rber(h),
           (unsigned long long)seed, point, frames);
  vs_open(&v, name, code, g, purpose);
  vs_cfg(&v, 6, 7, 8, 0, 12, 20, 1, aupd);
  for (f = 0; f < frames; f++) {
    char tag[64];
    g_frame(g, h, s, (uint64_t)f, 0, NULL, cw, NULL, l);
    snprintf(tag, sizeof tag, "f%d", f);
    vs_frame(&v, tag, l, cw);
  }
  g_ch_del(h);
  vs_close(&v);
  g_cfg_default(g);
}

/* IP2: grid region -> read region -> int8 LLR (and the float-decoder LLR) for the read configurations */
static void tab_llr(void)
{
  FILE *f = ofile("t_llr.txt");
  const int lev[4] = {1, 3, 5, 7};
  int i, q;
  fprintf(f, "# grid region q -> read region -> LLR (IP2 llr_gen, exhaustive input space). TLC P/E 3000 30 d LSB, grid 15 x 2.0, dstep 2\n");
  fprintf(f, "# T <levels> <alpha> <w> <scale or hardA> <q> <reg> <llr int8> <llr float %%a>\n");
  for (i = 0; i < 4; i++) {
    double alpha = lev[i] == 1 ? 1.6 : 2.0;
    gch_t *h = chn(alpha, lev[i], 6, 3.0);
    for (q = 0; q <= g_ch_info(h, G_NPT); q++)
      fprintf(f, "T %d %.2f 6 %s %d %d %d %a\n", lev[i], alpha, lev[i] == 1 ? "A15" : "s3.0", q, g_ch_reg(h, q),
              g_ch_llr(h, q), g_ch_llr_f(h, q));
    g_ch_del(h);
  }
  fprintf(f, "END\n");
  fclose(f);
}

/* IP5: one-cell sampler at the table boundaries, and raw RNG words (seeding and xoshiro128**) */
static void tab_cell(void)
{
  FILE *f = ofile("t_cell.txt");
  gch_t *h = chn(2.0, 7, 6, 3.0);
  int s, j, b, r1, npt = g_ch_info(h, G_NPT), cnt = 0;
  uint32_t w[8];
  uint64_t st;
  fprintf(f, "# one cell (numeric.md 3.2): S <bit> <r1 hex> <u hex> <state> <q>; TLC P/E 3000 30 d alpha 2.0 LSB, grid 15 x 2.0\n");
  fprintf(f, "# for every state and grid point: u = T - 1, T, and u = 0, 0xffffffff; r1 selects the state by its top 2 bits\n");
  for (b = 0; b < 2; b++)
    for (r1 = 0; r1 < 4; r1++) {
      uint32_t rr = ((uint32_t)r1 << 30) | 0x12345u;
      s = g_ch_state(h, b, rr);
      for (j = 0; j < npt; j++) {
        uint32_t t = g_ch_T(h, s, j);
        if (t > 0) { fprintf(f, "S %d %08x %08x %d %d\n", b, rr, t - 1, s, g_ch_q(h, b, rr, t - 1)); cnt++; }
        fprintf(f, "S %d %08x %08x %d %d\n", b, rr, t, s, g_ch_q(h, b, rr, t)); cnt++;
      }
      fprintf(f, "S %d %08x %08x %d %d\n", b, rr, 0u, s, g_ch_q(h, b, rr, 0)); cnt++;
      fprintf(f, "S %d %08x %08x %d %d\n", b, rr, 0xFFFFFFFFu, s, g_ch_q(h, b, rr, 0xFFFFFFFFu)); cnt++;
    }
  fprintf(f, "# raw xoshiro128** words after rng_seed(seed, stream): R <seed> <stream> <w0..w7 hex>\n");
  for (st = 0; st < 8; st++) {
    uint64_t seeds[2] = {1, 0x0123456789ABCDEFull};
    for (b = 0; b < 2; b++) {
      g_rng_words(seeds[b], st, w, 8);
      fprintf(f, "R %llu %llu", (unsigned long long)seeds[b], (unsigned long long)st);
      for (j = 0; j < 8; j++) fprintf(f, " %08x", w[j]);
      fprintf(f, "\n");
    }
  }
  fprintf(f, "# T table (state rows, grid points): G <state> <T hex x npt>\n");
  for (s = 0; s < g_ch_info(h, G_NSTATE); s++) {
    fprintf(f, "G %d", s);
    for (j = 0; j < npt; j++) fprintf(f, " %08x", g_ch_T(h, s, j));
    fprintf(f, "\n");
  }
  fprintf(f, "END cells=%d\n", cnt);
  fclose(f);
  g_ch_del(h);
}

int main(void)
{
  char *tm, *ts, *tt;
  gctx_t *g, *g2, *gs, *gt;
  int rf, search, i;
  FILE *m;
  if (cfg_load()) { fprintf(stderr, "no config (CFG)\n"); return 1; }
  odir = cfg_s("out_dir", "../data/vec");
  tab = io_read(cfg_s("tlc_tab", "../data/params/tlc_cui2021.txt"), NULL);
  tm = io_read(cfg_s("m128", "code/qc_m128.txt"), NULL);
  ts = io_read(cfg_s("s32", "code/qc_s32.txt"), NULL);
  tt = io_read(cfg_s("t8", "code/qc_t8.txt"), NULL);
  rf = (int)cfg_i("rand_frames", 100);
  search = (int)cfg_i("search", 3000);
  if (!tab || !tm || !ts || !tt) { fprintf(stderr, "missing inputs\n"); return 1; }
  g = g_new(tm); g2 = g_new(tm); gs = g_new(ts); gt = g_new(tt);
  if (!g || !g2 || !gs || !gt) return 1;
  set_zero(g);
  set_maxmin(g);
  set_sat(g, 1);
  set_sat(g, 0);
  set_single(g);
  set_check(g);
  set_deg2(g, search);
  set_itcap(g, 20, 2.1, 7, 23, search, "d_itcap20");
  set_itcap(g, 5, 1.6, 1, 24, search, "d_itcap5");
  set_undet(g, g2, search);
  set_small(gt, "d_t8", "t8", 0);
  set_small(gs, "d_s32", "s32", 1000);
  {
    const double ah[3] = {1.4, 1.6, 1.7}, as[3] = {1.9, 2.0, 2.1};
    for (i = 0; i < 3; i++) {
      char nm[16];
      snprintf(nm, sizeof nm, "r_h%d", i + 1);
      set_rand(g, nm, "m128", 1, ah[i], i, 501, rf, 1);
      snprintf(nm, sizeof nm, "r_s%d", i + 1);
      set_rand(g, nm, "m128", 7, as[i], i, 507, rf, 1);
    }
    set_rand(g, "r_h2_sat", "m128", 1, 1.6, 1, 501, rf, 0);
    set_rand(gs, "r_s32", "s32", 7, 2.2, 0, 509, 4 * rf, 1);
    set_rand(gt, "r_t8", "t8", 7, 2.4, 0, 510, 20 * rf, 1);
  }
  tab_llr();
  tab_cell();
  m = ofile("MANIFEST.txt");
  fprintf(m, "# set code decoder frames ok fail undet it_min it_avg it_max nerr_max | purpose (generator model/tools/vgen.c, rand_frames %d, search %d)\n", rf, search);
  for (i = 0; i < nsum; i++) {
    sum_t *s = &sums[i];
    fprintf(m, "%s %s \"%s\" %ld %ld %ld %ld %d %.2f %d %ld | %s\n", s->name, s->code, s->cfg, s->frames, s->ok, s->fail,
            s->undet, s->frames ? s->itmin : 0, s->frames ? (double)s->itsum / s->frames : 0.0, s->itmax, s->nerrmax, s->purpose);
  }
  fprintf(m, "t_llr IP2 table, t_cell IP5 table\n");
  fclose(m);
  g_del(g); g_del(g2); g_del(gs); g_del(gt);
  return 0;
}
