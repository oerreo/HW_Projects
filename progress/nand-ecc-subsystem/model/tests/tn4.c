/* make test: N4-0 golden additions (src/gapi.h "N4-0 additions", docs/spec/hierarchy.md 5, G1-G4, G6, G7, G9).
 * No arguments; paths from CFG (test.cfg). Prints one line per item and "TOTAL items N, failed F, PASS|FAIL",
 * then the reference values of the Questa DPI smoke test (tb/dpi/tb_dpi_smoke.sv) as "DPIREF" lines.
 * Every check recomputes the value on an independent path where one exists:
 *   G1 syndrome bits from the QC rule (check (r, i) = XOR of x[c Z + (i + S[r][c]) mod Z]), not from code_t rows
 *   G2 hard changes recounted from the traced layer outputs (variable of edge from the QC rule)
 *   G3 par from the traced lane inputs, ET-B flags from par and the recount, stop iteration of an ET-B decode
 *   G4 RTL ROM order (rtl/gen/ldpc_rom_<code>.txt, tools/romgen.py) through g_cfg_order: replay of the
 *      ordered trace with the unit kernels in that order (idx exact, no tie rule), final results equal to
 *      ascending order, g_cfg_order(-1) restores ascending order
 *   G6 byte image and status words against the bit definition of ip1_arch.md 8.3
 *   G7 every int8 input for wc 2..8 against the rule
 *   G9 trace replay of s32 and t8 with the IP1 default configuration (natural and ROM order) */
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

/* "ORDER RD <layer> <cols>" lines of a ROM text file; returns 0 */
static int read_order(const char *path, int mb, int ord[][256], int *dcs)
{
  char *t = io_read(path, NULL), *p;
  int r;
  if (!t) return -1;
  for (r = 0; r < mb; r++) {
    char key[32];
    int cnt = 0;
    snprintf(key, sizeof key, "ORDER RD %d ", r);
    p = strstr(t, key);
    if (!p) { free(t); return -1; }
    p += strlen(key);
    while (*p && *p != '\n') {
      ord[r][cnt++] = (int)strtol(p, &p, 10);
      while (*p == ' ') p++;
    }
    dcs[r] = cnt;
  }
  free(t);
  return 0;
}

/* variable of edge j of check i in layer L for the column order cols (QC rule, numeric.md 1) */
static int var_of(const gctx_t *g, int L, const int *cols, int i, int j)
{
  const int Z = g_info(g, G_Z), c = cols[j];
  return c * Z + (i + g_shift(g, L, c)) % Z;
}

/* replay one traced decode with the unit kernels in the active edge order (g_layer_order): lane words,
 * R_old from the previous check state, CNU (q, f1, f2, idx exactly, sgn, par), R_new, APP update,
 * write-back, iteration-end APP and hard, G2 recount and G3 flags. Returns mismatches; *cnt values. */
