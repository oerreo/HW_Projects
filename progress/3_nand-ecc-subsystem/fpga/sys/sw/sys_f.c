/*
 * Build F system program (docs/spec/system.md 7.3): the PL FER loop fer_top (workload B, FER depth).
 * Per condition: channel tables (TAB 8 x npt, CH_CFG, SOF, LUT full[q]) once; then
 *   short runs: configuration, start, optional stop (CTRL bit1 after some progress reads), end by STATUS
 *               polling or the irq level, counters (pairs LO -> HI), irq ack (CTRL = 0); the ARM replays
 *               the same frames with the loop of model/tools/fer.c (rng_seed, message, enc_qc,
 *               chan_sample, llr_map, dfix_decode with the IP1 format) and every counter must agree
 *               (frames, fe, fe_info, undet, ok, be, iters, itmax_ok; RANGE 0).
 *               Stopped runs are replayed over the frames the hardware counted (fer_arch.md 3: counted
 *               frames are 0 .. FRAMES - 1 in order).
 *   long run:   counters, FER with the 95 % Wilson interval, frames per second from the CYC counter.
 * The frame results of the loop are not readable through the registers (fer_arch.md 9), so the short-run
 * counters are the bit-exact evidence on the board (plan.md N5 decision).
 */
#include <math.h>
#include <string.h>
#include "bplat.h"
#include "drv.h"
#include "hal.h"
#include "out.h"
#include "rng.h"
#include "scfg.h"
#include "sys_com.h"
#include "sysd.h"
#include "enc.h"
#include "expect.h"
#include "plat.h"

int sysf_main(void);

#define LMAX 16

typedef struct {
  uint64_t frames, fe, fe_info, undet, ok, be, iters, itmax_ok;
} cnt_t;

static struct {
  code_t c;
  ipdev_t fer;
  uint8_t *u, *cw, *q;
  int8_t *llr;
  long conds[LMAX], nfr[LMAX], maxfe[LMAX], iters[LMAX], ets[LMAX], zero[LMAX], stop[LMAX];
  int nconds, nnfr, nmaxfe, niters, nets, nzero, nstop;
  long runs, wait, seed, f0, replay_max, long_nfr, long_maxfe;
  uint32_t runs_hw;
} F;

/* the frame loop of model/tools/fer.c for one point and one decoder (fer_arch.md 3) */
static void replay(const sd_cond_t *cd, uint64_t seed, uint64_t f0, uint64_t nfr, uint64_t max_fe, int it, int et,
                   int zero, cnt_t *c)
{
  dfix_t *d = sc_golden(&F.c, it, et);
  const int n = F.c.n, k = F.c.k;
  uint64_t f;
  memset(c, 0, sizeof *c);
  if (!d) {
    ss_error("golden_slots", it);
    return;
  }
  for (f = 0; f < nfr; f++) {
    rng_t r;
    int i, ok, nerr = 0, nei = 0;
    rng_seed(&r, seed, f0 + f);
    if (!zero) {
      for (i = 0; i < k; i += 32) {
        uint32_t w = rng_next(&r);
        int j;
        for (j = 0; j < 32 && i + j < k; j++) F.u[i + j] = (uint8_t)((w >> j) & 1u);
      }
    } else
      memset(F.u, 0, (size_t)k);
    enc_qc(&F.c, F.u, F.cw);
    chan_sample(cd->g, F.cw, n, &r, F.q);
    llr_map(cd->L, F.q, n, F.llr);
    ok = dfix_decode(d, F.llr);
    for (i = 0; i < n; i++)
      if (d->hard[i] != F.cw[i]) {
        nerr++;
        if (i < k) nei++;
      }
    c->frames++;
    if (nerr) {
      c->fe++;
      if (ok) c->undet++;
    }
    if (nei) c->fe_info++;
    c->be += (uint64_t)nei;
    if (ok) c->ok++;
    c->iters += (uint64_t)d->iters_used;
    if (ok && (uint64_t)d->iters_used > c->itmax_ok) c->itmax_ok = (uint64_t)d->iters_used;
    if ((max_fe && c->fe >= max_fe) || c->frames >= nfr) break;
  }
  SS.cw += (long)c->frames;
}

