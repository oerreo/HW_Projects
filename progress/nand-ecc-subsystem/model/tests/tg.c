/* make test: golden kernel-boundary API (src/gapi.c, N3). No arguments; paths from CFG (test.cfg).
 * The unit kernels (shifter, CNU, R select, APP update, one channel cell) are checked value by value against
 * the dfix_decode trace and chan_sample; the frame order against the raw xoshiro words (numeric.md 2).
 * Prints one line per item and "TOTAL items N, failed F, PASS|FAIL". */
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../tools/io.h"
#include "../src/gapi.h"

static int n_items, n_fail;
static void item(const char *name, int ok, const char *fmt, ...)
{
  va_list ap;
  n_items++;
  if (!ok) n_fail++;
  printf("%-4s %-34s ", ok ? "ok" : "FAIL", name);
  va_start(ap, fmt);
  vprintf(fmt, ap);
  va_end(ap);
  printf("\n");
  fflush(stdout);
}

/* replay one traced decode with the unit kernels; returns mismatches, *cnt = values compared */
static long replay(gctx_t *g, const int8_t *llr, long *cnt)
{
  const int n = g_info(g, G_N), Z = g_info(g, G_Z), mb = g_info(g, G_MB), m = g_info(g, G_M);
  int16_t *app = calloc(n, 2), *tapp = calloc(n, 2), *li = calloc(64 * 1024, 2), *q = calloc(64 * 1024, 2),
          *ro = calloc(64 * 1024, 2), *rn = calloc(64 * 1024, 2), *lo = calloc(64 * 1024, 2), *lane = calloc(Z, 2),
          *f1 = calloc(Z, 2), *f2 = calloc(Z, 2), *pf1 = calloc(m, 2), *pf2 = calloc(m, 2), *blk = calloc(Z, 2),
          *qq = calloc(1024, 2);
  uint8_t *idx = calloc(Z, 1), *sgn = calloc(Z, 1), *pidx = calloc(m, 1), *psgn = calloc(m, 1), *hard = calloc(n, 1),
          *thard = calloc(n, 1), *h2 = calloc(n, 1), *psq = calloc(64 * 1024 * 8, 1);
  int cols[256], it, L, i, j, c, iters, synd, iters2, synd2, ok, ok2;
  long bad = 0;
  *cnt = 0;
  ok = g_decode_trace(g, llr, hard, &iters, &synd);
  ok2 = g_decode(g, llr, h2, &iters2, &synd2);
  bad += ok != ok2 || iters != iters2 || synd != synd2 || memcmp(hard, h2, n);
  for (i = 0; i < n; i++) app[i] = llr[i];
  for (it = 0; it < iters; it++) {
    for (L = 0; L < mb; L++) {
      const int dc = g_layer_cols(g, L, cols), ne = g_tr_layer(g, it, L, G_LI, li);
      bad += ne != dc * Z;
      g_tr_layer(g, it, L, G_Q, q);
      g_tr_layer(g, it, L, G_ROLD, ro);
      g_tr_layer(g, it, L, G_RNEW, rn);
      g_tr_layer(g, it, L, G_LO, lo);
      g_tr_cn(g, it, L, f1, f2, idx, sgn);
      /* read shifter: lane word of block column cols[j] = APP block shifted by S[L][c] */
      for (j = 0; j < dc; j++) {
        c = cols[j];
        g_shift_fwd(Z, g_shift(g, L, c), app + c * Z, blk);
        g_tr_lane(g, it, L, G_LI, j, lane);
        for (i = 0; i < Z; i++) { bad += blk[i] != lane[i] || lane[i] != li[i * dc + j]; (*cnt)++; }
      }
      for (i = 0; i < Z; i++) {
        const int ck = L * Z + i;
        int st[5];
        /* R_old from the previous state of this check (zero before the first iteration) */
        for (j = 0; j < dc; j++) {
          int r = it == 0 ? 0 : g_rsel(pf1[ck], pf2[ck], pidx[ck], psgn[ck], psq[(size_t)ck * 256 + j], j);
          bad += r != ro[i * dc + j];
          (*cnt)++;
        }
        g_cnu(g, dc, li + i * dc, ro + i * dc, qq, st);
        for (j = 0; j < dc; j++) { bad += qq[j] != q[i * dc + j]; (*cnt)++; }
        bad += st[0] != f1[i] || st[1] != f2[i] || st[2] != idx[i] || st[3] != sgn[i];
        *cnt += 4;
        for (j = 0; j < dc; j++) {
          int sq = q[i * dc + j] < 0;
          int r = g_rsel(f1[i], f2[i], idx[i], sgn[i], sq, j);
          int a = g_app_upd(g, li[i * dc + j], ro[i * dc + j], q[i * dc + j], r);
          bad += r != rn[i * dc + j] || a != lo[i * dc + j];
          *cnt += 2;
          psq[(size_t)ck * 256 + j] = (uint8_t)sq;
        }
        pf1[ck] = f1[i]; pf2[ck] = f2[i]; pidx[ck] = idx[i]; psgn[ck] = sgn[i];
      }
      /* write shifter: lane_out back into the APP blocks */
      for (j = 0; j < dc; j++) {
        c = cols[j];
        for (i = 0; i < Z; i++) lane[i] = lo[i * dc + j];
        g_shift_inv(Z, g_shift(g, L, c), lane, app + c * Z);
      }
    }
    g_tr_iter(g, it, tapp, thard);
    for (i = 0; i < n; i++) { bad += app[i] != tapp[i] || thard[i] != (app[i] < 0); *cnt += 2; }
  }
  bad += memcmp(thard, hard, n) != 0;
  free(app); free(tapp); free(li); free(q); free(ro); free(rn); free(lo); free(lane); free(f1); free(f2); free(pf1);
  free(pf2); free(blk); free(qq); free(idx); free(sgn); free(pidx); free(psgn); free(hard); free(thard); free(h2);
  free(psq);
  return bad;
}

