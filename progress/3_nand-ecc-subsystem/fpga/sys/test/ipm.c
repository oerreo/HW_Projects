/*
 * C register models of ldpc_dec_top, ldpc_enc_top and fer_top (ipm.h).
 */
#include <stdlib.h>
#include <string.h>
#include "ipm.h"
#include "code.h"
#include "dec_fix.h"
#include "enc.h"
#include "hal_cache.h"
#include "ipregs.h"
#include "rng.h"

static code_t C;
static int lz, n, k, ob, os, kb;
static uint32_t chash;

static uint32_t fnv_shift(const code_t *c)
{
  uint32_t h = 0x811C9DC5u;
  int i, b;
  for (i = 0; i < c->mb * c->nb; i++)
    for (b = 0; b < 2; b++) {
      h ^= (uint8_t)((uint16_t)c->S[i] >> (8 * b));
      h *= 0x01000193u;
    }
  return h;
}

/* model decoders (own cache, IP1 format) */
static struct {
  int it, et, used;
  dfix_t d;
} md[8];

static dfix_t *mdec(int it, int et)
{
  int i;
  dfix_cfg_t fc;
  for (i = 0; i < 8; i++)
    if (md[i].used && md[i].it == it && md[i].et == et) return &md[i].d;
  for (i = 0; i < 8 && md[i].used; i++) {
  }
  if (i == 8) i = 0, dfix_free(&md[0].d);
  memset(&fc, 0, sizeof fc);
  fc.wc = 6, fc.wm = 7, fc.wa = 8, fc.corr = DF_NMS, fc.nms_num = 12, fc.iters = it, fc.et = et;
  fc.aupd = DF_AUPD_EXACT;
  if (dfix_init(&md[i].d, &C, &fc)) abort();
  md[i].it = it, md[i].et = et, md[i].used = 1;
  return &md[i].d;
}

static int sat_llr(int x, int *bad)
{
  if (x > 31) { *bad = 1; return 31; }
  if (x < -31) { *bad = 1; return -31; }
  return x;
}

static void pack(const uint8_t *bits, int nb, uint8_t *out)
{
  int j;
  memset(out, 0, (size_t)(nb + 7) / 8u);
  for (j = 0; j < nb; j++)
    if (bits[j]) out[j >> 3] |= (uint8_t)(1u << (j & 7));
}

int ipm_init(const char *code_text)
{
  if (code_parse_qc(&C, code_text) || !C.qc || !C.ddiag) return -1;
  n = C.n, k = C.k, ob = (n + 7) / 8, os = (ob + 7) & ~7, kb = k / 8;
  for (lz = 0; (1 << lz) < C.Z; lz++) {
  }
  chash = fnv_shift(&C);
  memset(md, 0, sizeof md);
  return 0;
}

/* ================================================================ ldpc_dec_top (ip1_arch.md 8) */
static struct {
  uint32_t reg[64];          /* 0x00..0xFC by offset / 4 */
  int8_t lut[64];
  int done, busy;
  uint64_t cyc;
  uint32_t ops;
} D;
static int d_init;

static void d_reset(void)
{
  memset(&D, 0, sizeof D);
  D.reg[DEC_ITER_MAX / 4] = 20;
  D.reg[DEC_FLAGS / 4] = 0x0D;
  D.reg[DEC_HCHG_TH / 4] = 4096;
  d_init = 1;
}

static int nb_fmt(int fmt) { return fmt == 0 ? n : fmt == 1 ? 8 * ((n + 15) / 16) : 8 * ((n + 9) / 10); }

