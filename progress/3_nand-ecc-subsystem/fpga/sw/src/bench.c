/*
 * One condition: runs E (frame timer only), P (kernel probes), F (float reference), B (BCH), each
 * compared frame by frame with the PC expected values. Output format: fpga/README.md.
 */
#include <string.h>
#include "bcfg.h"
#include "bench.h"
#include "enc.h"
#include "out.h"
#include "rng.h"

const char *const K_NAME[K_N] = {"msg",     "enc",     "chan",    "sense",    "llr",    "dec_init",
                                 "dec_iter", "synd",   "flt_llr", "flt_dec",  "bch_msg", "bch_enc",
                                 "bch_chan", "bch_dec", "bch_synd", "bch_bm", "bch_chien", "bch_fix"};

#define NMAX 9216
static uint8_t u[NMAX], cw[NMAX], q[NMAX], reg[NMAX], hard[NMAX], qb2[NMAX];
static int8_t lq[NMAX];
static double lf[NMAX];
#define MIS_PRINT 12
static int mis_printed;

static uint32_t fnv(const uint8_t *b, int n) { return nb_fnv(0x811C9DC5u, b, (uint32_t)n); }

static void mis_line(const char *c, const char *run, int f, uint32_t gh, uint32_t wh, int git, int wit, int gok,
                     int wok, int gs, int ws)
{
  if (mis_printed++ >= MIS_PRINT) return;
  o_key("MIS");
  o_s("c", c);
  o_s("run", run);
  o_i("f", f);
  o_x("h", gh);
  o_x("want_h", wh);
  o_i("it", git);
  o_i("want_it", wit);
  o_i("ok", gok);
  o_i("want_ok", wok);
  o_i("synd", gs);
  o_i("want_synd", ws);
  o_end();
}

/* one LDPC frame up to the LLRs; p == NULL: untimed */
static void gen_frame(bctx_t *x, const exp_cond_t *ec, int f, prof_t *p)
{
  const int n = x->c.n, k = x->c.k;
  rng_t r;
  int i, j;
  rng_seed(&r, ec->seed ^ ((uint64_t)ec->point << 48), (uint64_t)f);
  for (i = 0; i < k; i += 32) {
    uint32_t w = rng_next(&r);
    for (j = 0; j < 32 && i + j < k; j++) u[i + j] = (uint8_t)((w >> j) & 1u);
  }
  if (p) bench_lap(p, K_MSG);
  enc_qc(&x->c, u, cw);
  if (p) bench_lap(p, K_ENC);
  chan_sample(ec->g, cw, n, &r, q);
  if (p) bench_lap(p, K_CHAN);
  sense_read(ec->rc, q, n, reg);
  if (p) bench_lap(p, K_SENSE);
  for (i = 0; i < n; i++) lq[i] = ec->L->lut[reg[i]];
  if (p) bench_lap(p, K_LLR);
}

static void dhook(void *user, int ev, const struct dfix *d, int it, int L)
{
  prof_t *p = (prof_t *)user;
  (void)d; (void)it; (void)L;
  if (ev == DF_EV_START) bench_lap(p, K_DINIT);
  else if (ev == DF_EV_ITER_END || ev == DF_EV_DONE) bench_lap(p, K_DITER);
}

static int check_fix(const exp_fr_t *e, const char *c, const char *run, int f, uint32_t h, int it, int ok, int synd)
{
  if (e->h == h && e->it == it && e->ok == ok && e->synd == synd) return 0;
  mis_line(c, run, f, h, e->h, it, e->it, ok, e->ok, synd, e->synd);
  return 1;
}

static void kern_lines(const char *c, const char *run, const prof_t *p, int k0, int k1, int frames)
{
  int k;
  uint64_t tps = bp_tps(), tot = 0;
  for (k = k0; k <= k1; k++) tot += p->t[k];
  for (k = k0; k <= k1; k++) {
    o_key("KERN");
    o_s("c", c);
    o_s("run", run);
    o_s("k", K_NAME[k]);
    o_u("calls", p->n[k]);
    o_u("ticks", p->t[k]);
    o_q3("us_frame", p->t[k] * 1000000u, tps * (uint64_t)frames);
    o_q3("pct", p->t[k] * 100u, tot);
    o_end();
  }
}