int main(void)
{
  char *tab, *tm128, *ts32, *tt8;
  gctx_t *g, *gs, *gt;
  gch_t *h;
  if (cfg_load()) { printf("no config\n"); return 1; }
  tab = io_read(cfg_s("tlc_tab", ""), NULL);
  tm128 = io_read(cfg_s("m128", ""), NULL);
  ts32 = io_read(cfg_s("s32", ""), NULL);
  tt8 = io_read(cfg_s("t8", ""), NULL);
  if (!tab || !tm128 || !ts32 || !tt8) { printf("missing inputs\n"); return 1; }
  g = g_new(tm128); gs = g_new(ts32); gt = g_new(tt8);
  item("gapi context m128/s32/t8", g && gs && gt && g_info(g, G_N) == 9216 && g_info(g, G_K) == 8192 &&
       g_info(g, G_MB) == 8 && g_info(g, G_NB) == 72 && g_info(g, G_Z) == 128 && g_info(g, G_ITERS) == 20 &&
       g_info(g, G_AUPD) == 1 && g_info(gs, G_N) == 2304 && g_info(gt, G_N) == 96,
       "m128 n %d k %d mb %d nb %d Z %d edges %d, default it %d aupd %d wc/wm/wa %d/%d/%d", g_info(g, G_N),
       g_info(g, G_K), g_info(g, G_MB), g_info(g, G_NB), g_info(g, G_Z), g_info(g, G_NEDGE), g_info(g, G_ITERS),
       g_info(g, G_AUPD), g_info(g, G_WC), g_info(g, G_WM), g_info(g, G_WA));
  {
    int L, cols[128], tot = 0, okc = 1;
    for (L = 0; L < 8; L++) {
      int dc = g_layer_cols(g, L, cols), j;
      tot += dc;
      for (j = 1; j < dc; j++) okc &= cols[j] > cols[j - 1];
    }
    item("gapi layer columns", okc && tot * 128 == g_info(g, G_NEDGE), "sum dc %d x Z = edges %d", tot, g_info(g, G_NEDGE));
  }
  {
    static const uint8_t a = 0x61;
    uint8_t bits[13] = {1, 0, 0, 0, 0, 1, 0, 1, 1, 1, 1, 1, 1};
    char hx[8];
    g_bits_hex(bits, 13, hx);
    item("gapi hash and hex packing", g_hash(NULL, 0) == 0x811C9DC5u && g_hash(&a, 1) == 0xE40C292Cu && !strcmp(hx, "1af1"),
         "FNV-1a 32 empty %08x, 'a' %08x, bits 1000 0101 1111 1 -> %s", g_hash(NULL, 0), g_hash(&a, 1), hx);
  }
  /* channel cell and frame order */
  h = g_ch_new(tab, 30, 3000, 2.0, 0, 15, 2.0, 7, 2, 6, 3.0, 15);
  {
    const int n = 9216, k = 8192, nw = k / 32 + 2 * n;
    uint8_t *u = calloc(k, 1), *cw = calloc(n, 1), *q = calloc(n, 1), *u2 = calloc(k, 1), *cw2 = calloc(n, 1), *q2 = calloc(n, 1);
    int8_t *l = calloc(n, 1), *l2 = calloc(n, 1);
    uint32_t *w = calloc(nw, 4);
    long bad = 0;
    int f, i;
    for (f = 0; f < 4; f++) {
      g_frame(g, h, 0x1234ull ^ (1ull << 48), (uint64_t)f, 0, u, cw, q, l);
      g_frame(g, h, 0x1234ull ^ (1ull << 48), (uint64_t)f, 0, u2, cw2, q2, l2);
      bad += memcmp(u, u2, k) || memcmp(cw, cw2, n) || memcmp(q, q2, n) || memcmp(l, l2, n);
      g_rng_words(0x1234ull ^ (1ull << 48), (uint64_t)f, w, nw);
      for (i = 0; i < k; i++) bad += u[i] != ((w[i / 32] >> (i % 32)) & 1);
      for (i = 0; i < n; i++) {
        int qq = g_ch_q(h, cw[i], w[k / 32 + 2 * i], w[k / 32 + 2 * i + 1]);
        bad += qq != q[i] || g_ch_llr(h, qq) != l[i];
      }
      bad += g_syndrome(g, cw) != 0;
    }
    item("gapi frame order and cell sampler", h && bad == 0, "4 frames: message words, %d cells each by g_ch_q from raw words = chan_sample, llr_map; mismatches %ld", n, bad);
    free(u); free(cw); free(q); free(u2); free(cw2); free(q2); free(l); free(l2); free(w);
  }
  {
    int qv, bad = 0, s, j, npt = g_ch_info(h, G_NPT);
    for (qv = 0; qv <= npt; qv++) {
      int r = g_ch_reg(h, qv);
      bad += r < 0 || r >= g_ch_info(h, G_NREG);
      if (qv) bad += r < g_ch_reg(h, qv - 1);
    }
    /* table boundary rule of numeric.md 3.2: u = T is above the grid point */
    for (s = 0; s < g_ch_info(h, G_NSTATE); s++)
      for (j = 0; j < npt; j++) {
        uint32_t t = g_ch_T(h, s, j);
        int bit = -1, b, r1;
        for (b = 0; b < 2 && bit < 0; b++)
          for (r1 = 0; r1 < 4; r1++) if (g_ch_state(h, b, (uint32_t)r1 << 30) == s) { bit = b; break; }
        for (r1 = 0; r1 < 4; r1++) if (g_ch_state(h, bit, (uint32_t)r1 << 30) == s) break;
        if (t > 0 && t < 0xFFFFFFFFu) {
          int qa = g_ch_q(h, bit, (uint32_t)r1 << 30, t), qb = g_ch_q(h, bit, (uint32_t)r1 << 30, t - 1);
          bad += qa < j + 1 || qb > j;
        }
      }
    item("gapi read map and table boundaries", bad == 0, "npt %d, nreg %d, rber %.3e; u = T[s][j] counts point j, T - 1 does not; bad %d",
         npt, g_ch_info(h, G_NREG), g_ch_rber(h), bad);
  }
  /* trace replay with the unit kernels */
  {
    struct { gctx_t *g; int wc, wm, wa, corr, par, it, et, aupd; double alpha; int lev, nf; const char *name; } cs[] = {
      {NULL, 6, 7, 8, 0, 12, 20, 1, 1, 2.1, 7, 3, "m128 (6,7,8) NMS EXACT ET-A"},
      {NULL, 6, 7, 8, 0, 12, 12, 0, 0, 2.0, 7, 2, "m128 (6,7,8) NMS SAT none"},
      {NULL, 6, 6, 7, 1, 1, 15, 2, 1, 2.6, 7, 3, "s32 (6,6,7) OMS EXACT ET-B"},
      {NULL, 5, 6, 7, 0, 13, 10, 1, 0, 2.8, 5, 6, "t8 (5,6,7) NMS SAT ET-A"},
    };
    int ci;
    cs[0].g = g; cs[1].g = g; cs[2].g = gs; cs[3].g = gt;
    for (ci = 0; ci < 4; ci++) {
      gch_t *hc = g_ch_new(tab, 30, 3000, cs[ci].alpha, 0, 15, 2.0, cs[ci].lev, 2, cs[ci].wc, 3.0, 15);
      int n = g_info(cs[ci].g, G_N), f, itsum = 0;
      int8_t *l = calloc(n, 1);
      long bad = 0, cnt = 0, c1;
      if (!hc || g_cfg(cs[ci].g, cs[ci].wc, cs[ci].wm, cs[ci].wa, cs[ci].corr, cs[ci].par, cs[ci].it, cs[ci].et, cs[ci].aupd)) bad++;
      for (f = 0; f < cs[ci].nf && !bad; f++) {
        int itu;
        uint8_t *hd = calloc(n, 1);
        g_frame(cs[ci].g, hc, 99 + ci, (uint64_t)f, 0, NULL, NULL, NULL, l);
        bad += replay(cs[ci].g, l, &c1);
        cnt += c1;
        g_decode(cs[ci].g, l, hd, &itu, NULL);
        itsum += itu;
        free(hd);
      }
      item("gapi trace replay", bad == 0 && cnt > 0, "%s: %d frames, %d iterations, values compared %ld, mismatches %ld",
           cs[ci].name, cs[ci].nf, itsum, cnt, bad);
      g_ch_del(hc);
      free(l);
    }
    g_cfg_default(g); g_cfg_default(gs); g_cfg_default(gt);
  }
  g_ch_del(h);
  g_del(g); g_del(gs); g_del(gt);
  printf("TOTAL items %d, failed %d, %s\n", n_items, n_fail, n_fail ? "FAIL" : "PASS");
  return n_fail != 0;
}