static void wilson(uint64_t fe, uint64_t n, double *p, double *lo, double *hi)
{
  const double z = 1.959963984540054;
  double ph, den, ctr, hw;
  if (n == 0) {
    *p = *lo = *hi = 0;
    return;
  }
  ph = (double)fe / (double)n;
  den = 1.0 + z * z / (double)n;
  ctr = (ph + z * z / (2.0 * (double)n)) / den;
  hw = z * sqrt(ph * (1.0 - ph) / (double)n + z * z / (4.0 * (double)n * (double)n)) / den;
  *p = ph;
  *lo = (fe == 0 || ctr - hw < 0) ? 0 : ctr - hw;
  *hi = ctr + hw;
}

static void load_tables(const sd_cond_t *cd)
{
  const grid_t *g = cd->g;
  uint8_t sof[2][4];
  int b, i, bad;
  uint32_t e;
  uint64_t t0 = bp_now();
  memset(sof, 0, sizeof sof);
  for (b = 0; b < 2; b++)
    for (i = 0; i < 4; i++) /* entry (b, i): r1[31:30] = i for ob 2, r1[31] = i for ob 1, 0 for ob 0 (ip5_arch.md 3.2) */
      sof[b][i] = (g->other_bits == 0) ? g->state_of[b][0] : (i < (1 << g->other_bits) ? g->state_of[b][i] : 0);
  bad = fer_load(&F.fer, g->npt, g->other_bits, (const uint32_t(*)[63])g->T, (const uint8_t(*)[4])sof, cd->L->full);
  e = ip_err_clear(&F.fer);
  o_key("FTAB");
  o_s("c", cd->name);
  o_u("npt", (uint64_t)g->npt);
  o_u("ob", (uint64_t)g->other_bits);
  o_u("writes", (uint64_t)(8 * g->npt + 66));
  o_u("ticks", bp_now() - t0);
  o_u("lut_bad", (uint64_t)bad);
  o_x("err", e);
  o_end();
  ss_check(bad == 0, "lut_readback", bad, 0);
  ss_check(e == 0, "tab_err", (long)e, 0);
}

/* one run on the hardware; returns 0 if it ended */
static int hw_run(const fer_cfg_t *cf, int stop_after, int wmode, fer_cnt_t *h, uint64_t *wall, int *stopped,
                  ipwait_t *wt)
{
  uint64_t t0, lim;
  uint32_t e, fr, fe;
  int i;
  *stopped = 0;
  fer_config(&F.fer, cf);
  e = ip_err_clear(&F.fer);
  if (e) ss_error("err_before_start", (long)e);
  t0 = bp_now();
  fer_start(&F.fer);
  e = ip_rd(&F.fer, R_ERR);
  if (e & FER_E_BAD_CFG) {
    ss_error("bad_cfg", (long)e);
    ip_err_clear(&F.fer);
    return -1;
  }
  if (stop_after > 0) {
    for (i = 0; i < stop_after; i++) fer_progress(&F.fer, &fr, &fe);
    fer_stop(&F.fer);
    *stopped = 1;
    /* A stop that arrives after the run's end is an idle CTRL write: it clears done_sticky (and the irq),
     * fer_arch.md 10.2. busy = 0 and done = 0 right after the stop therefore means "ended before the
     * stop" (late stop); the run is then complete and not waited for. */
    if (!(ip_rd(&F.fer, R_STATUS) & (ST_BUSY | ST_DONE))) *stopped = 2;
  }
  /* bound: every frame at the iteration limit (276 it + 40 cycles), at least the 922-cycle channel */
  lim = (uint64_t)(cf->nfr + 4u) * (uint64_t)(cf->iter_max * 300u + 1500u) * 2u + 100000u;
  ip_wait(&F.fer, *stopped == 2 ? 0 : wmode, lim, wt);
  *wall = bp_now() - t0;
  fer_read(&F.fer, h);
  fer_ack(&F.fer);
  if (wmode == 1 && *stopped != 2) ss_check(wt->irq_seen, "irq_seen", wt->irq_seen, 1);
  ss_check(!hal_irq_level(SYS_IRQ_FER), "irq_after_ack", 1, 0);
  if (wt->timeout) {
    ss_error("fer_timeout", (long)wt->status);
    fer_stop(&F.fer);
    return -1;
  }
  return 0;
}

