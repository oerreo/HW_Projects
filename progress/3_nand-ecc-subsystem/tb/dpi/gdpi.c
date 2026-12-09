/*
 * gdpi: thin DPI-C wrapper over the golden API model/src/gapi.h for the Questa testbenches (N4-0).
 *
 * No arithmetic of its own: every value comes from a gapi function. What this file adds:
 *   - file reading (gapi takes the QC table and the TLC parameter table as text; src/ does no file I/O),
 *   - copying between SV open arrays (byte = int8/uint8, shortint = int16, int = int32) and C buffers.
 * SV side and the function list: tb/dpi/gdpi_pkg.sv, tb/dpi/README.md.
 * Array arguments: the SV array must have at least the number of elements the C function writes or
 * reads (sizes in gdpi_pkg.sv); a too-small array makes the call return -1 without touching it.
 * Built by sim/run.sh (DPI=1) with Questa's gcc together with the model sources (MODEL_C there).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "svdpi.h"
#include "gapi.h"
#include "llr.h"
#include "rng.h"

/* ---------------------------------------------------------------- helpers */
static char *slurp(const char *path)
{
  FILE *f = fopen(path, "rb");
  long n;
  char *b;
  if (!f) return NULL;
  fseek(f, 0, SEEK_END);
  n = ftell(f);
  fseek(f, 0, SEEK_SET);
  b = malloc((size_t)n + 1);
  if (!b || fread(b, 1, (size_t)n, f) != (size_t)n) { fclose(f); free(b); return NULL; }
  b[n] = 0;
  fclose(f);
  return b;
}

static int asize(const svOpenArrayHandle h) { return h ? svSize(h, 1) : 0; }
static void *ael(const svOpenArrayHandle h, int i) { return svGetArrElemPtr1(h, svLow(h, 1) + i); }

/* SV array -> C buffer (n elements of esz bytes) and back */
static void *in_arr(const svOpenArrayHandle h, int n, size_t esz)
{
  char *p;
  int i;
  if (n < 0 || asize(h) < n) return NULL;
  p = malloc(esz * (size_t)(n > 0 ? n : 1));
  if (!p) return NULL;
  for (i = 0; i < n; i++) memcpy(p + esz * (size_t)i, ael(h, i), esz);
  return p;
}
static void out_arr(const svOpenArrayHandle h, const void *p, int n, size_t esz)
{
  int i;
  for (i = 0; i < n; i++) memcpy(ael(h, i), (const char *)p + esz * (size_t)i, esz);
}

/* ---------------------------------------------------------------- context */
void *gd_open(const char *qc_path)
{
  char *t = slurp(qc_path);
  gctx_t *g = t ? g_new(t) : NULL;
  free(t);
  return g;
}
void gd_close(void *g) { g_del(g); }
int gd_cfg(void *g, int wc, int wm, int wa, int corr, int par, int iters, int et, int aupd)
{
  return g_cfg(g, wc, wm, wa, corr, par, iters, et, aupd);
}
int gd_cfg_default(void *g) { return g_cfg_default(g); }
int gd_info(void *g, int what) { return g_info(g, what); }
int gd_shift(void *g, int r, int c) { return g_shift(g, r, c); }

static int cols_out(void *g, int L, const svOpenArrayHandle cols, int ord)
{
  int buf[256], dc = ord ? g_layer_order(g, L, buf) : g_layer_cols(g, L, buf);
  if (dc < 0 || asize(cols) < dc) return -1;
  out_arr(cols, buf, dc, sizeof(int));
  return dc;
}
int gd_layer_cols(void *g, int L, const svOpenArrayHandle cols) { return cols_out(g, L, cols, 0); }
int gd_layer_order(void *g, int L, const svOpenArrayHandle cols) { return cols_out(g, L, cols, 1); }
int gd_cfg_order(void *g, int L, const svOpenArrayHandle cols)
{
  int dc, rc, *p;
  if (L == -1) return g_cfg_order(g, -1, NULL);
  dc = g_layer_cols(g, L, NULL);
  if (dc < 0 || !(p = in_arr(cols, dc, sizeof(int)))) return -1;
  rc = g_cfg_order(g, L, p);
  free(p);
  return rc;
}