static long replay(gctx_t *g, const int8_t *llr, long *cnt, int *iters_out)
{
  const int n = g_info(g, G_N), Z = g_info(g, G_Z), mb = g_info(g, G_MB), m = g_info(g, G_M);
  const int dcm = g_info(g, G_DCMAX);
  int16_t *app = calloc(n, 2), *tapp = calloc(n, 2), *li = calloc((size_t)Z * dcm, 2), *q = calloc((size_t)Z * dcm, 2),
          *ro = calloc((size_t)Z * dcm, 2), *rn = calloc((size_t)Z * dcm, 2), *lo = calloc((size_t)Z * dcm, 2),
          *lane = calloc(Z, 2), *f1 = calloc(Z, 2), *f2 = calloc(Z, 2), *pf1 = calloc(m, 2), *pf2 = calloc(m, 2),
          *blk = calloc(Z, 2), *qq = calloc(dcm, 2);
  uint8_t *idx = calloc(Z, 1), *sgn = calloc(Z, 1), *par = calloc(Z, 1), *pidx = calloc(m, 1), *psgn = calloc(m, 1),
          *hard = calloc(n, 1), *thard = calloc(n, 1), *h2 = calloc(n, 1), *psq = calloc((size_t)m * 256, 1),
          *hcur = calloc(n, 1);
  int cols[256], it, L, i, j, c, iters, synd, iters2, synd2, ok, ok2;
  long bad = 0, hch_tot = 0;
  *cnt = 0;
  ok = g_decode_trace(g, llr, hard, &iters, &synd);
  {
    const int hc_tr = g_hchg(g);
    ok2 = g_decode(g, llr, h2, &iters2, &synd2);
    bad += ok != ok2 || iters != iters2 || synd != synd2 || memcmp(hard, h2, n) || hc_tr != g_hchg(g);
  }
  for (i = 0; i < n; i++) { app[i] = llr[i]; hcur[i] = llr[i] < 0; }
  for (it = 0; it < iters; it++) {
    int hch_it = 0, sat = 1, st4[4];
    for (L = 0; L < mb; L++) {
      const int dc = g_layer_order(g, L, cols), ne = g_tr_layer(g, it, L, G_LI, li);
      bad += ne != dc * Z;
      g_tr_layer(g, it, L, G_Q, q);
      g_tr_layer(g, it, L, G_ROLD, ro);
      g_tr_layer(g, it, L, G_RNEW, rn);
      g_tr_layer(g, it, L, G_LO, lo);
      g_tr_cn(g, it, L, f1, f2, idx, sgn);
      bad += g_tr_par(g, it, L, par) != Z;
      for (j = 0; j < dc; j++) {
        c = cols[j];
        g_shift_fwd(Z, g_shift(g, L, c), app + c * Z, blk);
        g_tr_lane(g, it, L, G_LI, j, lane);
        for (i = 0; i < Z; i++) { bad += blk[i] != lane[i] || lane[i] != li[i * dc + j]; (*cnt)++; }
      }
      for (i = 0; i < Z; i++) {
        const int ck = L * Z + i;
        int st[5], p = 0;
        for (j = 0; j < dc; j++) {
          int r = it == 0 ? 0 : g_rsel(pf1[ck], pf2[ck], pidx[ck], psgn[ck], psq[(size_t)ck * 256 + j], j);
          bad += r != ro[i * dc + j];
          p ^= li[i * dc + j] < 0;
          (*cnt)++;
        }
        g_cnu(g, dc, li + i * dc, ro + i * dc, qq, st);
        for (j = 0; j < dc; j++) { bad += qq[j] != q[i * dc + j]; (*cnt)++; }
        /* idx compared exactly: the edge order of the decoder is the order the kernels were fed */
        bad += st[0] != f1[i] || st[1] != f2[i] || st[2] != idx[i] || st[3] != sgn[i] || st[4] != par[i] || p != par[i];
        *cnt += 6;
        sat &= !p;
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
      /* write-back through the inverse shifter, and the G2 recount (variable from the QC rule) */
      for (j = 0; j < dc; j++) {
        c = cols[j];
        for (i = 0; i < Z; i++) lane[i] = lo[i * dc + j];
        g_shift_inv(Z, g_shift(g, L, c), lane, app + c * Z);
        for (i = 0; i < Z; i++) {
          const int v = var_of(g, L, cols, i, j), h = lo[i * dc + j] < 0;
          if (h != hcur[v]) { hcur[v] = (uint8_t)h; hch_it++; }
        }
      }
    }
    g_tr_iter(g, it, tapp, thard);
    for (i = 0; i < n; i++) { bad += app[i] != tapp[i] || thard[i] != (app[i] < 0) || hcur[i] != thard[i]; *cnt += 2; }
    hch_tot += hch_it;
    bad += g_tr_etb(g, it, st4) != 0;
    bad += st4[0] != sat || st4[1] != (hch_it > 0) || st4[2] != hch_it || st4[3] != hch_tot;
    *cnt += 4;
  }
  bad += memcmp(thard, hard, n) != 0 || hch_tot != g_hchg(g);
  /* stop rule of the configured ET against the recomputed flags */
  if (g_info(g, G_ET) == 2) {
    int st4[4], first = -1;
    for (it = 0; it < iters && first < 0; it++) { g_tr_etb(g, it, st4); if (st4[0] && !st4[1]) first = it; }
    bad += ok ? first != iters - 1 : first >= 0;
  }
  if (iters_out) *iters_out = iters;
  free(app); free(tapp); free(li); free(q); free(ro); free(rn); free(lo); free(lane); free(f1); free(f2); free(pf1);
  free(pf2); free(blk); free(qq); free(idx); free(sgn); free(par); free(pidx); free(psgn); free(hard); free(thard);
  free(h2); free(psq); free(hcur);
  return bad;
}

int main(void)
{
  const char *names[3] = {"m128", "s32", "t8"};
  char *tab, *txt[3];
  gctx_t *G[3];
  int ci;
  if (cfg_load()) { printf("no config\n"); return 1; }
  tab = io_read(cfg_s("tlc_tab", ""), NULL);
  for (ci = 0; ci < 3; ci++) {
    txt[ci] = io_read(cfg_s(names[ci], ""), NULL);
    G[ci] = txt[ci] ? g_new(txt[ci]) : NULL;
  }
  if (!tab || !G[0] || !G[1] || !G[2]) { printf("missing inputs\n"); return 1; }

  /* ---------------------------------------------------------------- G1 */
  {
    long bad = 0, bits = 0;
    int unsat_sum = 0;
    for (ci = 0; ci < 3; ci++) {
      gctx_t *g = G[ci];
      const int n = g_info(g, G_N), k = g_info(g, G_K), m = g_info(g, G_M), Z = g_info(g, G_Z), mb = g_info(g, G_MB),
                nb = g_info(g, G_NB);
      uint8_t *u = calloc(k, 1), *x = calloc(n, 1), *s = calloc(m, 1);
      int f, i, r, c;
      for (f = 0; f < 40; f++) {
        uint32_t w[4];
        int cnt, ref = 0;
        g_rng_words(31 + ci, (uint64_t)f, w, 4);
        for (i = 0; i < k; i++) u[i] = (uint8_t)((w[i % 4] >> (i % 32)) ^ (i * 7 + f)) & 1;
        g_encode(g, u, x);
        if (f) for (i = 0; i < (f % 9); i++) x[(int)((w[i % 4] + 977u * i) % (uint32_t)n)] ^= 1;   /* f % 9 flips */
        cnt = g_syndrome_vec(g, x, s);
        for (r = 0; r < mb; r++)
          for (i = 0; i < Z; i++) {
            int p = 0;
            for (c = 0; c < nb; c++) if (g_shift(g, r, c) >= 0) p ^= x[c * Z + (i + g_shift(g, r, c)) % Z];
            bad += p != s[r * Z + i];
            ref += p;
            bits++;
          }
        bad += cnt != ref || cnt != g_syndrome(g, x) || (f == 0 && cnt != 0);
        unsat_sum += cnt;
      }
      free(u); free(x); free(s);
    }
    item("n4 syndrome bits (G1)", bad == 0, "m128/s32/t8, 40 words each (codeword, then 1..8 flips): %ld check bits "
         "vs the QC rule, count = g_syndrome; unsatisfied total %d; mismatches %ld", bits, unsat_sum, bad);
  }

  /* ---------------------------------------------------------------- G2, G3, G4, G9: traces */
  {
    struct { int ci, wc, wm, wa, corr, par, it, et, aupd; double alpha; int lev, nf; const char *name; } cs[] = {
      {0, 6, 7, 8, 0, 12, 20, 1, 1, 2.1, 7, 3, "m128 IP1 default"},
      {0, 6, 7, 8, 0, 12, 20, 2, 1, 2.1, 7, 3, "m128 IP1 ET-B"},
      {1, 6, 7, 8, 0, 12, 20, 1, 1, 2.3, 7, 6, "s32 IP1 default"},
      {1, 6, 7, 8, 0, 12, 20, 2, 1, 2.3, 7, 6, "s32 IP1 ET-B"},
      {1, 6, 7, 8, 0, 12, 12, 0, 0, 2.6, 7, 4, "s32 SAT no ET"},
      {2, 6, 7, 8, 0, 12, 20, 1, 1, 2.8, 7, 40, "t8 IP1 default"},
      {2, 6, 7, 8, 0, 12, 20, 2, 1, 2.8, 7, 40, "t8 IP1 ET-B"},
      {2, 5, 6, 7, 1, 1, 10, 0, 1, 2.8, 5, 40, "t8 OMS no ET"},
    };
    int ord[3][8][256], dcs[3][8], k;
    long tie_tot = 0;
    for (ci = 0; ci < 3; ci++) {
      char path[256];
      snprintf(path, sizeof path, "%s/ldpc_rom_%s.txt", cfg_s("rom_dir", "../rtl/gen"), names[ci]);
      if (read_order(path, g_info(G[ci], G_MB), ord[ci], dcs[ci])) { printf("missing %s\n", path); return 1; }
    }
    for (k = 0; k < (int)(sizeof cs / sizeof cs[0]); k++) {
      gctx_t *g = G[cs[k].ci];
      const int n = g_info(g, G_N), mb = g_info(g, G_MB), Z = g_info(g, G_Z);
      gch_t *hc = g_ch_new(tab, 30, 3000, cs[k].alpha, 0, 15, 2.0, cs[k].lev, 2, cs[k].wc, 3.0, 15);
      int8_t *l = calloc(n, 1);
      uint8_t *h0 = calloc(n, 1), *h1 = calloc(n, 1);
      int f, L, itsum = 0, ordsum = 0, failed = 0;
      long bad = 0, cnt = 0, c1, ties = 0, hsum = 0;
      for (L = 0; L < mb; L++) bad += g_layer_order(g, L, NULL) != dcs[cs[k].ci][L];
      if (!hc || g_cfg(g, cs[k].wc, cs[k].wm, cs[k].wa, cs[k].corr, cs[k].par, cs[k].it, cs[k].et, cs[k].aupd)) bad++;
      for (f = 0; f < cs[k].nf && !bad; f++) {
        int it0, it1, s0, s1, ok0, ok1, hc0, itr;
        g_frame(g, hc, 707 + k, (uint64_t)f, 0, NULL, NULL, NULL, l);
        /* ascending order */
        bad += replay(g, l, &c1, &itr);
        cnt += c1;
        itsum += itr;
        ok0 = g_decode(g, l, h0, &it0, &s0);
        hc0 = g_hchg(g);
        hsum += hc0;
        failed += !ok0;
        /* RTL ROM order: idx exact in the ordered replay, results equal to ascending order */
        for (L = 0; L < mb; L++) bad += g_cfg_order(g, L, ord[cs[k].ci][L]) != 0;
        bad += replay(g, l, &c1, &itr);
        cnt += c1;
        ordsum += itr;
        ok1 = g_decode(g, l, h1, &it1, &s1);
        bad += ok0 != ok1 || it0 != it1 || s0 != s1 || hc0 != g_hchg(g) || memcmp(h0, h1, n);
        /* ties: ordered idx and ascending idx point to different columns (f1 == f2 there) */
        if (f == 0) {
          int16_t *f1 = calloc(Z, 2), *f2 = calloc(Z, 2);
          uint8_t *ix = calloc(Z, 1), *ix0 = calloc(Z, 1);
          int cols0[256], colsr[256], i;
          long tl = 0;
          uint8_t *hh = calloc(n, 1);
          int it, itn;
          g_decode_trace(g, l, hh, &itn, NULL);
          {
            int (*sav)[256] = malloc(sizeof(int) * 256 * (size_t)itn * mb);
            for (it = 0; it < itn; it++)
              for (L = 0; L < mb; L++) {
                g_layer_order(g, L, colsr);
                g_tr_cn(g, it, L, f1, f2, ix, NULL);
                for (i = 0; i < Z; i++) sav[it * mb + L][i] = colsr[ix[i]] | (f1[i] == f2[i]) << 16;
              }
            g_cfg_order(g, -1, NULL);
            g_decode_trace(g, l, hh, &itn, NULL);
            for (it = 0; it < itn; it++)
              for (L = 0; L < mb; L++) {
                g_layer_cols(g, L, cols0);
                g_tr_cn(g, it, L, f1, f2, ix0, NULL);
                for (i = 0; i < Z; i++) {
                  int a = sav[it * mb + L][i] & 0xFFFF, tie = sav[it * mb + L][i] >> 16;
                  if (a != cols0[ix0[i]]) { if (tie) tl++; else bad++; }
                }
              }
            free(sav);
          }
          ties += tl;
          free(f1); free(f2); free(ix); free(ix0); free(hh);
        }
        g_cfg_order(g, -1, NULL);
        for (L = 0; L < mb; L++) {   /* restored: ascending order again */
          int a[256], b[256], dc = g_layer_order(g, L, a), j;
          g_layer_cols(g, L, b);
          for (j = 0; j < dc; j++) bad += a[j] != b[j];
        }
        {
          int it2, s2, ok2 = g_decode(g, l, h1, &it2, &s2);
          bad += ok2 != ok0 || it2 != it0 || s2 != s0 || memcmp(h0, h1, n) || g_hchg(g) != hc0;
        }
      }
      tie_tot += ties;
      item(k < 2 ? "n4 trace + ROM order (G2 G3 G4)" : "n4 trace + ROM order (G2-G4 G9)", bad == 0 && cnt > 0,
           "%s: %d frames (failed %d), iterations %d / %d (ascending / ROM order), hchg sum %ld, values compared %ld,"
           " idx ties between the orders in frame 0: %ld; mismatches %ld",
           cs[k].name, cs[k].nf, failed, itsum, ordsum, hsum, cnt, ties, bad);
      g_ch_del(hc);
      free(l); free(h0); free(h1);
    }
    {
      int bad = 0, cols[256], dc = g_layer_cols(G[0], 0, cols), t;
      t = cols[0]; cols[0] = cols[1]; cols[1] = t;
      bad += g_cfg_order(G[0], 0, cols) != 0;          /* a swap is fine */
      cols[1] = cols[0];
      bad += g_cfg_order(G[0], 0, cols) != -1;         /* duplicate column */
      bad += g_cfg_order(G[0], 8, cols) != -1;         /* no such layer */
      cols[1] = 71;
      bad += g_cfg_order(G[0], 0, cols) != -1;         /* column not in the layer (layer 0 has no column 71) */
      bad += g_cfg_order(G[0], -1, NULL) != 0;
      item("n4 order argument checks (G4)", bad == 0, "swap accepted, duplicate / foreign column / bad layer rejected, "
           "reset; layer 0 dc %d", dc);
    }
    for (ci = 0; ci < 3; ci++) g_cfg_default(G[ci]);
  }

  /* ---------------------------------------------------------------- G6 */
  {
    uint8_t bits[1200], by[160];
    uint32_t w[2];
    long bad = 0;
    int i, n;
    uint32_t r = 12345;
    for (n = 1; n <= 1200; n += 37) {
      for (i = 0; i < n; i++) { r = r * 1103515245u + 12345u; bits[i] = (r >> 16) & 1; }
      memset(by, 0xEE, sizeof by);
      g_pack_bits(bits, n, by);
      for (i = 0; i < (n + 7) / 8 * 8; i++) bad += ((by[i / 8] >> (i % 8)) & 1) != (i < n ? bits[i] : 0);
      bad += by[(n + 7) / 8] != 0xEE;
    }
    for (i = 0; i < 16; i++) bits[i] = (0x8421 >> i) & 1;   /* 0x8421 -> bytes 21 84 */
    g_pack_bits(bits, 16, by);
    bad += by[0] != 0x21 || by[1] != 0x84;
    g_status(20, 1, 0, 1234, 0, w);
    bad += w[0] != 0x54u || w[1] != 1234u;
    g_status(63, 0, 1024, 0xFFFFFF, 1, w);
    bad += w[0] != (0x3Fu | 0x80u | (1024u << 16)) || w[1] != 0xFFFFFFu;
    g_status(5, 1, 17, 0x1000000, 1, w);
    bad += w[0] != (5u | 0x40u | 0x80u | (17u << 16)) || w[1] != 0xFFFFFFu;
    item("n4 byte image and status (G6)", bad == 0, "bit j -> byte j/8 bit j%%8 for n 1..1200 (33 lengths, tail "
         "bits 0, no write past (n+7)/8); 0x8421 -> 21 84; status words of 3 records incl. hchg saturation; bad %ld", bad);
  }

  /* ---------------------------------------------------------------- G7 */
  {
    long bad = 0, nsat = 0;
    int wc, x;
    int8_t in[256], out[256];
    for (wc = 2; wc <= 8; wc++) {
      const int mx = (1 << (wc - 1)) - 1;
      int cnt = 0;
      for (x = -128; x <= 127; x++) {
        const int want = x > mx ? mx : (x < -mx ? -mx : x);
        bad += g_llr_sat(x, wc) != want;
        in[x + 128] = (int8_t)x;
        cnt += x > mx || x < -mx;
      }
      bad += g_llr_sat_vec(in, 256, wc, out) != cnt;
      for (x = 0; x < 256; x++) bad += out[x] != g_llr_sat(in[x], wc);
      nsat += cnt;
    }
    item("n4 LLR range saturation (G7)", bad == 0, "every int8 for wc 2..8: sat to +-(2^(wc-1)-1), count of inputs "
         "outside the range (sum %ld); bad %ld", nsat, bad);
  }

  /* ---------------------------------------------------------------- DPI smoke reference (not an item) */
  {
    /* t8, IP1 default config, the frames tb/dpi/tb_dpi_smoke.sv builds through DPI (g_frame with this channel) */
    gctx_t *g = G[2];
    gch_t *hc = g_ch_new(tab, 30, 3000, 3.4, 0, 15, 2.0, 7, 2, 6, 3.0, 15);
    int8_t l[96];
    uint8_t hd[96], cw[96];
    int f;
    g_cfg_default(g);
    for (f = 0; f < 8; f++) {
      int it, sy, ok;
      g_frame(g, hc, 0x4E34u, (uint64_t)f, 0, NULL, cw, NULL, l);
      ok = g_decode(g, l, hd, &it, &sy);
      printf("DPIREF f %d llr %08x cw %08x hard %08x iters %d ok %d synd %d hchg %d err %d\n", f,
             g_hash((const uint8_t *)l, 96), g_hash(cw, 96), g_hash(hd, 96), it, ok, sy, g_hchg(g),
             (int)(memcmp(hd, cw, 96) != 0));
    }
    g_ch_del(hc);
  }
  for (ci = 0; ci < 3; ci++) { g_del(G[ci]); free(txt[ci]); }
  free(tab);
  printf("TOTAL items %d, failed %d, %s\n", n_items, n_fail, n_fail ? "FAIL" : "PASS");
  return n_fail != 0;
}
