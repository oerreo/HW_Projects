/* N2b mechanism probe: per-frame scan and value-level traces of the experimental decoder (dexp.c).
 * No arguments; CFG keys (channel keys as in fer.c):
 *   code, chan awgn|tlc, pt <x>, pidx <point index used for the seed>, seed, awgn_scale, (tlc keys)
 *   decs <exp specs>   decoder 0 is traced; the others are run on the same frames for comparison
 *   f0, f1             frame range to scan
 *   trace <frame>      >= 0: per-layer statistics of that frame and the history of one variable that
 *                      flips correct->wrong in the layer with the most such flips
 *   out <path>
 * Frame generation is identical to fer.c (rng_seed(seed ^ (pidx << 48), frame)). */
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "io.h"
#include "dexp.h"
#include "../src/chan.h"
#include "../src/enc.h"
#include "../src/llr.h"
#include "../src/rng.h"
#include "../src/sense.h"

#define MAXD 8
#define MAXL 16
typedef struct {
  long qclip, qwrong, g2b, b2g, rwrong, rbig_wrong, napp_sat;
} lst_t;

static struct {
  dexp_t *d;
  const uint8_t *cw;
  lst_t ls[DX_MAXIT][MAXL];
  int pass, tv, tit0, tit1;   /* pass 2: trace variable tv in iterations tit0..tit1 */
  int bit, bL, fv, tck;       /* first correct->wrong flip after the best iteration, its variable and check */
  FILE *fo;
} G;

static int parse_exp(dexp_cfg_t *x, const char *s)
{
  char buf[128], *tok, *sv;
  memset(x, 0, sizeof *x);
  x->f.wc = 6; x->f.wm = 6; x->f.wa = 8; x->f.corr = DF_NMS; x->f.nms_num = 12; x->f.iters = 20; x->f.et = DF_ET_A;
  strncpy(buf, s, sizeof buf - 1); buf[sizeof buf - 1] = 0;
  tok = strtok_r(buf, ":", &sv);
  if (!tok || strcmp(tok, "exp")) return -1;
  while ((tok = strtok_r(NULL, ":", &sv))) {
    if (!strncmp(tok, "w=", 2)) { if (sscanf(tok + 2, "%d,%d,%d", &x->f.wc, &x->f.wm, &x->f.wa) != 3) return -1; }
    else if (!strncmp(tok, "nms=", 4)) { x->f.corr = DF_NMS; x->f.nms_num = atoi(tok + 4); }
    else if (!strncmp(tok, "oms=", 4)) { x->f.corr = DF_OMS; x->f.oms_beta = atoi(tok + 4); }
    else if (!strncmp(tok, "it=", 3)) x->f.iters = atoi(tok + 3);
    else if (!strcmp(tok, "et=a")) x->f.et = DF_ET_A;
    else if (!strcmp(tok, "et=b")) x->f.et = DF_ET_B;
    else if (!strcmp(tok, "et=none")) x->f.et = DF_ET_NONE;
    else if (!strncmp(tok, "appw=", 5)) x->appw = atoi(tok + 5);
    else if (!strncmp(tok, "rcap=", 5)) x->rcap = atoi(tok + 5);
    else if (!strncmp(tok, "rnd=", 4)) x->rnd = atoi(tok + 4);
    else if (!strcmp(tok, "asym")) x->asym = 1;
    else if (!strcmp(tok, "flood")) x->flood = 1;
    else return -1;
  }
  return 0;
}

static int check_of(const code_t *c, int e)
{
  int lo = 0, hi = c->m - 1;
  while (lo < hi) { int mid = (lo + hi + 1) / 2; if (c->row_ptr[mid] <= e) lo = mid; else hi = mid - 1; }
  return lo;
}

static int vsum(const dexp_t *d, int v)
{
  const code_t *c = d->c;
  int s = d->ch[v], k;
  for (k = c->col_ptr[v]; k < c->col_ptr[v + 1]; k++) s += d->R[c->col_edge[k]];
  return s;
}