/* ---------------------------------------------------------------- decoder, syndrome, encoder */
static int dec(void *g, const svOpenArrayHandle llr, const svOpenArrayHandle hard, int *iters, int *synd, int tr)
{
  const int n = g_info(g, G_N);
  int8_t *l = in_arr(llr, n, 1);
  uint8_t *h = malloc((size_t)n);
  int ok = -1;
  if (l && h && asize(hard) >= n) {
    ok = tr ? g_decode_trace(g, l, h, iters, synd) : g_decode(g, l, h, iters, synd);
    out_arr(hard, h, n, 1);
  }
  free(l);
  free(h);
  return ok;
}
int gd_decode(void *g, const svOpenArrayHandle llr, const svOpenArrayHandle hard, int *iters, int *synd)
{
  return dec(g, llr, hard, iters, synd, 0);
}
int gd_decode_trace(void *g, const svOpenArrayHandle llr, const svOpenArrayHandle hard, int *iters, int *synd)
{
  return dec(g, llr, hard, iters, synd, 1);
}
int gd_hchg(void *g) { return g_hchg(g); }

int gd_syndrome(void *g, const svOpenArrayHandle x)
{
  uint8_t *p = in_arr(x, g_info(g, G_N), 1);
  int r = p ? g_syndrome(g, p) : -1;
  free(p);
  return r;
}
int gd_syndrome_vec(void *g, const svOpenArrayHandle x, const svOpenArrayHandle s)
{
  const int m = g_info(g, G_M);
  uint8_t *p = in_arr(x, g_info(g, G_N), 1), *q = malloc((size_t)m);
  int r = -1;
  if (p && q && asize(s) >= m) {
    r = g_syndrome_vec(g, p, q);
    out_arr(s, q, m, 1);
  }
  free(p);
  free(q);
  return r;
}
int gd_encode(void *g, const svOpenArrayHandle u, const svOpenArrayHandle cw)
{
  const int n = g_info(g, G_N);
  uint8_t *p = in_arr(u, g_info(g, G_K), 1), *c = malloc((size_t)n);
  int r = -1;
  if (p && c && asize(cw) >= n) {
    r = g_encode(g, p, c);
    out_arr(cw, c, n, 1);
  }
  free(p);
  free(c);
  return r;
}
unsigned int gd_hash(const svOpenArrayHandle b, int n)
{
  uint8_t *p = in_arr(b, n, 1);
  unsigned int h = p ? g_hash(p, n) : 0u;
  free(p);
  return h;
}

/* ---------------------------------------------------------------- trace */
int gd_tr_layer(void *g, int it, int L, int kind, const svOpenArrayHandle out)
{
  const int ne = g_layer_cols(g, L, NULL) * g_info(g, G_Z);
  int16_t *p = malloc(sizeof(int16_t) * (size_t)(ne > 0 ? ne : 1));
  int r = -1;
  if (p && ne > 0 && asize(out) >= ne && (r = g_tr_layer(g, it, L, kind, p)) > 0) out_arr(out, p, r, 2);
  free(p);
  return r;
}
int gd_tr_lane(void *g, int it, int L, int kind, int j, const svOpenArrayHandle out)
{
  const int Z = g_info(g, G_Z);
  int16_t *p = malloc(sizeof(int16_t) * (size_t)Z);
  int r = -1;
  if (p && asize(out) >= Z && (r = g_tr_lane(g, it, L, kind, j, p)) > 0) out_arr(out, p, r, 2);
  free(p);
  return r;
}
int gd_tr_cn(void *g, int it, int L, const svOpenArrayHandle f1, const svOpenArrayHandle f2,
             const svOpenArrayHandle idx, const svOpenArrayHandle sgn)
{
  const int Z = g_info(g, G_Z);
  int16_t *a = malloc(2 * (size_t)Z), *b = malloc(2 * (size_t)Z);
  uint8_t *c = malloc((size_t)Z), *d = malloc((size_t)Z);
  int r = -1;
  if (a && b && c && d && asize(f1) >= Z && asize(f2) >= Z && asize(idx) >= Z && asize(sgn) >= Z &&
      (r = g_tr_cn(g, it, L, a, b, c, d)) > 0) {
    out_arr(f1, a, Z, 2); out_arr(f2, b, Z, 2); out_arr(idx, c, Z, 1); out_arr(sgn, d, Z, 1);
  }
  free(a); free(b); free(c); free(d);
  return r;
}
int gd_tr_par(void *g, int it, int L, const svOpenArrayHandle par)
{
  const int Z = g_info(g, G_Z);
  uint8_t *p = malloc((size_t)Z);
  int r = -1;
  if (p && asize(par) >= Z && (r = g_tr_par(g, it, L, p)) > 0) out_arr(par, p, Z, 1);
  free(p);
  return r;
}
int gd_tr_etb(void *g, int it, const svOpenArrayHandle st)
{
  int s[4], r = -1;
  if (asize(st) >= 4 && (r = g_tr_etb(g, it, s)) == 0) out_arr(st, s, 4, sizeof(int));
  return r;
}
int gd_tr_iter(void *g, int it, const svOpenArrayHandle app, const svOpenArrayHandle hard)
{
  const int n = g_info(g, G_N);
  int16_t *a = malloc(2 * (size_t)n);
  uint8_t *h = malloc((size_t)n);
  int r = -1;
  if (a && h && asize(app) >= n && asize(hard) >= n && (r = g_tr_iter(g, it, a, h)) > 0) {
    out_arr(app, a, n, 2);
    out_arr(hard, h, n, 1);
  }
  free(a); free(h);
  return r;
}