static void frun_line(const char *key, const sd_cond_t *cd, long r, const fer_cfg_t *cf, int stop_after, int stopped,
                      int wmode, const fer_cnt_t *h, uint64_t wall, const ipwait_t *wt)
{
  uint64_t pl = sc_pl_ticks(h->cyc, F.fer.fclk_mhz);
  double p, lo, hi;
  o_key(key);
  o_s("c", cd->name);
  o_i("r", r);
  o_u("nfr", cf->nfr);
  o_u("max_fe", cf->max_fe);
  o_u("it", cf->iter_max);
  o_u("et", cf->flags & 3u);
  o_u("zero", (cf->flags >> 2) & 1u);
  o_u("stop", (uint64_t)stop_after);
  o_u("late_stop", (uint64_t)(stopped == 2));
  o_s("wait", wmode ? "irq" : "poll");
  o_u("frames", h->frames);
  o_u("fe", h->fe);
  o_u("fe_info", h->fe_info);
  o_u("undet", h->undet);
  o_u("ok", h->ok);
  o_u("be", h->be);
  o_u("iters", h->iters);
  o_u("itmax_ok", h->itmax_ok);
  o_u("range", h->range);
  o_u("cyc", h->cyc);
  o_u("pl_ticks", pl);
  o_u("run_ticks", wall);
  o_u("polls", (uint64_t)wt->polls);
  o_u("irq", (uint64_t)wt->irq_seen);
  o_x("status", h->status);
  o_x("err", h->err);
  o_end();
  wilson(h->fe, h->frames, &p, &lo, &hi);
  o_key("FSTAT");
  o_s("c", cd->name);
  o_i("r", r);
  o_sci("fer", p);
  o_sci("lo95", lo);
  o_sci("hi95", hi);
  if (h->frames) o_q3("avg_it", h->iters * 1000u, h->frames * 1000u);
  if (h->cyc) o_q3("fps", (uint64_t)h->frames * (uint64_t)F.fer.fclk_mhz * 1000000u, h->cyc);
  if (h->frames) o_q3("cyc_frame", h->cyc, h->frames);
  o_end();
}

static void check_hw(const fer_cfg_t *cf, const fer_cnt_t *h, int stopped)
{
  ss_check(h->status == (stopped == 2 ? 0u : ST_DONE), "status", (long)h->status, stopped == 2 ? 0 : ST_DONE);
  ss_check(h->err == 0, "err", (long)h->err, 0);
  ss_check(h->runs == F.runs_hw + 1u, "runs", (long)h->runs, (long)F.runs_hw + 1);
  F.runs_hw = h->runs;
  ss_check(h->range == 0, "range", (long)h->range, 0);
  ss_check(h->frames <= cf->nfr, "frames_le_nfr", (long)h->frames, (long)cf->nfr);
  ss_check(h->frames == 0 || h->cyc > 0, "cyc", (long)h->cyc, 1);
  if (stopped != 1)
    ss_check(h->frames == cf->nfr || (cf->max_fe && h->fe >= cf->max_fe), "end_rule", (long)h->frames, (long)cf->nfr);
  SS.calls++;
}

static void cmp_cnt(const cnt_t *g, const fer_cnt_t *h)
{
  ss_check(h->frames == g->frames, "frames", (long)h->frames, (long)g->frames);
  ss_check(h->fe == g->fe, "fe", (long)h->fe, (long)g->fe);
  ss_check(h->fe_info == g->fe_info, "fe_info", (long)h->fe_info, (long)g->fe_info);
  ss_check(h->undet == g->undet, "undet", (long)h->undet, (long)g->undet);
  ss_check(h->ok == g->ok, "ok", (long)h->ok, (long)g->ok);
  ss_check(h->be == g->be, "be", (long)h->be, (long)g->be);
  ss_check(h->iters == g->iters, "iters", (long)h->iters, (long)g->iters);
  ss_check(h->itmax_ok == g->itmax_ok, "itmax_ok", (long)h->itmax_ok, (long)g->itmax_ok);
}