static void d_run(void)
{
  uint32_t *R = D.reg;
  uint32_t in = R[DEC_IN_ADDR / 4], out = R[DEC_OUT_ADDR / 4], st = R[DEC_STAT_ADDR / 4];
  uint32_t ncw = R[DEC_NCW / 4], itm = R[DEC_ITER_MAX / 4], fl = R[DEC_FLAGS / 4], th = R[DEC_HCHG_TH / 4];
  int et = (int)(fl & 3u), fmt = (int)((fl >> 5) & 3u), oen = (fl >> 2) & 1, sen = (fl >> 3) & 1, oi = (fl >> 4) & 1;
  int obo = oi ? kb : ob, oso = (obo + 7) & ~7, nbin = fmt == 3 ? 0 : nb_fmt(fmt);
  uint32_t e = 0, kk;
  int8_t *llr = malloc((size_t)n);
  uint8_t *bits = malloc((size_t)n);
  /* descriptor check (ip1_arch.md 8.2) */
  if (ncw == 0 || ncw > 65535u || itm == 0 || itm > 63u || et == 3 || fmt == 3) e |= DEC_E_BAD_DESC;
  if (!(e & DEC_E_BAD_DESC)) {
    if ((uint64_t)in + (uint64_t)nbin * ncw > 0x100000000ull) e |= DEC_E_BAD_DESC;
    if (oen && (uint64_t)out + (uint64_t)oso * ncw > 0x100000000ull) e |= DEC_E_BAD_DESC;
    if (sen && (uint64_t)st + 8ull * ncw > 0x100000000ull) e |= DEC_E_BAD_DESC;
  }
  if ((in & 7u) || (oen && (out & 7u)) || (sen && (st & 7u))) e |= DEC_E_MISALIGN;
  memset(&R[0x60 / 4], 0, 8 * 4);
  if (e) {
    R[R_ERR / 4] |= e;
    D.cyc = 2;
    D.done = 1;
    free(llr);
    free(bits);
    return;
  }
  D.cyc = 28;
  for (kk = 0; kk < ncw; kk++) {
    const uint8_t *p = hc_ddr(in + (uint32_t)nbin * kk, (size_t)nbin);
    int j, sat = 0, ok, nu;
    dfix_t *d;
    uint32_t w0, w1, h;
    if (!p) {
      R[R_ERR / 4] |= DEC_E_RD_RESP;
      memset(llr, 0, (size_t)n);
    } else {
      for (j = 0; j < n; j++) {
        if (fmt == 0) llr[j] = (int8_t)sat_llr((int8_t)p[j], &sat);
        else if (fmt == 1) llr[j] = D.lut[(p[8 * (j / 16) + (j % 16) / 2] >> (4 * (j & 1))) & 15u];
        else {
          uint64_t v = 0;
          int b;
          for (b = 0; b < 8; b++) v |= (uint64_t)p[8 * (j / 10) + b] << (8 * b);
          llr[j] = D.lut[(v >> (6 * (j % 10))) & 63u];
        }
      }
    }
    if (sat) R[R_ERR / 4] |= DEC_E_LLR_RANGE;
    d = mdec((int)itm, et);
    ok = dfix_decode(d, llr);
    nu = code_syndrome(&C, d->hard);
    h = d->hard_changes > 0xFFFFFF ? 0xFFFFFFu : (uint32_t)d->hard_changes;
    w0 = ((uint32_t)d->iters_used & 63u) | ((uint32_t)ok << 6) | ((uint32_t)sat << 7) | (((uint32_t)nu & 0x7FFu) << 16);
    w1 = h;
    if (oen) {
      uint8_t *o = hc_ddr(out + (uint32_t)oso * kk, (size_t)obo);
      memcpy(bits, d->hard, (size_t)n);
      if (o) pack(bits, oi ? k : n, o);
      else R[R_ERR / 4] |= DEC_E_WR_RESP;
    }
    if (sen) {
      uint8_t *o = hc_ddr(st + 8u * kk, 8);
      if (o) {
        for (j = 0; j < 4; j++) o[j] = (uint8_t)(w0 >> (8 * j)), o[4 + j] = (uint8_t)(w1 >> (8 * j));
      } else
        R[R_ERR / 4] |= DEC_E_WR_RESP;
    }
    R[DEC_LAST_ST0 / 4] = w0;
    R[DEC_LAST_ST1 / 4] = w1;
    R[DEC_SUM_ITERS / 4] += (uint32_t)d->iters_used;
    R[DEC_NFAIL / 4] += !ok;
    if ((uint32_t)d->iters_used > R[DEC_MAX_ITERS / 4]) R[DEC_MAX_ITERS / 4] = (uint32_t)d->iters_used;
    R[DEC_NCW_DONE / 4]++;
    R[DEC_NSUSP / 4] += ok && h >= th;
    R[DEC_SUM_HCHG / 4] = (uint64_t)R[DEC_SUM_HCHG / 4] + h > 0xFFFFFFFFull ? 0xFFFFFFFFu : R[DEC_SUM_HCHG / 4] + h;
    {
      uint64_t a = (uint64_t)nbin / 8u, b = 276u * (uint64_t)d->iters_used + 40u; /* est (ip1_arch.md 6.5, 8.7) */
      D.cyc += a > b ? a : b;
    }
  }
  D.ops++;
  D.done = 1;
  free(llr);
  free(bits);
}