/* ---------------------------------------------------------------- unit kernels */
int gd_shift_fwd(int Z, int s, const svOpenArrayHandle blk, const svOpenArrayHandle lane)
{
  int16_t *b = in_arr(blk, Z, 2), *l = malloc(2 * (size_t)(Z > 0 ? Z : 1));
  int r = -1;
  if (b && l && asize(lane) >= Z) { g_shift_fwd(Z, s, b, l); out_arr(lane, l, Z, 2); r = 0; }
  free(b); free(l);
  return r;
}
int gd_shift_inv(int Z, int s, const svOpenArrayHandle lane, const svOpenArrayHandle blk)
{
  int16_t *l = in_arr(lane, Z, 2), *b = malloc(2 * (size_t)(Z > 0 ? Z : 1));
  int r = -1;
  if (b && l && asize(blk) >= Z) { g_shift_inv(Z, s, l, b); out_arr(blk, b, Z, 2); r = 0; }
  free(b); free(l);
  return r;
}
int gd_corr(void *g, int m) { return g_corr(g, m); }
int gd_cnu(void *g, int dc, const svOpenArrayHandle a, const svOpenArrayHandle rold, const svOpenArrayHandle q,
           const svOpenArrayHandle st)
{
  int16_t *pa = in_arr(a, dc, 2), *pr = in_arr(rold, dc, 2), *pq = malloc(2 * (size_t)(dc > 0 ? dc : 1));
  int s[5], r = -1;
  if (pa && pr && pq && dc > 0 && asize(q) >= dc && asize(st) >= 5) {
    g_cnu(g, dc, pa, pr, pq, s);
    out_arr(q, pq, dc, 2);
    out_arr(st, s, 5, sizeof(int));
    r = 0;
  }
  free(pa); free(pr); free(pq);
  return r;
}
int gd_rsel(int f1, int f2, int idx, int sgn, int sq, int j) { return g_rsel(f1, f2, idx, sgn, sq, j); }
int gd_app_upd(void *g, int a, int rold, int q, int rnew) { return g_app_upd(g, a, rold, q, rnew); }

/* ---------------------------------------------------------------- G6, G7 */
int gd_pack_bits(const svOpenArrayHandle bits, int n, const svOpenArrayHandle bytes)
{
  uint8_t *b = in_arr(bits, n, 1), *o = malloc((size_t)(n + 7) / 8 + 1);
  int r = -1;
  if (b && o && asize(bytes) >= (n + 7) / 8) { g_pack_bits(b, n, o); out_arr(bytes, o, (n + 7) / 8, 1); r = 0; }
  free(b); free(o);
  return r;
}
void gd_status(int iters, int ok, int nunsat, int hchg, int sat, unsigned int *w0, unsigned int *w1)
{
  uint32_t w[2];
  g_status(iters, ok, nunsat, hchg, sat, w);
  *w0 = w[0];
  *w1 = w[1];
}
int gd_llr_sat(int x, int wc) { return g_llr_sat(x, wc); }
int gd_llr_sat_vec(const svOpenArrayHandle in, int n, int wc, const svOpenArrayHandle out)
{
  int8_t *p = in_arr(in, n, 1);
  int r = -1;
  if (p && asize(out) >= n) { r = g_llr_sat_vec(p, n, wc, p); out_arr(out, p, n, 1); }
  free(p);
  return r;
}