static void run_line(const char *c, const char *run, int frames, uint64_t ticks, int kbits)
{
  uint64_t tps = bp_tps();
  o_key("RUN");
  o_s("c", c);
  o_s("run", run);
  o_u("frames", (uint64_t)frames);
  o_u("ticks", ticks);
  o_q3("ms_frame", ticks * 1000u, tps * (uint64_t)frames);
  o_q3("mbps", (uint64_t)kbits * (uint64_t)frames * tps, ticks * 1000000u);
  o_end();
}

static void check_line(const char *c, const char *run, const char *what, int compared, int mis, int fe, int undet,
                       const char *aux, uint64_t auxv)
{
  o_key("CHECK");
  o_s("c", c);
  o_s("run", run);
  o_s("what", what);
  o_u("compared", (uint64_t)compared);
  o_i("mismatches", mis);
  o_i("fe", fe);
  o_i("undet", undet);
  o_u(aux, auxv);
  o_end();
}

static int nerr_of(const uint8_t *a, const uint8_t *b, int n)
{
  int i, e = 0;
  for (i = 0; i < n; i++) e += a[i] != b[i];
  return e;
}

/* run E: whole LDPC chain per frame between two time stamps, no probes inside */
static void run_e(bctx_t *x, const exp_cond_t *ec, int nf, bres_t *r)
{
  const int n = x->c.n;
  uint64_t ticks = 0, iters = 0;
  int f, mis = 0, fe = 0, ud = 0;
  x->df.hook = NULL;
  bp_cache_flush();
  for (f = 0; f < nf; f++) {
    uint64_t t0 = bp_now(), t1;
    int ok, synd, ne;
    gen_frame(x, ec, f, NULL);
    ok = dfix_decode(&x->df, lq);
    synd = code_syndrome(&x->c, x->df.hard);
    t1 = bp_now();
    ticks += t1 - t0;
    iters += (uint64_t)x->df.iters_used;
    ne = nerr_of(x->df.hard, cw, n);
    fe += ne > 0;
    ud += ok && ne > 0;
    mis += check_fix(&ec->fix[f], ec->name, "E", f, fnv(x->df.hard, n), x->df.iters_used, ok, synd);
  }
  run_line(ec->name, "E", nf, ticks, x->c.k);
  check_line(ec->name, "E", "fix", nf, mis, fe, ud, "iters", iters);
  r->mismatches += mis;
}

/* run P: lap probes between the kernels and inside the decoder (dump hook) */
static void run_p(bctx_t *x, const exp_cond_t *ec, int nf, bres_t *r)
{
  const int n = x->c.n;
  prof_t p;
  uint64_t iters = 0, tps = bp_tps(), tdec, tread, tall = 0;
  int f, k, mis = 0, fe = 0, ud = 0;
  memset(&p, 0, sizeof p);
  x->df.hook = dhook;
  x->df.user = &p;
  bp_cache_flush();
  bench_skip(&p);
  for (f = 0; f < nf; f++) {
    int ok, synd, ne;
    gen_frame(x, ec, f, &p);
    ok = dfix_decode(&x->df, lq);
    synd = code_syndrome(&x->c, x->df.hard);
    bench_lap(&p, K_SYND);
    iters += (uint64_t)x->df.iters_used;
    ne = nerr_of(x->df.hard, cw, n);
    fe += ne > 0;
    ud += ok && ne > 0;
    mis += check_fix(&ec->fix[f], ec->name, "P", f, fnv(x->df.hard, n), x->df.iters_used, ok, synd);
    bench_skip(&p);
  }
  x->df.hook = NULL;
  x->df.user = NULL;
  kern_lines(ec->name, "P", &p, K_MSG, K_SYND, nf);
  for (k = K_MSG; k <= K_SYND; k++) tall += p.t[k];
  run_line(ec->name, "P", nf, tall, x->c.k);
  tdec = p.t[K_DINIT] + p.t[K_DITER];
  tread = p.t[K_SENSE] + p.t[K_LLR] + tdec + p.t[K_SYND];
  o_key("DEC");
  o_s("c", ec->name);
  o_u("frames", (uint64_t)nf);
  o_u("iters", iters);
  o_q3("avg_it", iters * 1000u, (uint64_t)nf * 1000u);
  o_q3("us_iter", p.t[K_DITER] * 1000000u, tps * (iters ? iters : 1u));
  o_q3("us_init", p.t[K_DINIT] * 1000000u, tps * (uint64_t)nf);
  o_q3("dec_mbps", (uint64_t)x->c.k * (uint64_t)nf * tps, tdec * 1000000u);
  o_q3("read_mbps", (uint64_t)x->c.k * (uint64_t)nf * tps, tread * 1000000u);
  o_q3("chain_mbps", (uint64_t)x->c.k * (uint64_t)nf * tps, tall * 1000000u);
  o_end();
  check_line(ec->name, "P", "fix", nf, mis, fe, ud, "iters", iters);
  r->mismatches += mis;
}