static void ehook(void *user, int it, int L, int v, int e, int a, int ro, int qw, int q, int rn, int an)
{
  const uint8_t b = G.cw[v];
  (void)user;
  if (G.pass == 1) {
    lst_t *s = &G.ls[it][L];
    if (q != qw) s->qclip++;
    if ((q < 0) != b) s->qwrong++;
    if (rn != 0 && (rn < 0) != b) { s->rwrong++; if ((rn < 0 ? -rn : rn) >= G.d->fmax / 2) s->rbig_wrong++; }
    if ((a < 0) != (an < 0)) { if ((an < 0) != b) s->g2b++; else s->b2g++; }
    if (an == G.d->amax || an == G.d->amin) s->napp_sat++;
    if (it == G.bit && L == G.bL && G.fv < 0 && (a < 0) == b && (an < 0) != b) G.fv = v;
  } else if (G.pass == 2 && v == G.tv && it >= G.tit0 && it <= G.tit1) {
    fprintf(G.fo, "  it %2d L %d e %6d ck %5d  APPin %4d Rold %4d Qw %4d Q %4d Rnew %4d APPout %4d  ch+sumR %4d  bit %d\n",
            it, L, e, check_of(G.d->c, e), a, ro, qw, q, rn, an, vsum(G.d, v), b);
    if (it == G.bit && L == G.bL) G.tck = check_of(G.d->c, e);
  } else if (G.pass == 3 && (it == G.bit || it == G.bit - 1) && L == G.bL && check_of(G.d->c, e) == G.tck) {
    fprintf(G.fo, "  ck %5d it %2d v %5d bit %d ch %4d APPin %4d Rold %4d Qw %4d Q %4d Rnew %4d APPout %4d ch+sumR %4d%s\n",
            G.tck, it, v, b, G.d->ch[v], a, ro, qw, q, rn, an, vsum(G.d, v), v == G.tv ? "  <- traced" : "");
  }
}

