#include "gapi.h"
#include <string.h>
#include "chan.h"
#include "code.h"
#include "dec_fix.h"
#include "enc.h"
#include "llr.h"
#include "plat.h"
#include "rng.h"
#include "sense.h"

struct gctx {
  code_t c;
  dfix_cfg_t fc;
  dfix_t d;
  int have_d;
  uint8_t *u, *cw, *q;   /* frame scratch (k, n, n) */
  int8_t *llr;
  /* trace */
  int tr_on, tr_iters, tr_le;   /* recorded iterations capacity, max layer edges */
  int16_t *tl;                  /* [it][L][kind 5][le] */
  int16_t *tf1, *tf2;           /* [it][m] */
  uint8_t *tidx, *tsgn;         /* [it][m] */
  int16_t *tapp;                /* [it][n] */
  uint8_t *thard;               /* [it][n] */
  int tr_used;                  /* iterations recorded in the last traced decode */
};

struct gch {
  chan_t ch;
  grid_t g;
  rdcfg_t rc;
  llrlut_t L;
};

/* ------------------------------------------------------------------------------- context */
int g_cfg(gctx_t *g, int wc, int wm, int wa, int corr, int par, int iters, int et, int aupd)
{
  dfix_cfg_t fc;
  memset(&fc, 0, sizeof fc);
  fc.wc = wc; fc.wm = wm; fc.wa = wa; fc.corr = corr;
  if (corr == DF_NMS) fc.nms_num = par; else fc.oms_beta = par;
  fc.iters = iters; fc.et = et; fc.aupd = aupd;
  if (g->have_d) { dfix_free(&g->d); g->have_d = 0; }
  if (dfix_init(&g->d, &g->c, &fc)) return -1;
  g->have_d = 1;
  g->fc = fc;
  return 0;
}

int g_cfg_default(gctx_t *g) { return g_cfg(g, 6, 7, 8, DF_NMS, 12, 20, DF_ET_A, DF_AUPD_EXACT); }

gctx_t *g_new(const char *qc_text)
{
  gctx_t *g = plat_alloc(sizeof *g);
  if (!g) return NULL;
  if (code_parse_qc(&g->c, qc_text) || !g->c.ddiag) { plat_free(g); return NULL; }
  g->u = plat_alloc((size_t)g->c.k + 64);
  g->cw = plat_alloc((size_t)g->c.n);
  g->q = plat_alloc((size_t)g->c.n);
  g->llr = plat_alloc((size_t)g->c.n);
  if (!g->u || !g->cw || !g->q || !g->llr || g_cfg_default(g)) { g_del(g); return NULL; }
  return g;
}

static void tr_free(gctx_t *g)
{
  plat_free(g->tl); plat_free(g->tf1); plat_free(g->tf2); plat_free(g->tidx); plat_free(g->tsgn);
  plat_free(g->tapp); plat_free(g->thard);
  g->tl = NULL; g->tf1 = g->tf2 = NULL; g->tidx = g->tsgn = NULL; g->tapp = NULL; g->thard = NULL;
  g->tr_iters = 0;
  g->tr_used = 0;
}

void g_del(gctx_t *g)
{
  if (!g) return;
  tr_free(g);
  if (g->have_d) dfix_free(&g->d);
  plat_free(g->u); plat_free(g->cw); plat_free(g->q); plat_free(g->llr);
  if (g->c.row_ptr) code_free(&g->c);
  plat_free(g);
}

int g_info(const gctx_t *g, int what)
{
  switch (what) {
  case G_N: return g->c.n;
  case G_K: return g->c.k;
  case G_M: return g->c.m;
  case G_MB: return g->c.mb;
  case G_NB: return g->c.nb;
  case G_Z: return g->c.Z;
  case G_NEDGE: return g->c.nedge;
  case G_DCMAX: return g->c.dc_max;
  case G_DVMAX: return g->c.dv_max;
  case G_ITERS: return g->fc.iters;
  case G_WC: return g->fc.wc;
  case G_WM: return g->fc.wm;
  case G_WA: return g->fc.wa;
  case G_AUPD: return g->fc.aupd;
  case G_ET: return g->fc.et;
  default: return -1;
  }
}

int g_shift(const gctx_t *g, int r, int c)
{
  if (r < 0 || r >= g->c.mb || c < 0 || c >= g->c.nb) return -1;
  return g->c.S[r * g->c.nb + c];
}

