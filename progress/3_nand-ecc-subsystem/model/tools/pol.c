/* Read retry policy Monte Carlo (src/policy.c): final FER, undetected, stage histogram, mean reads,
 * mean latency per point. No arguments; CFG keys:
 *   code, tlc_tab, days, pe, page [0]
 *   pts <alpha list>          sigma scale (project knob)
 *   mshift <d>                state mean shift d * s / 7 (project knob, chan_tlc_shift) [0]
 *   grid_g, grid_step         [21, 2.0]; grid centres = optimal thresholds of the UNSHIFTED channel (ref0)
 *   roff <list>               retry offsets in grid steps, one per retry (same offset on every boundary)
 *   soft <list>               soft stage levels (3 5 7), dstep [2], soft_off (grid steps) [0]
 *   hardA [15], lut_w [6], lut_scale [2.0], LUT from the sampled (shifted) channel (matched)
 *   dec_w "wc wm wa" [6 7 8], dec_nms [12], dec_it [20], dec_et a|b [a], dec_aupd 0|1 [0]
 *   t_sense_hard, t_sense_level, t_xfer_byte, t_dec_iter  [41, 14, 0.005, 10] us ([R7] constants)
 *   max_fe, max_frames, max_sec, seed, out
 * Frame f of point p: rng_seed(seed ^ (p << 48), f), message then cells (as fer.c). */
#include <stdlib.h>
#include <string.h>
#include "io.h"
#include "../src/chan.h"
#include "../src/enc.h"
#include "../src/llr.h"
#include "../src/policy.h"
#include "../src/rng.h"
#include "../src/sense.h"

