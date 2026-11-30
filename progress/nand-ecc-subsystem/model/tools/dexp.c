/* Experimental layered min-sum with variant switches (see dexp.h). PC tool, not the golden. */
#include "dexp.h"
#include <stdlib.h>
#include <string.h>

int dexp_corr(const dexp_cfg_t *cfg, int m)
{
  if (cfg->f.corr == DF_NMS) {
    int x = m * cfg->f.nms_num;
    if (cfg->rnd == 1) x += 8;
    else if (cfg->rnd == 2) x += 15;
    m = x >> 4;
  } else {
    m -= cfg->f.oms_beta;
    if (m < 0) m = 0;
  }
  if (cfg->rcap > 0 && m > cfg->rcap) m = cfg->rcap;
  return m;
}

void dexp_free(dexp_t *d)
{
  free(d->app); free(d->R); free(d->ch); free(d->qbuf); free(d->app0); free(d->hard);
  memset(d, 0, sizeof *d);
}

int dexp_init(dexp_t *d, const code_t *c, const dexp_cfg_t *cfg)
{
  memset(d, 0, sizeof *d);
  if (!c->qc || cfg->f.wm < cfg->f.wc || cfg->f.wa < cfg->f.wm || cfg->f.wa > 15 || cfg->f.iters < 1 ||
      cfg->f.iters >= DX_MAXIT) return -1;
  d->c = c;
  d->cfg = *cfg;
  d->mmax = (1 << (cfg->f.wm - 1)) - 1;
  d->amax = (1 << (cfg->f.wa - 1)) - 1;
  d->mmin = cfg->asym ? -(d->mmax + 1) : -d->mmax;
  d->amin = cfg->asym ? -(d->amax + 1) : -d->amax;
  d->fmax = dexp_corr(cfg, cfg->asym ? d->mmax + 1 : d->mmax);
  d->app = calloc(c->n, sizeof(int16_t));
  d->app0 = calloc(c->n, sizeof(int16_t));
  d->ch = calloc(c->n, sizeof(int16_t));
  d->R = calloc(c->nedge, sizeof(int16_t));
  d->qbuf = calloc(c->nedge, sizeof(int16_t));
  d->hard = calloc(c->n, 1);
  return (d->app && d->app0 && d->ch && d->R && d->qbuf && d->hard) ? 0 : -1;
}

static inline int clip(int x, int lo, int hi) { return x > hi ? hi : (x < lo ? lo : x); }

/* one check: phase 1 over its edges (reading APP from src), phase 2 writes R and APP (to dst) */
static void check_update(dexp_t *d, int it, int L, int ck, const int16_t *src, int16_t *dst, int *par_out,
                         int *chg_out, dexp_st_t *st)
{
  const code_t *c = d->c;
  const int b = c->row_ptr[ck], dc = c->row_ptr[ck + 1] - b;
  const int big = d->mmax - d->mmin;   /* > any |q| */
  int m1 = big, m2 = big, id = 0, sg = 0, par = 0, j;
  for (j = 0; j < dc; j++) {
    const int e = b + j, v = c->row_var[e];
    const int a = src[v], qw = a - d->R[e];
    const int q = clip(qw, d->mmin, d->mmax);
    const int mag = q < 0 ? -q : q;
    d->qbuf[e] = (int16_t)q;
    par ^= a < 0;
    sg ^= q < 0;
    if (mag < m1) { m2 = m1; m1 = mag; id = j; }
    else if (mag < m2) m2 = mag;
    if (st) {
      if (q != qw) { st->qclip++; st->qclip_amt += qw > q ? qw - q : q - qw; }
      if (d->ref && ((q < 0) != d->ref[v])) st->qwrong++;
    }
  }
  /* golden initial m1 = m2 = mmax: identical results since |q| <= mmax (symmetric); for asym the
   * magnitude mmax + 1 occurs and big keeps the order */
  if (!d->cfg.asym) { if (m1 > d->mmax) m1 = d->mmax; if (m2 > d->mmax) m2 = d->mmax; }
  *par_out |= par;
  {
    const int f1 = dexp_corr(&d->cfg, m1), f2 = dexp_corr(&d->cfg, m2);
    for (j = 0; j < dc; j++) {
      const int e = b + j, v = c->row_var[e];
      const int q = d->qbuf[e];
      const int m = (j == id) ? f2 : f1;
      const int rn = (sg ^ (q < 0)) ? -m : m;
      const int ro = d->R[e];
      const int a = src[v];
      const int qw = a - ro;
      int an;
      if (d->cfg.flood) {
        d->R[e] = (int16_t)rn;
        if (d->ehook) d->ehook(d->user, it, L, v, e, a, ro, qw, q, rn, 0);
        continue;
      }
      an = (d->cfg.appw ? qw : q) + rn;
      if (st && (an > d->amax || an < d->amin)) st->appsat++;
      an = clip(an, d->amin, d->amax);
      d->R[e] = (int16_t)rn;
      dst[v] = (int16_t)an;
      if (st && (rn == d->fmax || rn == -d->fmax)) st->rmax++;
      if ((an < 0) != d->hard[v]) {
        d->hard[v] = an < 0;
        *chg_out = 1;
        if (st && d->ref) { if (d->hard[v] != d->ref[v]) st->g2b++; else st->b2g++; }
      }
      if (d->ehook) d->ehook(d->user, it, L, v, e, a, ro, qw, q, rn, an);
    }
  }
}