int g_layer_cols(const gctx_t *g, int L, int *cols)
{
  int c, dc = 0;
  if (L < 0 || L >= g->c.mb) return -1;
  for (c = 0; c < g->c.nb; c++)
    if (g->c.S[L * g->c.nb + c] >= 0) { if (cols) cols[dc] = c; dc++; }
  return dc;
}

/* ------------------------------------------------------------------------------- decoder */
static int finish(gctx_t *g, uint8_t *hard, int *iters, int *synd)
{
  if (hard) memcpy(hard, g->d.hard, (size_t)g->c.n);
  if (iters) *iters = g->d.iters_used;
  if (synd) *synd = code_syndrome(&g->c, g->d.hard);
  return g->d.ok;
}

int g_decode(gctx_t *g, const int8_t *llr, uint8_t *hard, int *iters, int *synd)
{
  g->d.hook = NULL;
  dfix_decode(&g->d, llr);
  return finish(g, hard, iters, synd);
}

int g_syndrome(const gctx_t *g, const uint8_t *x) { return code_syndrome(&g->c, x); }

int g_encode(const gctx_t *g, const uint8_t *u, uint8_t *cw) { return enc_qc(&g->c, u, cw); }

uint32_t g_hash(const uint8_t *b, int n)
{
  uint32_t h = 0x811C9DC5u;
  int i;
  for (i = 0; i < n; i++) { h ^= b[i]; h *= 0x01000193u; }
  return h;
}

void g_bits_hex(const uint8_t *bits, int n, char *out)
{
  static const char hx[] = "0123456789abcdef";
  int k, j;
  for (k = 0; k < (n + 3) / 4; k++) {
    int v = 0;
    for (j = 0; j < 4 && 4 * k + j < n; j++) v |= (bits[4 * k + j] & 1) << j;
    out[k] = hx[v];
  }
  out[(n + 3) / 4] = 0;
}

/* ------------------------------------------------------------------------------- trace */
static int16_t *tl_at(const gctx_t *g, int it, int L, int kind)
{
  return g->tl + (((size_t)it * g->c.mb + L) * 5 + kind) * g->tr_le;
}

static void tr_hook(void *user, int ev, const dfix_t *d, int it, int L)
{
  gctx_t *g = user;
  const code_t *c = d->c;
  if (it < 0 || it >= g->tr_iters) return;
  if (ev == DF_EV_LAYER_IN) {
    const int ne = d->layer_edges;
    memcpy(tl_at(g, it, L, G_LI), d->lane_in, sizeof(int16_t) * ne);
    memcpy(tl_at(g, it, L, G_Q), d->q, sizeof(int16_t) * ne);
    memcpy(tl_at(g, it, L, G_ROLD), d->rold, sizeof(int16_t) * ne);
    memcpy(g->tf1 + (size_t)it * c->m + L * c->Z, d->min1 + L * c->Z, sizeof(int16_t) * c->Z);
    memcpy(g->tf2 + (size_t)it * c->m + L * c->Z, d->min2 + L * c->Z, sizeof(int16_t) * c->Z);
    memcpy(g->tidx + (size_t)it * c->m + L * c->Z, d->idx + L * c->Z, (size_t)c->Z);
    memcpy(g->tsgn + (size_t)it * c->m + L * c->Z, d->sgn + L * c->Z, (size_t)c->Z);
  } else if (ev == DF_EV_LAYER_OUT) {
    const int ne = d->layer_edges;
    memcpy(tl_at(g, it, L, G_RNEW), d->rnew, sizeof(int16_t) * ne);
    memcpy(tl_at(g, it, L, G_LO), d->lane_out, sizeof(int16_t) * ne);
  } else if (ev == DF_EV_ITER_END) {
    memcpy(g->tapp + (size_t)it * c->n, d->app, sizeof(int16_t) * c->n);
    memcpy(g->thard + (size_t)it * c->n, d->hard, (size_t)c->n);
    g->tr_used = it + 1;
  }
}

int g_decode_trace(gctx_t *g, const int8_t *llr, uint8_t *hard, int *iters, int *synd)
{
  const code_t *c = &g->c;
  int L, le = 0;
  for (L = 0; L < c->mb; L++) {
    int x = c->row_ptr[(L + 1) * c->Z] - c->row_ptr[L * c->Z];
    if (x > le) le = x;
  }
  if (g->tr_iters < g->fc.iters || g->tr_le != le) {
    size_t it = (size_t)g->fc.iters;
    tr_free(g);
    g->tl = plat_alloc(sizeof(int16_t) * it * c->mb * 5 * le);
    g->tf1 = plat_alloc(sizeof(int16_t) * it * c->m);
    g->tf2 = plat_alloc(sizeof(int16_t) * it * c->m);
    g->tidx = plat_alloc(it * c->m);
    g->tsgn = plat_alloc(it * c->m);
    g->tapp = plat_alloc(sizeof(int16_t) * it * c->n);
    g->thard = plat_alloc(it * c->n);
    if (!g->tl || !g->tf1 || !g->tf2 || !g->tidx || !g->tsgn || !g->tapp || !g->thard) { tr_free(g); return -1; }
    g->tr_iters = (int)it;
    g->tr_le = le;
  }
  g->tr_used = 0;
  g->d.hook = tr_hook;
  g->d.user = g;
  dfix_decode(&g->d, llr);
  g->d.hook = NULL;
  return finish(g, hard, iters, synd);
}