int main(void)
{
  code_t c;
  chan_t ch0, ch;
  grid_t g;
  pol_cfg_t pc;
  pol_t pol;
  dfix_cfg_t fc;
  dfix_t df;
  double pts[64], ro[POL_MAXRETRY], sl[POL_MAXSOFT], mu[8], sg[8], ref0[4];
  int npts, p, i, k, B, bst[4];
  char *tab;
  FILE *fo;
  uint8_t *u, *cw, *q;
  int8_t *lq;
  long seed, max_fe, max_frames;
  double max_sec, msh;
  const char *et;

  if (cfg_load() || io_code(&c, cfg_s("code", "")) || !c.ddiag) { fprintf(stderr, "config/code\n"); return 1; }
  tab = io_read(cfg_s("tlc_tab", "../data/params/tlc_cui2021.txt"), NULL);
  if (!tab || chan_tlc_lookup(tab, (int)cfg_i("days", 30), (int)cfg_i("pe", 3000), mu, sg)) { fprintf(stderr, "tlc\n"); return 1; }
  npts = cfg_list("pts", pts, 64);
  memset(&pc, 0, sizeof pc);
  pc.nretry = cfg_list("roff", ro, POL_MAXRETRY);
  pc.nsoft = cfg_list("soft", sl, POL_MAXSOFT);
  for (k = 0; k < pc.nretry; k++) for (i = 0; i < 4; i++) pc.roff[k][i] = (int)ro[k];
  for (k = 0; k < pc.nsoft; k++) pc.soft_levels[k] = (int)sl[k];
  pc.dstep = (int)cfg_i("dstep", 2);
  for (i = 0; i < 4; i++) pc.soft_off[i] = (int)cfg_i("soft_off", 0);
  pc.hardA = (int)cfg_i("hardA", 15);
  pc.scale = cfg_d("lut_scale", 2.0);
  pc.t_sense_hard = cfg_d("t_sense_hard", 41); pc.t_sense_level = cfg_d("t_sense_level", 14);
  pc.t_xfer_byte = cfg_d("t_xfer_byte", 0.005); pc.t_dec_iter = cfg_d("t_dec_iter", 10);
  memset(&fc, 0, sizeof fc);
  if (sscanf(cfg_s("dec_w", "6 7 8"), "%d %d %d", &fc.wc, &fc.wm, &fc.wa) != 3) return 1;
  fc.corr = DF_NMS; fc.nms_num = (int)cfg_i("dec_nms", 12); fc.iters = (int)cfg_i("dec_it", 20);
  et = cfg_s("dec_et", "a");
  fc.et = !strcmp(et, "b") ? DF_ET_B : DF_ET_A;
  fc.aupd = (int)cfg_i("dec_aupd", 0);
  if (dfix_init(&df, &c, &fc)) { fprintf(stderr, "dfix\n"); return 1; }
  seed = cfg_i("seed", 1); max_fe = cfg_i("max_fe", 50); max_frames = (long)cfg_d("max_frames", 1e9);
  max_sec = cfg_d("max_sec", 1e9); msh = cfg_d("mshift", 0);
  fo = fopen(cfg_s("out", "pol.out"), "a");
  if (!fo) return 1;
  u = calloc(c.k + 64, 1); cw = calloc(c.n, 1); q = calloc(c.n, 1); lq = calloc(c.n, 1);
  fprintf(fo, "# policy: days %ld pe %ld page %ld mshift %g roff", cfg_i("days", 30), cfg_i("pe", 3000), cfg_i("page", 0), msh);
  for (k = 0; k < pc.nretry; k++) fprintf(fo, " %d", pc.roff[k][0]);
  fprintf(fo, " soft");
  for (k = 0; k < pc.nsoft; k++) fprintf(fo, " %d", pc.soft_levels[k]);
  fprintf(fo, " dstep %d soft_off %d hardA %d scale %g dec %d,%d,%d nms %d it %d et %s aupd %d seed %ld\n", pc.dstep,
          pc.soft_off[0], pc.hardA, pc.scale, fc.wc, fc.wm, fc.wa, fc.nms_num, fc.iters, et, fc.aupd, seed);
  for (p = 0; p < npts; p++) {
    long f, fail = 0, und = 0, stage_cnt[1 + POL_MAXRETRY + POL_MAXSOFT + 1], reads = 0, its = 0;
    double lat = 0, t0 = io_now(), rb[1 + POL_MAXRETRY], rb_opt;
    grid_t gopt;
    rdcfg_t rc1;
    memset(stage_cnt, 0, sizeof stage_cnt);
    chan_tlc(&ch0, mu, sg, pts[p]);
    B = chan_bounds(&ch0, (int)cfg_i("page", 0), bst);
    for (i = 0; i < B; i++) ref0[i] = chan_ref_opt(&ch0, bst[i]);   /* stale reference: unshifted optimum */
    ch = ch0;
    chan_tlc_shift(&ch, msh);
    if (grid_build(&g, &ch, (int)cfg_i("page", 0), (int)cfg_i("grid_g", 21), cfg_d("grid_step", 2.0), ref0)) { fprintf(stderr, "grid\n"); return 1; }
    if (policy_init(&pol, &pc, &g, &ch, 6)) { fprintf(stderr, "policy init\n"); return 1; }
    for (k = 0; k <= pc.nretry; k++) rb[k] = rber_analytic(&g, &ch, &pol.rc[k]);
    grid_build(&gopt, &ch, (int)cfg_i("page", 0), 15, 2.0, NULL);
    rdcfg_make(&rc1, &gopt, 1, 1, NULL);
    rb_opt = rber_analytic(&gopt, &ch, &rc1);
    for (f = 0; ; f++) {
      rng_t r;
      pol_res_t res;
      rng_seed(&r, (uint64_t)seed ^ ((uint64_t)p << 48), (uint64_t)f);
      for (i = 0; i < c.k; i += 32) {
        uint32_t w32 = rng_next(&r);
        int j;
        for (j = 0; j < 32 && i + j < c.k; j++) u[i + j] = (w32 >> j) & 1;
      }
      enc_qc(&c, u, cw);
      chan_sample(&g, cw, c.n, &r, q);
      policy_run(&pol, &df, q, cw, lq, &res);
      if (res.stage < 0) { fail++; stage_cnt[pol.nst]++; reads += pol.nst; }
      else { stage_cnt[res.stage]++; reads += res.stage + 1; }
      und += res.undetected;
      lat += res.latency_us;
      its += res.iters;
      if (fail + und >= max_fe || f + 1 >= max_frames || io_now() - t0 >= max_sec) { f++; break; }
    }
    fprintf(fo, "pt %g rber_ref0 %.4e", pts[p], rb[0]);
    for (k = 1; k <= pc.nretry; k++) fprintf(fo, " rber_retry%d %.4e", k, rb[k]);
    fprintf(fo, " rber_opt %.4e frames %ld fail %ld fer %.4e undet %ld mean_reads %.4f mean_lat_us %.1f mean_iters %.3f sec %.1f stages",
            rb_opt, f, fail, (double)(fail + und) / f, und, (double)reads / f, lat / f, (double)its / f, io_now() - t0);
    for (k = 0; k <= pol.nst; k++) fprintf(fo, " %ld", stage_cnt[k]);
    fprintf(fo, "\n");
    fflush(fo);
  }
  fclose(fo);
  return 0;
}