/* run F: float reference decoder (llr_map_f + dref_decode), frame generation untimed */
static void run_f(bctx_t *x, const exp_cond_t *ec, int nf, bres_t *r)
{
  const int n = x->c.n;
  prof_t p;
  uint64_t iters = 0;
  int f, mis = 0, fe = 0, ud = 0;
  memset(&p, 0, sizeof p);
  bp_cache_flush();
  for (f = 0; f < nf; f++) {
    int ok, synd, ne;
    gen_frame(x, ec, f, NULL);
    bench_skip(&p);
    llr_map_f(ec->L, ec->rc, q, n, lf);
    bench_lap(&p, K_FLLR);
    ok = dref_decode(&x->dr, lf, hard);
    bench_lap(&p, K_FDEC);
    synd = code_syndrome(&x->c, hard);
    iters += (uint64_t)x->dr.iters_used;
    ne = nerr_of(hard, cw, n);
    fe += ne > 0;
    ud += ok && ne > 0;
    mis += check_fix(&ec->flt[f], ec->name, "F", f, fnv(hard, n), x->dr.iters_used, ok, synd);
  }
  kern_lines(ec->name, "F", &p, K_FLLR, K_FDEC, nf);
  run_line(ec->name, "F", nf, p.t[K_FLLR] + p.t[K_FDEC], x->c.k);
  check_line(ec->name, "F", "float", nf, mis, fe, ud, "iters", iters);
  r->mismatches += mis;
}

/* run B: BCH frame of tools/fer.c; whole bch_decode on a copy, then the decoder steps on the word */
static void run_b(bctx_t *x, const exp_cond_t *ec, int nf, bres_t *r)
{
  const bch_t *b = &x->bch;
  prof_t p;
  uint16_t S[2 * BCH_TMAX + 1], lam[BCH_TMAX + 2];
  int pos[BCH_TMAX + 2];
  int f, j, mis = 0, fe = 0, fails = 0;
  uint64_t tall = 0;
  memset(&p, 0, sizeof p);
  bp_cache_flush();
  bench_skip(&p);
  for (f = 0; f < nf; f++) {
    rng_t r2;
    int fail1, fail2 = 0, deg, nr;
    uint32_t h1, h2;
    rng_seed(&r2, ec->seed ^ ((uint64_t)ec->point << 48) ^ 0xBC4ull, (uint64_t)f);
    for (j = 0; j < b->k; j++) u[j] = (uint8_t)(rng_next(&r2) & 1u);
    bench_lap(&p, K_BMSG);
    bch_encode(b, u, cw);
    bench_lap(&p, K_BENC);
    chan_sample(ec->g, cw, b->n, &r2, q);
    for (j = 0; j < b->n; j++) q[j] = ec->L->full[q[j]] < 0;
    bench_lap(&p, K_BCHAN);
    memcpy(qb2, q, (size_t)b->n);
    bench_skip(&p);
    fail1 = bch_decode(b, qb2, NULL);
    bench_lap(&p, K_BDEC);
    /* steps (same rule as bch_decode) */
    if (!bch_syndromes(b, q, S)) {
      bench_lap(&p, K_BSYND);
      deg = bch_bm(b, S, lam);
      bench_lap(&p, K_BBM);
      if (deg > b->t) fail2 = 1;
      else {
        nr = bch_chien(b, lam, deg, pos);
        bench_lap(&p, K_BCHIEN);
        if (nr != deg) fail2 = 1;
        else for (j = 0; j < nr; j++) q[pos[j]] ^= 1;
      }
      bench_lap(&p, K_BFIX);
    } else bench_lap(&p, K_BSYND);
    h1 = fnv(qb2, b->n);
    h2 = fnv(q, b->n);
    fe += nerr_of(qb2, cw, b->n) > 0;
    fails += fail1;
    if (h1 != ec->bch[f].h || fail1 != ec->bch[f].fail) { mis++; mis_line(ec->name, "B-dec", f, h1, ec->bch[f].h, 0, 0, fail1, ec->bch[f].fail, 0, 0); }
    if (h2 != ec->bch[f].h || fail2 != ec->bch[f].fail) { mis++; mis_line(ec->name, "B-steps", f, h2, ec->bch[f].h, 0, 0, fail2, ec->bch[f].fail, 0, 0); }
    bench_skip(&p);
  }
  kern_lines(ec->name, "B", &p, K_BMSG, K_BFIX, nf);
  for (j = K_BSYND; j <= K_BFIX; j++) tall += p.t[j];
  run_line(ec->name, "B", nf, tall, b->k);
  check_line(ec->name, "B", "bch", 2 * nf, mis, fe, 0, "fails", (uint64_t)fails);
  r->mismatches += mis;
}