int main(void)
{
  code_t code;
  chan_t ch;
  grid_t grid;
  rdcfg_t rc;
  llrlut_t lut;
  dexp_t dx[MAXD];
  dexp_cfg_t xc[MAXD];
  int nd = 0, n, k, i, chan_kind;
  long f, f0, f1, seed, pidx, tframe;
  double x, sigma = 0, sc;
  char decs[1024], *tok, *sv;
  uint8_t *u, *cw, *q;
  int8_t *lq;
  FILE *fo;
  long fe[MAXD] = {0}, und[MAXD] = {0}, frames = 0;
  long dist_hist[8] = {0};   /* Hamming distance of undetected words of decoder 0: <50,<200,<500,<1000,<2000,<4000,>=4000 */
  char *tabtxt = NULL;

  if (cfg_load() || io_code(&code, cfg_s("code", "")) || !code.ddiag) { fprintf(stderr, "config/code\n"); return 1; }
  n = code.n; k = code.k;
  chan_kind = !strcmp(cfg_s("chan", "awgn"), "awgn") ? 0 : 1;
  x = cfg_d("pt", 4.2); pidx = cfg_i("pidx", 0); seed = cfg_i("seed", 1);
  f0 = cfg_i("f0", 0); f1 = cfg_i("f1", 100); tframe = cfg_i("trace", -1);
  sc = cfg_d("awgn_scale", 2.0);
  strncpy(decs, cfg_s("decs", "exp:w=6,6,8"), sizeof decs - 1); decs[sizeof decs - 1] = 0;
  for (tok = strtok_r(decs, " \t", &sv); tok && nd < MAXD; tok = strtok_r(NULL, " \t", &sv)) {
    if (parse_exp(&xc[nd], tok) || dexp_init(&dx[nd], &code, &xc[nd])) { fprintf(stderr, "bad spec %s\n", tok); return 1; }
    nd++;
  }
  fo = fopen(cfg_s("out", "dtr.out"), "w");
  if (!fo) return 1;
  G.fo = fo;
  if (chan_kind == 0) {
    double rate = cfg_d("rate", (double)k / n);
    sigma = sqrt(1.0 / (2.0 * rate * pow(10.0, x / 10.0)));
  } else {
    double mu[8], sg[8];
    int lev = (int)cfg_i("sense", 1);
    tabtxt = io_read(cfg_s("tlc_tab", "../data/params/tlc_cui2021.txt"), NULL);
    if (!tabtxt || chan_tlc_lookup(tabtxt, (int)cfg_i("days", 15), (int)cfg_i("pe", 500), mu, sg) ||
        chan_tlc(&ch, mu, sg, x)) return 1;
    if (grid_build(&grid, &ch, (int)cfg_i("page", 0), (int)cfg_i("grid_g", 15), cfg_d("grid_step", 2.0), NULL)) return 1;
    if (rdcfg_make(&rc, &grid, lev, (int)cfg_i("dstep", 2), NULL)) return 1;
    if (lev == 1) llr_build_hard(&lut, &rc, (int)cfg_i("lut_w", 6), (int)cfg_i("hardA", 15));
    else llr_build(&lut, &grid, &ch, &rc, (int)cfg_i("lut_w", 6), cfg_d("lut_scale", 2.0));
  }
  u = calloc(k + 64, 1); cw = calloc(n, 1); q = calloc(n, 1); lq = calloc(n, 1);
  fprintf(fo, "# pt %g pidx %ld seed %ld frames %ld..%ld\n", x, pidx, seed, f0, f1 - 1);
  for (i = 0; i < nd; i++) fprintf(fo, "# dec%d appw %d rcap %d asym %d rnd %d flood %d w %d,%d,%d corr %d num %d beta %d it %d et %d\n",
                                   i, xc[i].appw, xc[i].rcap, xc[i].asym, xc[i].rnd, xc[i].flood, xc[i].f.wc, xc[i].f.wm,
                                   xc[i].f.wa, xc[i].f.corr, xc[i].f.nms_num, xc[i].f.oms_beta, xc[i].f.iters, xc[i].f.et);
  if (tframe >= 0) { f0 = tframe; f1 = tframe + 1; }
  for (f = f0; f < f1; f++) {
    rng_t r;
    int d;
    rng_seed(&r, (uint64_t)seed ^ ((uint64_t)pidx << 48), (uint64_t)f);
    for (i = 0; i < k; i += 32) {
      uint32_t w32 = rng_next(&r);
      int j;
      for (j = 0; j < 32 && i + j < k; j++) u[i + j] = (w32 >> j) & 1;
    }
    enc_qc(&code, u, cw);
    if (chan_kind == 0) {
      for (i = 0; i < n; i++) {
        double y = (cw[i] ? -1.0 : 1.0) + sigma * rng_gauss(&r);
        lq[i] = (int8_t)llr_quant(2.0 * y / (sigma * sigma), sc, xc[0].f.wc);
      }
    } else {
      chan_sample(&grid, cw, n, &r, q);
      llr_map(&lut, q, n, lq);
    }
    frames++;
    {
      int res[MAXD][2];
      int any = 0;
      for (d = 0; d < nd; d++) {
        int ok, ne = 0;
        dx[d].ref = cw;
        dx[d].stat_on = 1;
        ok = dexp_decode(&dx[d], lq);
        for (i = 0; i < n; i++) ne += dx[d].hard[i] != cw[i];
        res[d][0] = ok; res[d][1] = ne;
        if (ne) { fe[d]++; if (ok) und[d]++; any = 1; }
      }
      if (res[0][1] && res[0][0]) {
        int h = res[0][1], b = h < 50 ? 0 : h < 200 ? 1 : h < 500 ? 2 : h < 1000 ? 3 : h < 2000 ? 4 : h < 4000 ? 5 : 6;
        dist_hist[b]++;
      }
      if (any || tframe >= 0) {
        int it, chmag = 0;
        for (i = 0; i < n; i++) if ((lq[i] < 0) != cw[i]) chmag++;
        fprintf(fo, "F %ld hard_err_in %d", f, chmag);
        for (d = 0; d < nd; d++) fprintf(fo, " | d%d ok %d err %d it %d", d, res[d][0], res[d][1], dx[d].iters_used);
        fprintf(fo, "\n  d0 nerr/it:");
        for (it = 0; it < dx[0].iters_used; it++) fprintf(fo, " %d", dx[0].st[it].nerr);
        fprintf(fo, "\n  d0 qclip/it:");
        for (it = 0; it < dx[0].iters_used; it++) fprintf(fo, " %ld", dx[0].st[it].qclip);
        fprintf(fo, "\n  d0 incons/it:");
        for (it = 0; it < dx[0].iters_used; it++) fprintf(fo, " %d", dx[0].st[it].incons);
        fprintf(fo, "\n");
      }
    }
    if (tframe >= 0) {
      /* pass 1: per-layer statistics, burst layer */
      dexp_t *d = &dx[0];
      int it, L, best = -1;
      memset(G.ls, 0, sizeof G.ls);
      G.d = d; G.cw = cw; G.pass = 1; G.bit = -1; G.bL = -1; G.fv = -1;
      d->ehook = ehook;
      dexp_decode(d, lq);
      fprintf(fo, "# per layer: it L qclip qwrong rwrong rwrong(|R|>=fmax/2) g2b b2g appsat | it-end nerr unsat incons incons_amt\n");
      int itmin = 0;
      for (it = 1; it < d->iters_used; it++) if (d->st[it].nerr < d->st[itmin].nerr) itmin = it;
      for (it = 0; it < d->iters_used; it++) {
        for (L = 0; L < code.mb; L++) {
          lst_t *s = &G.ls[it][L];
          fprintf(fo, "L %2d %d %6ld %6ld %6ld %6ld %5ld %5ld %5ld", it, L, s->qclip, s->qwrong, s->rwrong, s->rbig_wrong,
                  s->g2b, s->b2g, s->napp_sat);
          if (L == code.mb - 1) fprintf(fo, " | %d %d %d %ld", d->st[it].nerr, d->st[it].unsat, d->st[it].incons, d->st[it].incons_amt);
          fprintf(fo, "\n");
          if (it > itmin && best < 0 && s->g2b > 0) { best = (int)s->g2b; G.bit = it; G.bL = L; }
        }
      }
      /* pass 1b: find a variable flipping correct->wrong in the burst layer */
      memset(G.ls, 0, sizeof G.ls);
      dexp_decode(d, lq);
      fprintf(fo, "# first correct->wrong flip after the min-error iteration: it %d layer %d (g2b %d), traced variable %d (ch %d, bit %d)\n", G.bit, G.bL, best, G.fv,
              G.fv >= 0 ? lq[G.fv] : 0, G.fv >= 0 ? cw[G.fv] : 0);
      if (G.fv >= 0) {
        G.pass = 2; G.tv = G.fv; G.tit0 = G.bit > 1 ? G.bit - 2 : 0; G.tit1 = G.bit + 1;
        dexp_decode(d, lq);
        fprintf(fo, "# check %d of the traced variable at the first flip layer (previous and flip iteration)\n", G.tck);
        G.pass = 3;
        dexp_decode(d, lq);
      }
      d->ehook = NULL;
    }
  }
  fprintf(fo, "# summary frames %ld\n", frames);
  for (i = 0; i < nd; i++) fprintf(fo, "# d%d fe %ld undet %ld\n", i, fe[i], und[i]);
  fprintf(fo, "# d0 undetected distance hist <50 <200 <500 <1000 <2000 <4000 >=4000: %ld %ld %ld %ld %ld %ld %ld\n",
          dist_hist[0], dist_hist[1], dist_hist[2], dist_hist[3], dist_hist[4], dist_hist[5], dist_hist[6]);
  fclose(fo);
  return 0;
}