uint32_t ipm_dec_rd(uint32_t off)
{
  if (!d_init) d_reset();
  off &= 0xFFCu;
  switch (off) {
  case R_ID: return DEC_ID;
  case R_CONFIG:
    return 100u | (6u << 8) | (7u << 12) | (8u << 16) | ((uint32_t)lz << 20) | ((uint32_t)lz << 24) | (1u << 28) |
           (1u << 29) | (1u << 30);
  case R_CTRL: return 0;
  case R_STATUS: return (uint32_t)D.busy | ((uint32_t)D.done << 1) | ((D.reg[R_ERR / 4] != 0) << 2);
  case DEC_CYCLES: return (uint32_t)D.cyc;
  case DEC_CYCLES_HI: return (uint32_t)(D.cyc >> 32);
  case DEC_RD_STALL: case DEC_WR_STALL: return 0;
  case DEC_OPS: return D.ops;
  case R_CODE_ID: return (uint32_t)C.mb | ((uint32_t)C.nb << 8) | (12u << 16);
  case R_CODE_HASH: return chash;
  case DEC_FLAGS: return D.reg[off / 4] & 0x7Fu;
  default:
    if (off >= 0x100u && off < 0x200u) return (uint32_t)(int32_t)D.lut[(off - 0x100u) / 4u];
    if (off == R_ERR || (off >= 0x40u && off <= 0x58u) || (off >= 0x60u && off < 0x80u)) return D.reg[off / 4];
    return 0;
  }
}

void ipm_dec_wr(uint32_t off, uint32_t v)
{
  if (!d_init) d_reset();
  off &= 0xFFCu;
  if (off == R_CTRL) {
    if (!(v & 1u)) return;
    if (((v >> 4) & 15u) != 1u) {
      D.reg[R_ERR / 4] |= DEC_E_BAD_OP;
      return;
    }
    D.done = 0;
    D.cyc = 0;
    d_run();
    return;
  }
  if (off == R_ERR) {
    D.reg[R_ERR / 4] &= ~(v & 0xFFu);
    return;
  }
  if (off >= 0x100u && off < 0x200u) {
    int x = (int8_t)(uint8_t)v, bad = 0;
    x = sat_llr(x, &bad);
    if (bad) D.reg[R_ERR / 4] |= DEC_E_LLR_RANGE;
    D.lut[(off - 0x100u) / 4u] = (int8_t)x;
    return;
  }
  if (off >= 0x40u && off <= 0x58u && off != 0x5Cu) D.reg[off / 4] = off == DEC_FLAGS ? (v & 0x7Fu) : v;
}

int ipm_dec_irq(void) { return D.done; }

/* ================================================================ ldpc_enc_top (ip3_arch.md 6) */
static struct {
  uint32_t in, out, ncw, err, ops, ncw_done;
  int done;
  uint64_t cyc;
} E;

uint32_t ipm_enc_rd(uint32_t off)
{
  off &= 0xFFCu;
  switch (off) {
  case R_ID: return ENC_ID;
  case R_CONFIG: return 100u | ((uint32_t)lz << 20);
  case R_STATUS: return ((uint32_t)E.done << 1) | ((E.err != 0) << 2);
  case R_ERR: return E.err;
  case ENC_CYCLES: return (uint32_t)E.cyc;
  case ENC_CYCLES_HI: return (uint32_t)(E.cyc >> 32);
  case ENC_OPS: return E.ops;
  case R_CODE_ID: return (uint32_t)C.mb | ((uint32_t)C.nb << 8);
  case R_CODE_HASH: return chash;
  case ENC_IN_ADDR: return E.in;
  case ENC_OUT_ADDR: return E.out;
  case ENC_NCW: return E.ncw;
  case ENC_NCW_DONE: return E.ncw_done;
  default: return 0;
  }
}