static int layer_ne(const gctx_t *g, int L) { return g->c.row_ptr[(L + 1) * g->c.Z] - g->c.row_ptr[L * g->c.Z]; }

int g_tr_layer(const gctx_t *g, int it, int L, int kind, int16_t *out)
{
  int ne;
  if (it < 0 || it >= g->tr_used || L < 0 || L >= g->c.mb || kind < G_LI || kind > G_LO) return -1;
  ne = layer_ne(g, L);
  memcpy(out, tl_at(g, it, L, kind), sizeof(int16_t) * ne);
  return ne;
}

int g_tr_lane(const gctx_t *g, int it, int L, int kind, int j, int16_t *out)
{
  int ne, dc, i;
  const int16_t *p;
  if (it < 0 || it >= g->tr_used || L < 0 || L >= g->c.mb || kind < G_LI || kind > G_LO) return -1;
  ne = layer_ne(g, L);
  dc = ne / g->c.Z;   /* weight-1 circulants: every check of a layer has the same degree */
  if (j < 0 || j >= dc) return -1;
  p = tl_at(g, it, L, kind);
  for (i = 0; i < g->c.Z; i++) out[i] = p[i * dc + j];
  return g->c.Z;
}

int g_tr_cn(const gctx_t *g, int it, int L, int16_t *f1, int16_t *f2, uint8_t *idx, uint8_t *sgn)
{
  size_t o;
  if (it < 0 || it >= g->tr_used || L < 0 || L >= g->c.mb) return -1;
  o = (size_t)it * g->c.m + (size_t)L * g->c.Z;
  if (f1) memcpy(f1, g->tf1 + o, sizeof(int16_t) * g->c.Z);
  if (f2) memcpy(f2, g->tf2 + o, sizeof(int16_t) * g->c.Z);
  if (idx) memcpy(idx, g->tidx + o, (size_t)g->c.Z);
  if (sgn) memcpy(sgn, g->tsgn + o, (size_t)g->c.Z);
  return g->c.Z;
}

int g_tr_iter(const gctx_t *g, int it, int16_t *app, uint8_t *hard)
{
  if (it < 0 || it >= g->tr_used) return -1;
  if (app) memcpy(app, g->tapp + (size_t)it * g->c.n, sizeof(int16_t) * g->c.n);
  if (hard) memcpy(hard, g->thard + (size_t)it * g->c.n, (size_t)g->c.n);
  return g->c.n;
}

/* ------------------------------------------------------------------------------- unit kernels */
void g_shift_fwd(int Z, int s, const int16_t *blk, int16_t *lane)
{
  int i;
  for (i = 0; i < Z; i++) lane[i] = blk[(i + s) % Z];
}

void g_shift_inv(int Z, int s, const int16_t *lane, int16_t *blk)
{
  int i;
  for (i = 0; i < Z; i++) blk[(i + s) % Z] = lane[i];
}

int g_corr(const gctx_t *g, int m) { return df_corr(&g->fc, m); }

void g_cnu(const gctx_t *g, int dc, const int16_t *a, const int16_t *rold, int16_t *q, int *st)
{
  const int mmax = (1 << (g->fc.wm - 1)) - 1;
  int m1 = mmax, m2 = mmax, id = 0, sg = 0, par = 0, j;
  for (j = 0; j < dc; j++) {
    const int x = df_sat(a[j] - rold[j], mmax);
    const int mag = x < 0 ? -x : x;
    q[j] = (int16_t)x;
    par ^= a[j] < 0;
    sg ^= x < 0;
    if (mag < m1) { m2 = m1; m1 = mag; id = j; }
    else if (mag < m2) m2 = mag;
  }
  st[0] = df_corr(&g->fc, m1);
  st[1] = df_corr(&g->fc, m2);
  st[2] = id;
  st[3] = sg;
  st[4] = par;
}