int sysf_main(void)
{
  int i, bad = 0, lz = 0;
  long r;
  memset(&SS, 0, sizeof SS);
  memset(&F, 0, sizeof F);
  bp_init();
  if (hal_init()) ss_error("hal_init", 0);
  if (sd_init()) ss_error("sd_init", 0);
  o_line_begin("SYSF");
  if (sc_code_open(&F.c)) goto end;
  F.nconds = sc_list("SF_CONDS", SF_CONDS, F.conds, LMAX);
  F.nnfr = sc_list("SF_NFR", SF_NFR, F.nfr, LMAX);
  F.nmaxfe = sc_list("SF_MAXFE", SF_MAXFE, F.maxfe, LMAX);
  F.niters = sc_list("SF_ITERS", SF_ITERS, F.iters, LMAX);
  F.nets = sc_list("SF_ET", SF_ET, F.ets, LMAX);
  F.nzero = sc_list("SF_ZERO", SF_ZERO, F.zero, LMAX);
  F.nstop = sc_list("SF_STOP", SF_STOP, F.stop, LMAX);
  F.runs = sc_l("SF_RUNS", SF_RUNS);
  F.wait = sc_l("SF_WAIT", SF_WAIT);
  F.seed = sc_l("SF_SEED", SF_SEED);
  F.f0 = sc_l("SF_F0", SF_F0);
  F.replay_max = sc_l("SF_REPLAY_MAX", SF_REPLAY_MAX);
  F.long_nfr = sc_l("SF_LONG_NFR", SF_LONG_NFR);
  F.long_maxfe = sc_l("SF_LONG_MAXFE", SF_LONG_MAXFE);
  o_key("SET");
  o_u("nconds", (uint64_t)F.nconds);
  o_u("runs", (uint64_t)F.runs);
  o_u("nfr0", (uint64_t)F.nfr[0]);
  o_u("wait", (uint64_t)F.wait);
  o_u("replay_max", (uint64_t)F.replay_max);
  o_u("long_nfr", (uint64_t)F.long_nfr);
  o_u("long_maxfe", (uint64_t)F.long_maxfe);
  o_end();
  if (F.nconds < 1 || F.nnfr < 1 || F.nmaxfe < 1 || F.niters < 1 || F.nets < 1 || F.nzero < 1 || F.nstop < 1) {
    ss_error("settings", 0);
    goto end;
  }
  F.u = plat_alloc((size_t)F.c.k);
  F.cw = plat_alloc((size_t)F.c.n);
  F.q = plat_alloc((size_t)F.c.n);
  F.llr = plat_alloc((size_t)F.c.n);
  if (!F.u || !F.cw || !F.q || !F.llr) {
    ss_error("alloc", 0);
    goto end;
  }
  /* hardware */
  if (ip_open(&F.fer, "fer", SYS_FER_BASE, SYS_IRQ_FER, FER_ID)) ss_error("fer_id", (long)F.fer.id);
  while ((1 << lz) < F.c.Z) lz++;
  if ((F.fer.code_id & 0xFFFFu) != ((uint32_t)F.c.mb | ((uint32_t)F.c.nb << 8))) bad |= 1;
  if (F.fer.code_hash != sc_code_hash(&F.c)) bad |= 2;
  if (FER_CFG_WCH(F.fer.config) != 6u || FER_CFG_LZ(F.fer.config) != (uint32_t)lz || F.fer.fclk_mhz == 0) bad |= 4;
  o_key("HW");
  o_s("ip", "fer");
  o_x("base", F.fer.base);
  o_x("id", F.fer.id);
  o_x("config", F.fer.config);
  o_x("code_id", F.fer.code_id);
  o_x("code_hash", F.fer.code_hash);
  o_x("want_hash", sc_code_hash(&F.c));
  o_u("fclk_mhz", F.fer.fclk_mhz);
  o_u("g", FER_CFG_G(F.fer.config));
  o_s("status", bad ? "mismatch" : "ok");
  o_end();
  if (bad) ss_error("hw_fer", bad);
  if (hal_irq_setup(SYS_IRQ_FER)) ss_error("irq_setup", 0);
  F.runs_hw = ip_rd(&F.fer, FER_RUNS);
  if (ip_rd(&F.fer, R_STATUS) & ST_BUSY) ss_error("busy_at_start", 0);
  ip_err_clear(&F.fer);
  if (SS.errors) goto end;
  for (i = 0; i < F.nconds; i++) {
    const sd_cond_t *cd = sd_cond((int)F.conds[i]);
    uint64_t seed;
    if (!cd) {
      ss_error("cond", F.conds[i]);
      continue;
    }
    seed = (F.seed ? (uint64_t)F.seed : cd->seed) ^ ((uint64_t)cd->point << 48);
    o_key("COND");
    o_u("i", (uint64_t)F.conds[i]);
    o_s("c", cd->name);
    o_u("levels", (uint64_t)cd->levels);
    o_u("npt", (uint64_t)cd->g->npt);
    o_u("seed", seed);
    {
      uint32_t th = nb_tab_hash(cd->g, cd->rc, cd->L);
      o_x("tab_hash", th);
      o_s("tab", !cd->tab_hash ? "unchecked" : th == cd->tab_hash ? "ok" : "corrupt");
      if (cd->tab_hash && th != cd->tab_hash) ss_error("tab_hash", (long)th);
    }
    o_end();
    load_tables(cd);
    for (r = 0; r < F.runs; r++) {
      fer_cfg_t cf;
      fer_cnt_t h;
      cnt_t g;
      ipwait_t wt;
      uint64_t wall, t0;
      int stopped, stop_after = (int)F.stop[r % F.nstop];
      int wmode = F.wait == 2 ? (int)(r & 1) : (int)F.wait;
      cf.seed = seed;
      cf.f0 = (uint64_t)F.f0 + ((uint64_t)r << 32);
      cf.nfr = (uint32_t)F.nfr[r % F.nnfr];
      cf.max_fe = (uint32_t)F.maxfe[r % F.nmaxfe];
      cf.iter_max = (uint32_t)F.iters[r % F.niters];
      cf.flags = ((uint32_t)F.ets[r % F.nets] & 3u) | (F.zero[r % F.nzero] ? FER_F_ZERO : 0u);
      if (hw_run(&cf, stop_after, wmode, &h, &wall, &stopped, &wt)) continue;
      frun_line("FRUN", cd, r, &cf, stop_after, stopped, wmode, &h, wall, &wt);
      check_hw(&cf, &h, stopped);
      if (h.frames <= (uint64_t)F.replay_max) {
        t0 = bp_now();
        replay(cd, seed, cf.f0, stopped == 1 ? h.frames : cf.nfr, cf.max_fe, (int)cf.iter_max, (int)(cf.flags & 3u),
               (int)((cf.flags >> 2) & 1u), &g);
        cmp_cnt(&g, &h);
        o_key("FCHK");
        o_s("c", cd->name);
        o_i("r", r);
        o_u("replay", g.frames);
        o_u("fe", g.fe);
        o_u("undet", g.undet);
        o_u("ticks", bp_now() - t0);
        o_s("result", (g.frames == h.frames && g.fe == h.fe && g.fe_info == h.fe_info && g.undet == h.undet &&
                       g.ok == h.ok && g.be == h.be && g.iters == h.iters && g.itmax_ok == h.itmax_ok)
                          ? "match"
                          : "MISMATCH");
        o_end();
      } else {
        o_key("FCHK");
        o_s("c", cd->name);
        o_i("r", r);
        o_s("result", "not_replayed");
        o_end();
      }
    }
    if (F.long_nfr > 0) {
      fer_cfg_t cf;
      fer_cnt_t h;
      ipwait_t wt;
      uint64_t wall;
      int stopped;
      cf.seed = seed;
      cf.f0 = (uint64_t)F.f0 + ((uint64_t)0x100u << 32);
      cf.nfr = (uint32_t)F.long_nfr;
      cf.max_fe = (uint32_t)F.long_maxfe;
      cf.iter_max = (uint32_t)F.iters[0];
      cf.flags = (uint32_t)F.ets[0] & 3u;
      if (!hw_run(&cf, 0, (int)(F.wait & 1), &h, &wall, &stopped, &wt)) {
        frun_line("FLONG", cd, -1, &cf, 0, 0, (int)(F.wait & 1), &h, wall, &wt);
        check_hw(&cf, &h, 0);
      }
    }
  }
end:
#ifdef PLAT_ARENA
  o_key("MEM");
  o_u("arena_used", (uint64_t)plat_arena_used());
  o_u("dma_cap", (uint64_t)hal_dma_cap());
  o_end();
#endif
  o_key("RESULT");
  o_u("frames_replayed", (uint64_t)SS.cw);
  o_u("runs", (uint64_t)SS.calls);
  o_u("checks", (uint64_t)SS.checks);
  o_i("mismatches", SS.mism);
  o_i("errors", SS.errors);
  o_s("result", (SS.mism || SS.errors || SS.calls == 0) ? "FAIL" : "PASS");
  o_end();
  o_raw("SYSF END\r\n");
  return (SS.mism || SS.errors || SS.calls == 0) ? 1 : 0;
}