void ipm_enc_wr(uint32_t off, uint32_t v)
{
  off &= 0xFFCu;
  if (off == ENC_IN_ADDR) E.in = v;
  else if (off == ENC_OUT_ADDR) E.out = v;
  else if (off == ENC_NCW) E.ncw = v;
  else if (off == R_ERR) E.err &= ~(v & 0x3Fu);
  else if (off == R_CTRL && (v & 1u)) {
    uint32_t kk;
    uint8_t *u = malloc((size_t)k), *cw = malloc((size_t)n);
    if (((v >> 4) & 15u) != 1u) {
      E.err |= DEC_E_BAD_OP;
      free(u), free(cw);
      return;
    }
    E.done = 0;
    E.ncw_done = 0;
    if (E.ncw == 0 || E.ncw > 65535u || (uint64_t)E.in + (uint64_t)kb * E.ncw > 0x100000000ull ||
        (uint64_t)E.out + (uint64_t)os * E.ncw > 0x100000000ull)
      E.err |= DEC_E_BAD_DESC;
    if ((E.in | E.out) & 7u) E.err |= DEC_E_MISALIGN;
    if (E.err & (DEC_E_BAD_DESC | DEC_E_MISALIGN)) {
      E.cyc = 2;
      E.done = 1;
      free(u), free(cw);
      return;
    }
    E.cyc = 28;
    for (kk = 0; kk < E.ncw; kk++) {
      const uint8_t *p = hc_ddr(E.in + (uint32_t)kb * kk, (size_t)kb);
      uint8_t *o = hc_ddr(E.out + (uint32_t)os * kk, (size_t)ob);
      int j;
      if (!p || !o) {
        E.err |= p ? DEC_E_WR_RESP : DEC_E_RD_RESP;
        continue;
      }
      for (j = 0; j < k; j++) u[j] = (uint8_t)((p[j >> 3] >> (j & 7)) & 1u);
      enc_qc(&C, u, cw);
      pack(cw, n, o);
      E.ncw_done++;
      E.cyc += (uint64_t)(kb / 8 + 18); /* est: about one information beat per cycle */
    }
    E.ops++;
    E.done = 1;
    free(u), free(cw);
  }
}

int ipm_enc_irq(void) { return E.done; }

/* ================================================================ fer_top (fer_arch.md 3, 10) */
static struct {
  uint32_t T[8][64];
  int8_t lut[64];
  uint32_t seed_lo, seed_hi, f0_lo, f0_hi, nfr, max_fe, itm, flags, chcfg, sof;
  uint32_t err, runs;
  int busy, done, stop;
  uint64_t frames, fe, fe_info, undet, ok, be, iters, itmax_ok, cyc, next;
  /* latched at start */
  uint64_t seed, f0;
  uint32_t l_nfr, l_mfe;
  int l_it, l_et, l_zero;
  uint32_t sh_be, sh_it, sh_cyc;
  int step, fault_be;
  uint8_t *u, *cw;
  int8_t *llr;
} Fm;