int dexp_decode(dexp_t *d, const int8_t *llr)
{
  const code_t *c = d->c;
  const int Z = c->Z, mb = c->mb;
  int v, it, L, i;
  memset(d->R, 0, sizeof(int16_t) * c->nedge);
  for (v = 0; v < c->n; v++) {
    d->app[v] = d->ch[v] = llr[v];
    d->hard[v] = llr[v] < 0;
  }
  d->ok = 0;
  if (d->stat_on) memset(d->st, 0, sizeof d->st);
  for (it = 0; it < d->cfg.f.iters; it++) {
    dexp_st_t *st = d->stat_on ? &d->st[it] : NULL;
    int par = 0, chg = 0;
    if (d->cfg.flood) {
      memcpy(d->app0, d->app, sizeof(int16_t) * c->n);
      for (L = 0; L < mb; L++)
        for (i = 0; i < Z; i++) check_update(d, it, L, L * Z + i, d->app0, d->app, &par, &chg, st);
      for (v = 0; v < c->n; v++) {
        int s = d->ch[v], k;
        for (k = c->col_ptr[v]; k < c->col_ptr[v + 1]; k++) s += d->R[c->col_edge[k]];
        if (st && (s > d->amax || s < d->amin)) st->appsat++;
        s = clip(s, d->amin, d->amax);
        d->app[v] = (int16_t)s;
        if ((s < 0) != d->hard[v]) {
          d->hard[v] = s < 0; chg = 1;
          if (st && d->ref) { if (d->hard[v] != d->ref[v]) st->g2b++; else st->b2g++; }
        }
      }
    } else {
      for (L = 0; L < mb; L++) {
        int pl = 0;
        for (i = 0; i < Z; i++) { int p1 = 0; check_update(d, it, L, L * Z + i, d->app, d->app, &p1, &chg, st); pl |= p1; }
        par |= pl;
      }
    }
    if (st) {
      int k;
      st->unsat = code_syndrome(c, d->hard);
      if (d->ref) { st->nerr = 0; for (v = 0; v < c->n; v++) st->nerr += d->hard[v] != d->ref[v]; }
      for (v = 0; v < c->n; v++) {
        int s = d->ch[v];
        for (k = c->col_ptr[v]; k < c->col_ptr[v + 1]; k++) s += d->R[c->col_edge[k]];
        if (s != d->app[v]) { st->incons++; st->incons_amt += s > d->app[v] ? s - d->app[v] : d->app[v] - s; }
      }
    }
    if (d->cfg.f.et == DF_ET_A) {
      if (code_syndrome(c, d->hard) == 0) { d->ok = 1; it++; break; }
    } else if (d->cfg.f.et == DF_ET_B) {
      if (!par && !chg) { d->ok = 1; it++; break; }
    }
  }
  d->iters_used = it;
  if (d->cfg.f.et == DF_ET_NONE) d->ok = code_syndrome(c, d->hard) == 0;
  return d->ok;
}