void bench_cond(bctx_t *x, const exp_cond_t *ec, int ci, bres_t *r)
{
  int nf = ec->nf < NF_MAX ? ec->nf : NF_MAX;
  int nff = nf < NF_FLOAT_MAX ? nf : NF_FLOAT_MAX;
  int nfb = ec->nf_bch < NF_BCH_MAX ? ec->nf_bch : NF_BCH_MAX;
  uint32_t th = nb_tab_hash(ec->g, ec->rc, ec->L);
  o_key("COND");
  o_i("i", ci);
  o_s("c", ec->name);
  o_i("levels", ec->levels);
  o_i("alpha_m", ec->alpha_m);
  o_u("rber_e9", ec->rber_e9);
  o_u("seed", ec->seed);
  o_i("point", ec->point);
  o_i("nf", nf);
  o_i("nf_float", (RUN_MASK & 4u) ? nff : 0);
  o_i("nf_bch", (RUN_MASK & 8u) ? nfb : 0);
  o_end();
  o_key("TAB");
  o_s("c", ec->name);
  o_x("hash", th);
  o_x("want", ec->tab_hash);
  o_s("status", th == ec->tab_hash ? "ok" : "corrupt");
  o_end();
  if (th != ec->tab_hash) r->errors++;
  if (RUN_MASK & 1u) run_e(x, ec, nf, r);
  if (RUN_MASK & 2u) run_p(x, ec, nf, r);
  if ((RUN_MASK & 4u) && nff > 0) run_f(x, ec, nff, r);
  if ((RUN_MASK & 8u) && nfb > 0 && x->have_bch) run_b(x, ec, nfb, r);
  r->conds++;
}

void bench_overhead(void)
{
  int i;
  uint64_t mn = ~(uint64_t)0, sum = 0, t0, t1;
  uint32_t c0, c1;
  prof_t p;
  uint64_t tps = bp_tps();
  /* CPU clock from the cycle counter over 0.1 s of the time base */
  c0 = bp_cyc();
  t0 = bp_now();
  while ((t1 = bp_now()) - t0 < tps / 10u) {
  }
  c1 = bp_cyc();
  o_key("CLK");
  o_u("tps", tps);
  o_u("cyc_per_100ms", (uint64_t)(uint32_t)(c1 - c0));
  o_u("ticks", t1 - t0);
  o_end();
  for (i = 0; i < OVH_N; i++) {
    uint64_t a = bp_now(), b = bp_now();
    if (b - a < mn) mn = b - a;
    sum += b - a;
  }
  o_key("OVH");
  o_s("kind", "timer_pair");
  o_u("n", OVH_N);
  o_u("min_ticks", mn);
  o_q3("avg_ticks", sum, OVH_N);
  o_end();
  memset(&p, 0, sizeof p);
  p.last = bp_now();
  t0 = bp_now();
  c0 = bp_cyc();
  for (i = 0; i < OVH_N; i++) bench_lap(&p, K_MSG);
  c1 = bp_cyc();
  t1 = bp_now();
  o_key("OVH");
  o_s("kind", "lap");
  o_u("n", OVH_N);
  o_q3("avg_ticks", t1 - t0, OVH_N);
  o_q3("avg_cyc", (uint32_t)(c1 - c0), OVH_N);
  o_end();
}