static void f_frame(void)
{
  rng_t r;
  int i, ok, nerr = 0, nei = 0, npt = (int)(Fm.chcfg & 63u), obits = (int)((Fm.chcfg >> 8) & 3u);
  dfix_t *d;
  rng_seed(&r, Fm.seed, Fm.f0 + Fm.next);
  Fm.next++;
  if (!Fm.l_zero) {
    for (i = 0; i < k; i += 32) {
      uint32_t w = rng_next(&r);
      int j;
      for (j = 0; j < 32 && i + j < k; j++) Fm.u[i + j] = (uint8_t)((w >> j) & 1u);
    }
  } else
    memset(Fm.u, 0, (size_t)k);
  enc_qc(&C, Fm.u, Fm.cw);
  for (i = 0; i < n; i++) { /* ip5_arch.md 2, 3.2: r1, u per cell; state from SOF; q = count(u >= T) */
    uint32_t r1 = rng_next(&r), uu = rng_next(&r);
    int idx = obits == 0 ? 0 : obits == 1 ? (int)(r1 >> 31) : (int)(r1 >> 30);
    int s = (int)((Fm.sof >> (3 * (4 * Fm.cw[i] + idx))) & 7u), j, q = 0;
    for (j = 0; j < npt; j++) q += uu >= Fm.T[s][j];
    Fm.llr[i] = Fm.lut[q];
  }
  d = mdec(Fm.l_it, Fm.l_et);
  ok = dfix_decode(d, Fm.llr);
  for (i = 0; i < n; i++)
    if (d->hard[i] != Fm.cw[i]) {
      nerr++;
      if (i < k) nei++;
    }
  Fm.frames++;
  if (nerr) {
    Fm.fe++;
    if (ok) Fm.undet++;
  }
  if (nei) Fm.fe_info++;
  Fm.be += (uint64_t)nei;
  if (ok) Fm.ok++;
  Fm.iters += (uint64_t)d->iters_used;
  if (ok && (uint64_t)d->iters_used > Fm.itmax_ok) Fm.itmax_ok = (uint64_t)d->iters_used;
  { /* est: max(IP5 / llr_gen 922 for m128 = N / 10, decoder 276 it + 40) */
    uint64_t a = (uint64_t)n / 10u, b = 276u * (uint64_t)d->iters_used + 40u;
    Fm.cyc += a > b ? a : b;
  }
}

static void f_step(void)
{
  int s;
  if (!Fm.busy) return;
  for (s = 0; s < Fm.step && Fm.busy; s++) {
    if (Fm.stop || Fm.frames >= Fm.l_nfr || (Fm.l_mfe && Fm.fe >= Fm.l_mfe)) {
      Fm.busy = 0;
      Fm.done = 1;
      Fm.runs++;
      if (Fm.fault_be) Fm.be++;
      return;
    }
    f_frame();
  }
}

static void f_init_once(void)
{
  static int once;
  const char *fs = getenv("SYS_FAULT"), *st = getenv("SYS_FERSTEP");
  if (once) return;
  once = 1;
  Fm.itm = 20;
  Fm.flags = 1;
  Fm.u = malloc((size_t)k);
  Fm.cw = malloc((size_t)n);
  Fm.llr = malloc((size_t)n);
  Fm.step = st ? atoi(st) : 3;
  if (Fm.step < 1) Fm.step = 1;
  Fm.fault_be = fs && !strcmp(fs, "fer_be");
}

uint32_t ipm_fer_rd(uint32_t off)
{
  f_init_once();
  f_step();
  off &= 0xFFCu;
  switch (off) {
  case R_ID: return FER_ID;
  case R_CONFIG: return 100u | (6u << 8) | (10u << 12) | ((uint32_t)lz << 20);
  case R_STATUS: return (uint32_t)Fm.busy | ((uint32_t)Fm.done << 1) | ((Fm.err != 0) << 2);
  case R_ERR: return Fm.err;
  case FER_RUNS: return Fm.runs;
  case R_CODE_ID: return (uint32_t)C.mb | ((uint32_t)C.nb << 8);
  case R_CODE_HASH: return chash;
  case FER_SEED_LO: return Fm.seed_lo;
  case FER_SEED_HI: return Fm.seed_hi;
  case FER_F0_LO: return Fm.f0_lo;
  case FER_F0_HI: return Fm.f0_hi;
  case FER_NFR: return Fm.nfr;
  case FER_MAX_FE: return Fm.max_fe;
  case FER_ITER_MAX: return Fm.itm;
  case FER_FLAGS: return Fm.flags;
  case FER_CH_CFG: return Fm.chcfg;
  case FER_SOF: return Fm.sof;
  case FER_FRAMES: return (uint32_t)Fm.frames;
  case FER_FE: return (uint32_t)Fm.fe;
  case FER_FE_INFO: return (uint32_t)Fm.fe_info;
  case FER_UNDET: return (uint32_t)Fm.undet;
  case FER_OK: return (uint32_t)Fm.ok;
  case FER_ITMAX_OK: return (uint32_t)Fm.itmax_ok & 63u;
  case FER_RANGE: return 0;
  case FER_BE_LO: Fm.sh_be = (uint32_t)(Fm.be >> 32); return (uint32_t)Fm.be;
  case FER_BE_HI: return Fm.sh_be;
  case FER_ITERS_LO: Fm.sh_it = (uint32_t)(Fm.iters >> 32); return (uint32_t)Fm.iters;
  case FER_ITERS_HI: return Fm.sh_it;
  case FER_CYC_LO: Fm.sh_cyc = (uint32_t)(Fm.cyc >> 32); return (uint32_t)Fm.cyc;
  case FER_CYC_HI: return Fm.sh_cyc;
  default:
    if (off >= 0x100u && off < 0x200u) return (uint32_t)(int32_t)Fm.lut[(off - 0x100u) / 4u];
    return 0;
  }
}