int g_rsel(int f1, int f2, int idx, int sgn, int sq, int j)
{
  int m = (j == idx) ? f2 : f1;
  return (sgn ^ sq) ? -m : m;
}

int g_app_upd(const gctx_t *g, int a, int rold, int q, int rnew)
{
  const int amax = (1 << (g->fc.wa - 1)) - 1;
  const int base = g->fc.aupd == DF_AUPD_EXACT ? a - rold : q;
  return df_sat(base + rnew, amax);
}

/* ------------------------------------------------------------------------------- channel */
gch_t *g_ch_new(const char *tlc_text, int days, int pe, double alpha, int page, int G, double step,
                int levels, int dstep, int w, double scale, int hardA)
{
  double mu[8], sg[8];
  gch_t *h = plat_alloc(sizeof *h);
  if (!h) return NULL;
  if (chan_tlc_lookup(tlc_text, days, pe, mu, sg) || chan_tlc(&h->ch, mu, sg, alpha) ||
      grid_build(&h->g, &h->ch, page, G, step, NULL) || rdcfg_make(&h->rc, &h->g, levels, dstep, NULL)) {
    plat_free(h);
    return NULL;
  }
  if (levels == 1) llr_build_hard(&h->L, &h->rc, w, hardA);
  else llr_build(&h->L, &h->g, &h->ch, &h->rc, w, scale);
  return h;
}

void g_ch_del(gch_t *h)
{
  if (!h) return;
  chan_free(&h->ch);
  plat_free(h);
}

int g_ch_info(const gch_t *h, int what)
{
  switch (what) {
  case G_NPT: return h->g.npt;
  case G_NREG: return h->rc.nreg;
  case G_NSTATE: return h->g.nstate;
  case G_OTHER_BITS: return h->g.other_bits;
  case G_LEVELS: return h->rc.levels;
  default: return -1;
  }
}

uint32_t g_ch_T(const gch_t *h, int s, int j) { return h->g.T[s][j]; }

int g_ch_state(const gch_t *h, int bit, uint32_t r1)
{
  return h->g.state_of[bit & 1][h->g.other_bits ? (int)(r1 >> (32 - h->g.other_bits)) : 0];
}

int g_ch_q(const gch_t *h, int bit, uint32_t r1, uint32_t u)
{
  const uint32_t *T = h->g.T[g_ch_state(h, bit, r1)];
  int j, cnt = 0;
  for (j = 0; j < h->g.npt; j++) cnt += u >= T[j];
  return cnt;
}

int g_ch_reg(const gch_t *h, int q) { return h->rc.map[q]; }
int g_ch_llr(const gch_t *h, int q) { return h->L.full[q]; }

double g_ch_llr_f(const gch_t *h, int q)
{
  uint8_t qq = (uint8_t)q;
  double x;
  llr_map_f(&h->L, &h->rc, &qq, 1, &x);
  return x;
}

double g_ch_rber(const gch_t *h) { return rber_analytic(&h->g, &h->ch, &h->rc); }
const void *g_ch_grid(const gch_t *h) { return &h->g; }
const void *g_ch_rdcfg(const gch_t *h) { return &h->rc; }
const void *g_ch_lut(const gch_t *h) { return &h->L; }

/* ------------------------------------------------------------------------------- frame */
int g_frame(const gctx_t *g, const gch_t *h, uint64_t seed, uint64_t stream, int zero_cw,
            uint8_t *u, uint8_t *cw, uint8_t *q, int8_t *llr)
{
  const int n = g->c.n, k = g->c.k;
  uint8_t *uu = u ? u : g->u, *cc = cw ? cw : g->cw, *qq = q ? q : g->q;
  int8_t *ll = llr ? llr : g->llr;
  rng_t r;
  int i;
  rng_seed(&r, seed, stream);
  if (!zero_cw) {
    for (i = 0; i < k; i += 32) {
      uint32_t w = rng_next(&r);
      int j;
      for (j = 0; j < 32 && i + j < k; j++) uu[i + j] = (w >> j) & 1;
    }
  } else memset(uu, 0, (size_t)k);
  if (enc_qc(&g->c, uu, cc)) return -1;
  chan_sample(&h->g, cc, n, &r, qq);
  llr_map(&h->L, qq, n, ll);
  return 0;
}

void g_rng_words(uint64_t seed, uint64_t stream, uint32_t *w, int nw)
{
  rng_t r;
  int i;
  rng_seed(&r, seed, stream);
  for (i = 0; i < nw; i++) w[i] = rng_next(&r);
}