/* ---------------------------------------------------------------- channel and frame */
void *gd_ch_open(const char *tlc_path, int days, int pe, double alpha, int page, int G, double step, int levels,
                 int dstep, int w, double scale, int hardA)
{
  char *t = slurp(tlc_path);
  gch_t *h = t ? g_ch_new(t, days, pe, alpha, page, G, step, levels, dstep, w, scale, hardA) : NULL;
  free(t);
  return h;
}
void gd_ch_close(void *h) { g_ch_del(h); }
int gd_frame(void *g, void *h, unsigned long long seed, unsigned long long stream, int zero_cw,
             const svOpenArrayHandle u, const svOpenArrayHandle cw, const svOpenArrayHandle q,
             const svOpenArrayHandle llr)
{
  const int n = g_info(g, G_N), k = g_info(g, G_K);
  uint8_t *pu = malloc((size_t)k + 64), *pc = malloc((size_t)n), *pq = malloc((size_t)n);
  int8_t *pl = malloc((size_t)n);
  int r = -1;
  if (pu && pc && pq && pl && asize(u) >= k && asize(cw) >= n && asize(q) >= n && asize(llr) >= n) {
    r = g_frame(g, h, seed, stream, zero_cw, pu, pc, pq, pl);
    out_arr(u, pu, k, 1); out_arr(cw, pc, n, 1); out_arr(q, pq, n, 1); out_arr(llr, pl, n, 1);
  }
  free(pu); free(pc); free(pq); free(pl);
  return r;
}

/* ---------------------------------------------------------------- channel tables (N4-11, IP2 llr_gen) */
int gd_ch_info(void *h, int what) { return g_ch_info(h, what); }
int gd_ch_reg(void *h, int q) { return (q < 0 || q > 63) ? -1 : g_ch_reg(h, q); }
int gd_ch_llr(void *h, int q) { return (q < 0 || q > 63) ? -128 : g_ch_llr(h, q); }
/* int8 LLR of read region r (llrlut_t.lut[r], numeric.md 5); -128 outside 0..nreg-1 */
int gd_ch_lut(void *h, int r)
{
  const llrlut_t *L = g_ch_lut(h);
  return (r < 0 || r >= g_ch_info(h, G_NREG)) ? -128 : L->lut[r];
}

/* ---------------------------------------------------------------- RNG and cell sampler (N4-12, IP5 chan_emu) */
/* raw xoshiro128** words of rng_seed(seed, stream) (g_rng_words); returns nw or -1 */
int gd_rng_words(unsigned long long seed, unsigned long long stream, const svOpenArrayHandle w, int nw)
{
  uint32_t *p;
  if (nw < 0 || asize(w) < nw) return -1;
  p = malloc(sizeof *p * (size_t)(nw > 0 ? nw : 1));
  if (!p) return -1;
  g_rng_words(seed, stream, p, nw);
  out_arr(w, p, nw, sizeof *p);
  free(p);
  return nw;
}
/* generator state after rng_seed(seed, stream) and skip calls of rng_next: s[0..3] (rng_t.s). The channel part of
 * the frame of g_frame starts with skip = ceil(k / 32) (message words, numeric.md 2), skip = 0 when zero_cw */
int gd_rng_state(unsigned long long seed, unsigned long long stream, int skip, const svOpenArrayHandle s)
{
  rng_t r;
  int i;
  if (skip < 0 || asize(s) < 4) return -1;
  rng_seed(&r, seed, stream);
  for (i = 0; i < skip; i++) (void)rng_next(&r);
  out_arr(s, r.s, 4, sizeof r.s[0]);
  return 0;
}
/* sampling table T[s][j] (g_ch_T), state of a cell (g_ch_state), grid region of a cell (g_ch_q, numeric.md 3.2) */
unsigned int gd_ch_T(void *h, int s, int j)
{
  return (s < 0 || s >= g_ch_info(h, G_NSTATE) || j < 0 || j >= g_ch_info(h, G_NPT)) ? 0u : g_ch_T(h, s, j);
}
int gd_ch_state(void *h, int bit, unsigned int r1) { return g_ch_state(h, bit, r1); }
int gd_ch_q(void *h, int bit, unsigned int r1, unsigned int u) { return g_ch_q(h, bit, r1, u); }