void ipm_fer_wr(uint32_t off, uint32_t v)
{
  f_init_once();
  f_step();
  off &= 0xFFCu;
  if (off == R_CTRL) {
    if (Fm.busy) {
      if (v & 1u) Fm.err |= FER_E_START_BUSY;
      if (v & 2u) Fm.stop = 1;
      return;
    }
    Fm.done = 0; /* any CTRL write while idle clears done_sticky (fer_arch.md 10.2) */
    if (!(v & 1u)) return;
    if (Fm.itm < 1u || Fm.itm > 63u || (Fm.flags & 3u) == 3u) {
      Fm.err |= FER_E_BAD_CFG;
      return;
    }
    Fm.busy = 1;
    Fm.stop = 0;
    Fm.frames = Fm.fe = Fm.fe_info = Fm.undet = Fm.ok = Fm.be = Fm.iters = Fm.itmax_ok = Fm.cyc = Fm.next = 0;
    Fm.seed = ((uint64_t)Fm.seed_hi << 32) | Fm.seed_lo;
    Fm.f0 = ((uint64_t)Fm.f0_hi << 32) | Fm.f0_lo;
    Fm.l_nfr = Fm.nfr;
    Fm.l_mfe = Fm.max_fe;
    Fm.l_it = (int)Fm.itm;
    Fm.l_et = (int)(Fm.flags & 3u);
    Fm.l_zero = (int)((Fm.flags >> 2) & 1u);
    return;
  }
  if (off == R_ERR) {
    Fm.err &= ~(v & 0x3Fu);
    return;
  }
  if (off >= 0x800u) {
    uint32_t s = (off - 0x800u) / 256u, j = ((off - 0x800u) / 4u) & 63u;
    if (Fm.busy) Fm.err |= FER_E_TAB_BUSY;
    else if (j < 63u) Fm.T[s][j] = v;
    return;
  }
  if (off >= 0x100u && off < 0x200u) {
    int x = (int8_t)(uint8_t)v, bad = 0;
    if (Fm.busy) {
      Fm.err |= FER_E_LUT_BUSY;
      return;
    }
    x = sat_llr(x, &bad);
    if (bad) Fm.err |= FER_E_LLR_RANGE;
    Fm.lut[(off - 0x100u) / 4u] = (int8_t)x;
    return;
  }
  if (off >= 0x40u && off <= 0x64u) {
    if (Fm.busy) {
      Fm.err |= FER_E_CFG_BUSY;
      return;
    }
    switch (off) {
    case FER_SEED_LO: Fm.seed_lo = v; break;
    case FER_SEED_HI: Fm.seed_hi = v; break;
    case FER_F0_LO: Fm.f0_lo = v; break;
    case FER_F0_HI: Fm.f0_hi = v; break;
    case FER_NFR: Fm.nfr = v; break;
    case FER_MAX_FE: Fm.max_fe = v; break;
    case FER_ITER_MAX: Fm.itm = v; break;
    case FER_FLAGS: Fm.flags = v & 7u; break;
    case FER_CH_CFG: Fm.chcfg = v & 0x33Fu; break;
    case FER_SOF: Fm.sof = v & 0xFFFFFFu; break;
    default: break;
    }
  }
}

int ipm_fer_irq(void)
{
  f_init_once();
  f_step();
  return Fm.done;
}
