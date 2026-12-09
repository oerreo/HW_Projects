/*
 * Build A system program (docs/spec/system.md 7): workload A (DDR batch) on ldpc_dec_top (IP1 + IP2)
 * and ldpc_enc_top (IP3), with the offload steps of scope.md 7 step 4 chosen by a run-time mask.
 *
 * Frame f of a condition (the frame of model/tools/fer.c): rng_seed(seed ^ (point << 48), f), K/32
 * message words (bit j of the message = bit j % 32 of word j / 32), encoder, one cell sample per
 * codeword bit with the same generator, input of the decoder. Per call of NCW frames:
 *   1. message words (ARM)                       -> mask bit2: information image (IP3 input)
 *   2. encode: enc_qc (ARM) or IP3 call          -> codeword bits (IP3: image read back, unpacked)
 *   3. channel: chan_sample (ARM, always)        -> grid region q per cell
 *   4. decoder input: mask bit1 = 0: llr_map (ARM) -> int8 LLR image (fmt 0);
 *                     mask bit1 = 1: fmt 1 read region (rc->map[q]) 4 bit x 16 per beat, or
 *                                    fmt 2 grid region q 6 bit x 10 per beat; the IP2 table does the LLR
 *   5. decode: IP1 call (mask bit0), or dfix_decode + syndrome on the ARM (mask 0 / 4)
 *   6. check (untimed): the ARM golden of the same frame (enc_qc, chan_sample, llr_map, dfix_decode
 *      with the IP1 format) against the IP outputs: codeword image (IP3), hard image, status record
 *      words, result registers (IP1).
 * Timing (bp_now ticks, lap per part, system.md 8): ARM parts, flush, invalidate, IP call (descriptor
 * writes .. result reads) with the PL part from CYCLES; the check is excluded.
 */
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

int sysa_main(void);

enum { K_MSG, K_ENC, K_CVT, K_CHAN, K_LLR, K_PACK, K_DEC, K_SYND, K_FLUSH, K_INVAL, K_CENC, K_CDEC, K_LUT,
       K_CHK, NK };
static const char *const KN[NK] = {"msg", "enc", "cvt", "chan", "llr", "pack", "dec", "synd", "flush",
                                   "inval", "call_enc", "call_dec", "lut", "chk"};

#define NCW_MAX 64
#define LMAX 16

typedef struct {
  code_t c;
  int n, k, kw, ob, os_enc, is_enc;
  ipdev_t dec, enc;
  int have_dec, have_enc;
  /* settings */
  long conds[LMAX], masks[LMAX], fmts[LMAX], ncws[LMAX], iters[LMAX], ets[LMAX];
  int nconds, nmasks, nfmts, nncw, niters, nets;
  long nf, f0, wait, outinfo, hchg_th, verbose;
  /* ARM work arrays */
  uint8_t *u, *q, *cwb, *tmp;
  int8_t *llr;
  rng_t rng[NCW_MAX];
  uint32_t ast0[NCW_MAX], ast1[NCW_MAX];
  uint8_t *ahard;
  /* golden cache (per frame offset of the condition) */
  int gcond;
  int *g_it, *g_et;            /* iters, et of the cached decode (-1 = none) */
  uint8_t *g_cwv;              /* cw cached */
  uint8_t *g_cw, *g_hard;      /* packed, ob bytes per frame */
  uint32_t *g_st0, *g_st1;
  /* time */
  uint64_t t[NK], tl, pl_enc, pl_dec, cyc_enc, cyc_dec, rds_dec, wrs_dec, rds_enc, wrs_enc;
  long calls_enc, calls_dec, polls, r_fail, r_fe;
  uint32_t ops_dec, ops_enc;
} xa_t;

static xa_t X;

static void lap(int k)
{
  uint64_t t = bp_now();
  X.t[k] += t - X.tl;
  X.tl = t;
}

static uint32_t rd32le(const uint8_t *p)
{
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static int r8(int v) { return (v + 7) & ~7; }

/* input image bytes per codeword (ip2_arch.md 2): fmt 0 N, 1 8 ceil(N/16), 2 8 ceil(N/10) */
static int nb_fmt(int fmt, int n)
{
  return fmt == 0 ? n : fmt == 1 ? 8 * ((n + 15) / 16) : 8 * ((n + 9) / 10);
}

static int popc8(uint8_t v)
{
  int c = 0;
  while (v) {
    c += v & 1u;
    v >>= 1;
  }
  return c;
}

static long bitdiff(const uint8_t *a, const uint8_t *b, int nbytes)
{
  long d = 0;
  int i;
  for (i = 0; i < nbytes; i++) d += popc8((uint8_t)(a[i] ^ b[i]));
  return d;
}

/* ---------------------------------------------------------------- hardware */
static int hw_check(ipdev_t *d, int is_dec)
{
  const code_t *c = &X.c;
  int bad = 0, lz = 0;
  while ((1 << lz) < c->Z) lz++;
  o_key("HW");
  o_s("ip", d->name);
  o_x("base", d->base);
  o_x("id", d->id);
  o_x("config", d->config);
  o_x("code_id", d->code_id);
  o_x("code_hash", d->code_hash);
  o_x("want_hash", sc_code_hash(c));
  o_u("fclk_mhz", d->fclk_mhz);
  if ((d->code_id & 0xFFFFu) != ((uint32_t)c->mb | ((uint32_t)c->nb << 8))) bad |= 1;
  if (d->code_hash != sc_code_hash(c)) bad |= 2;
  if (is_dec) {
    uint32_t g = d->config;
    if (DEC_CFG_WCH(g) != 6u || DEC_CFG_WM(g) != 7u || DEC_CFG_WA(g) != 8u || DEC_CFG_LZ(g) != (uint32_t)lz ||
        !DEC_CFG_AUPD(g) || !DEC_CFG_ETA(g) || !DEC_CFG_FMT12(g) || ((d->code_id >> 16) & 31u) != 12u)
      bad |= 4;
  } else if (((d->config >> 20) & 15u) != (uint32_t)lz)
    bad |= 4;
  if (d->fclk_mhz == 0) bad |= 8;
  o_s("status", bad ? "mismatch" : "ok");
  o_x("bad", (uint32_t)bad);
  o_end();
  if (bad) ss_error(is_dec ? "hw_dec" : "hw_enc", bad);
  return bad;
}

/* ---------------------------------------------------------------- golden of frame f (untimed) */
static void golden(const sd_cond_t *cd, int ci, long f, int it, int et)
{
  long i = f - X.f0;
  dfix_t *d;
  rng_t r;
  int w, j, nunsat;
  if (X.gcond != ci) {
    for (j = 0; j < X.nf; j++) X.g_it[j] = -1, X.g_cwv[j] = 0;
    X.gcond = ci;
  }
  if (X.g_cwv[i] && X.g_it[i] == it && X.g_et[i] == et) return;
  rng_seed(&r, cd->seed ^ ((uint64_t)cd->point << 48), (uint64_t)f);
  for (w = 0; w < X.kw; w++) {
    uint32_t v = rng_next(&r);
    for (j = 0; j < 32 && 32 * w + j < X.k; j++) X.u[32 * w + j] = (uint8_t)((v >> j) & 1u);
  }
  enc_qc(&X.c, X.u, X.tmp);
  sc_pack(X.tmp, X.n, X.g_cw + (size_t)i * (size_t)X.ob);
  X.g_cwv[i] = 1;
  chan_sample(cd->g, X.tmp, X.n, &r, X.q);
  llr_map(cd->L, X.q, X.n, X.llr);
  d = sc_golden(&X.c, it, et);
  if (!d) {
    ss_error("golden_slots", it);
    return;
  }
  dfix_decode(d, X.llr);
  nunsat = code_syndrome(&X.c, d->hard);
  sc_pack(d->hard, X.n, X.g_hard + (size_t)i * (size_t)X.ob);
  sc_status(d, nunsat, &X.g_st0[i], &X.g_st1[i]);
  X.g_it[i] = it;
  X.g_et[i] = et;
}

/* ---------------------------------------------------------------- decoder input images */
static void pack_fmt1(const rdcfg_t *rc, const uint8_t *q, int n, uint8_t *img)
{
  int j;
  memset(img, 0, (size_t)nb_fmt(1, n));
  for (j = 0; j < n; j++) {
    uint8_t r = (uint8_t)(rc->map[q[j]] & 15u);
    img[8 * (j / 16) + (j % 16) / 2] |= (uint8_t)(r << (4 * (j & 1)));
  }
}

static void pack_fmt2(const uint8_t *q, int n, uint8_t *img)
{
  int b, l, nbeat = (n + 9) / 10;
  for (b = 0; b < nbeat; b++) {
    uint64_t v = 0;
    for (l = 0; l < 10 && 10 * b + l < n; l++) v |= (uint64_t)(q[10 * b + l] & 63u) << (6 * l);
    for (l = 0; l < 8; l++) img[8 * b + l] = (uint8_t)(v >> (8 * l));
  }
}

/* ---------------------------------------------------------------- one call of ncw frames */
typedef struct {
  uint8_t *ein, *eout, *din, *dout, *dst;
  int fmt, mask, nbin, osd, obcmp;
} bufs_t;

static uint64_t lim_dec(int ncw, int it) { return (uint64_t)(ncw + 2) * (uint64_t)(it * 300 + X.n / 4 + 400) * 4u + 20000u; }
static uint64_t lim_enc(int ncw) { return (uint64_t)(ncw + 2) * (uint64_t)(X.n / 8 + 400) * 4u + 20000u; }

static int call(const sd_cond_t *cd, int ci, const bufs_t *b, long f1, int ncw, int it, int et, int wmode)
{
  const int n = X.n, ob = X.ob;
  const int ip1 = b->mask & 1, ip2 = (b->mask >> 1) & 1, ip3 = (b->mask >> 2) & 1;
  int j, w, fail = 0;
  dec_res_t dr;
  enc_res_t er;
  ipwait_t wt;
  dfix_t *da = 0;
  memset(&dr, 0, sizeof dr);
  memset(&er, 0, sizeof er);
  (void)ip2;
  X.tl = bp_now();
  /* 1-2. message, encoder */
  for (j = 0; j < ncw; j++) {
    rng_t *r = &X.rng[j];
    uint8_t *cw = X.cwb + (size_t)j * (size_t)n;
    rng_seed(r, cd->seed ^ ((uint64_t)cd->point << 48), (uint64_t)(f1 + j));
    if (ip3) {
      uint8_t *p = b->ein + (size_t)j * (size_t)X.is_enc;
      for (w = 0; w < X.kw; w++) {
        uint32_t v = rng_next(r);
        p[4 * w] = (uint8_t)v;
        p[4 * w + 1] = (uint8_t)(v >> 8);
        p[4 * w + 2] = (uint8_t)(v >> 16);
        p[4 * w + 3] = (uint8_t)(v >> 24);
      }
      lap(K_MSG);
    } else {
      for (w = 0; w < X.kw; w++) {
        uint32_t v = rng_next(r);
        int i;
        for (i = 0; i < 32 && 32 * w + i < X.k; i++) X.u[32 * w + i] = (uint8_t)((v >> i) & 1u);
      }
      lap(K_MSG);
      enc_qc(&X.c, X.u, cw);
      lap(K_ENC);
    }
  }
  if (ip3) {
    hal_flush(b->ein, (size_t)X.is_enc * (size_t)ncw);
    lap(K_FLUSH);
    enc_go(&X.enc, hal_pa(b->ein), hal_pa(b->eout), (uint32_t)ncw);
    ip_wait(&X.enc, wmode, lim_enc(ncw), &wt);
    enc_result(&X.enc, &er);
    lap(K_CENC);
    X.polls += wt.polls;
    hal_inval(b->eout, (size_t)X.os_enc * (size_t)ncw);
    lap(K_INVAL);
    for (j = 0; j < ncw; j++) sc_unpack(b->eout + (size_t)j * (size_t)X.os_enc, n, X.cwb + (size_t)j * (size_t)n);
    lap(K_CVT);
    X.calls_enc++;
    X.cyc_enc += er.cycles;
    X.pl_enc += sc_pl_ticks(er.cycles, X.enc.fclk_mhz);
    X.rds_enc += er.rd_stall;
    X.wrs_enc += er.wr_stall;
    if (X.verbose) {
      o_key("CALL");
      o_s("c", cd->name);
      o_u("m", (uint64_t)b->mask);
      o_s("ip", "enc");
      o_u("f", (uint64_t)f1);
      o_u("ncw", (uint64_t)ncw);
      o_u("cycles", er.cycles);
      o_u("rd_stall", er.rd_stall);
      o_u("wr_stall", er.wr_stall);
      o_s("wait", wmode ? "irq" : "poll");
      o_u("polls", (uint64_t)wt.polls);
      o_x("status", er.status);
      o_x("err", er.err);
      o_end();
    }
    if (wmode == 1) ss_check(wt.irq_seen, "enc_irq_seen", wt.irq_seen, 1);
    if (wt.timeout) {
      ss_error("enc_timeout", (long)wt.status);
      ip_forget(&X.enc);
      return -1;
    }
  }
  /* 3-5. channel, decoder input, decoder */
  if (!ip1) da = sc_golden(&X.c, it, et);
  for (j = 0; j < ncw; j++) {
    const uint8_t *cw = X.cwb + (size_t)j * (size_t)n;
    chan_sample(cd->g, cw, n, &X.rng[j], X.q);
    lap(K_CHAN);
    if (ip1) {
      uint8_t *img = b->din + (size_t)j * (size_t)b->nbin;
      if (b->fmt == 0) {
        llr_map(cd->L, X.q, n, (int8_t *)img);
        lap(K_LLR);
      } else {
        if (b->fmt == 1) pack_fmt1(cd->rc, X.q, n, img);
        else pack_fmt2(X.q, n, img);
        lap(K_PACK);
      }
    } else {
      int nunsat;
      llr_map(cd->L, X.q, n, X.llr);
      lap(K_LLR);
      if (!da) {
        ss_error("golden_slots", it);
        return -1;
      }
      dfix_decode(da, X.llr);
      lap(K_DEC);
      nunsat = code_syndrome(&X.c, da->hard);
      lap(K_SYND);
      sc_pack(da->hard, n, X.ahard + (size_t)j * (size_t)ob);
      sc_status(da, nunsat, &X.ast0[j], &X.ast1[j]);
      lap(K_DEC);
    }
  }
  if (ip1) {
    dec_desc_t ds;
    hal_flush(b->din, (size_t)b->nbin * (size_t)ncw);
    lap(K_FLUSH);
    ds.in_pa = hal_pa(b->din);
    ds.out_pa = hal_pa(b->dout);
    ds.stat_pa = hal_pa(b->dst);
    ds.ncw = (uint32_t)ncw;
    ds.iter_max = (uint32_t)it;
    ds.flags = DEC_F_ET(et) | DEC_F_OUT_EN | DEC_F_STAT_EN | (X.outinfo ? DEC_F_OUT_INFO : 0u) | DEC_F_FMT(b->fmt);
    ds.hchg_th = (uint32_t)X.hchg_th;
    dec_go(&X.dec, &ds);
    ip_wait(&X.dec, wmode, lim_dec(ncw, it), &wt);
    dec_result(&X.dec, &dr);
    lap(K_CDEC);
    X.polls += wt.polls;
    hal_inval(b->dout, (size_t)b->osd * (size_t)ncw);
    hal_inval(b->dst, 8u * (size_t)ncw);
    lap(K_INVAL);
    X.calls_dec++;
    X.cyc_dec += dr.cycles;
    X.pl_dec += sc_pl_ticks(dr.cycles, X.dec.fclk_mhz);
    X.rds_dec += dr.rd_stall;
    X.wrs_dec += dr.wr_stall;
    if (X.verbose) {
      o_key("CALL");
      o_s("c", cd->name);
      o_u("m", (uint64_t)b->mask);
      o_s("ip", "dec");
      o_u("fmt", (uint64_t)b->fmt);
      o_u("f", (uint64_t)f1);
      o_u("ncw", (uint64_t)ncw);
      o_u("it", (uint64_t)it);
      o_u("et", (uint64_t)et);
      o_u("cycles", dr.cycles);
      o_u("rd_stall", dr.rd_stall);
      o_u("wr_stall", dr.wr_stall);
      o_u("sum_iters", dr.sum_iters);
      o_u("nfail", dr.nfail);
      o_s("wait", wmode ? "irq" : "poll");
      o_u("polls", (uint64_t)wt.polls);
      o_u("irq", (uint64_t)wt.irq_seen);
      o_x("status", dr.status);
      o_x("err", dr.err);
      o_end();
    }
    if (wmode == 1) ss_check(wt.irq_seen, "dec_irq_seen", wt.irq_seen, 1);
    if (wt.timeout) {
      ss_error("dec_timeout", (long)wt.status);
      ip_forget(&X.dec);
      return -1;
    }
  }
  /* 6. check against the golden (untimed) */
  {
    uint32_t s_it = 0, nfail = 0, mx = 0, nsusp = 0, shc = 0;
    for (j = 0; j < ncw; j++) {
      long i = f1 + j - X.f0;
      golden(cd, ci, f1 + j, it, et);
      if (ip3) {
        const uint8_t *p = b->eout + (size_t)j * (size_t)X.os_enc;
        int eq = memcmp(p, X.g_cw + (size_t)i * (size_t)ob, (size_t)ob) == 0;
        ss_check(eq, "enc_cw", f1 + j, eq ? 0 : bitdiff(p, X.g_cw + (size_t)i * (size_t)ob, ob));
        fail |= !eq;
      }
      if (ip1) {
        const uint8_t *h = b->dout + (size_t)j * (size_t)b->osd;
        uint32_t w0 = rd32le(b->dst + 8 * j), w1 = rd32le(b->dst + 8 * j + 4);
        int eq = memcmp(h, X.g_hard + (size_t)i * (size_t)ob, (size_t)b->obcmp) == 0;
        ss_check(eq, "dec_hard", f1 + j, eq ? 0 : bitdiff(h, X.g_hard + (size_t)i * (size_t)ob, b->obcmp));
        ss_check(w0 == X.g_st0[i], "dec_st0", (long)w0, (long)X.g_st0[i]);
        ss_check(w1 == X.g_st1[i], "dec_st1", (long)w1, (long)X.g_st1[i]);
        fail |= !eq || w0 != X.g_st0[i] || w1 != X.g_st1[i];
      } else {
        int eq = memcmp(X.ahard + (size_t)j * (size_t)ob, X.g_hard + (size_t)i * (size_t)ob, (size_t)ob) == 0;
        ss_check(eq, "arm_hard", f1 + j, 0);
        ss_check(X.ast0[j] == X.g_st0[i] && X.ast1[j] == X.g_st1[i], "arm_status", (long)X.ast0[j], (long)X.g_st0[i]);
      }
      s_it += ST0_ITERS(X.g_st0[i]);
      nfail += !ST0_OK(X.g_st0[i]);
      if (ST0_ITERS(X.g_st0[i]) > mx) mx = ST0_ITERS(X.g_st0[i]);
      nsusp += ST0_OK(X.g_st0[i]) && X.g_st1[i] >= (uint32_t)X.hchg_th;
      shc = (uint64_t)shc + X.g_st1[i] > 0xFFFFFFFFu ? 0xFFFFFFFFu : shc + X.g_st1[i];
      X.r_fail += !ST0_OK(X.g_st0[i]);
      X.r_fe += memcmp(X.g_hard + (size_t)i * (size_t)ob, X.g_cw + (size_t)i * (size_t)ob, (size_t)ob) != 0;
      SS.cw++;
    }
    if (ip3) {
      ss_check(er.status == ST_DONE, "enc_status", (long)er.status, ST_DONE);
      ss_check(er.err == 0, "enc_err", (long)er.err, 0);
      ss_check(er.ncw_done == (uint32_t)ncw, "enc_ncw_done", (long)er.ncw_done, ncw);
      ss_check(er.ops == X.ops_enc + 1u, "enc_ops", (long)er.ops, (long)X.ops_enc + 1);
      ss_check(er.cycles > 0 && er.rd_stall <= er.cycles && er.wr_stall <= er.cycles, "enc_cycles", (long)er.cycles, 0);
      X.ops_enc = er.ops;
      SS.calls++;
    }
    if (ip1) {
      long l = ncw - 1;
      ss_check(dr.status == ST_DONE, "dec_status", (long)dr.status, ST_DONE);
      ss_check(dr.err == 0, "dec_err", (long)dr.err, 0);
      ss_check(dr.ncw_done == (uint32_t)ncw, "dec_ncw_done", (long)dr.ncw_done, ncw);
      ss_check(dr.ops == X.ops_dec + 1u, "dec_ops", (long)dr.ops, (long)X.ops_dec + 1);
      ss_check(dr.sum_iters == s_it, "dec_sum_iters", (long)dr.sum_iters, (long)s_it);
      ss_check(dr.nfail == nfail, "dec_nfail", (long)dr.nfail, (long)nfail);
      ss_check(dr.max_iters == mx, "dec_max_iters", (long)dr.max_iters, (long)mx);
      ss_check(dr.nsusp == nsusp, "dec_nsusp", (long)dr.nsusp, (long)nsusp);
      ss_check(dr.sum_hchg == shc, "dec_sum_hchg", (long)dr.sum_hchg, (long)shc);
      ss_check(dr.last_st0 == X.g_st0[f1 + l - X.f0], "dec_last_st0", (long)dr.last_st0, (long)X.g_st0[f1 + l - X.f0]);
      ss_check(dr.last_st1 == X.g_st1[f1 + l - X.f0], "dec_last_st1", (long)dr.last_st1, (long)X.g_st1[f1 + l - X.f0]);
      ss_check(dr.cycles > 0 && dr.rd_stall <= dr.cycles && dr.wr_stall <= dr.cycles, "dec_cycles", (long)dr.cycles, 0);
      X.ops_dec = dr.ops;
      SS.calls++;
    }
    if (fail && SS.mis_print++ < 40) {
      o_key("MISCALL");
      o_s("c", cd->name);
      o_u("m", (uint64_t)b->mask);
      o_u("fmt", (uint64_t)b->fmt);
      o_u("f", (uint64_t)f1);
      o_u("ncw", (uint64_t)ncw);
      o_end();
    }
    lap(K_CHK);
  }
  return 0;
}

/* ---------------------------------------------------------------- one run (condition, mask, fmt) */
static void run(const sd_cond_t *cd, int ci, int mask, int fmt)
{
  const int n = X.n;
  int ncw_max = 1, i, ncall = 0, k;
  long f;
  bufs_t b;
  uint64_t t0, arm, total;
  for (i = 0; i < X.nncw; i++)
    if (X.ncws[i] > ncw_max) ncw_max = (int)X.ncws[i];
  memset(X.t, 0, sizeof X.t);
  X.pl_enc = X.pl_dec = X.cyc_enc = X.cyc_dec = X.rds_dec = X.wrs_dec = X.rds_enc = X.wrs_enc = 0;
  X.calls_enc = X.calls_dec = X.polls = X.r_fail = X.r_fe = 0;
  hal_dma_reset();
  memset(&b, 0, sizeof b);
  b.mask = mask;
  b.fmt = fmt;
  b.nbin = nb_fmt(fmt, n);
  b.osd = r8(X.outinfo ? X.k / 8 : (n + 7) / 8);
  b.obcmp = X.outinfo ? X.k / 8 : X.ob;
  if (mask & 4) {
    b.ein = hal_dma_alloc((size_t)X.is_enc * (size_t)ncw_max);
    b.eout = hal_dma_alloc((size_t)X.os_enc * (size_t)ncw_max);
  }
  if (mask & 1) {
    b.din = hal_dma_alloc((size_t)b.nbin * (size_t)ncw_max);
    b.dout = hal_dma_alloc((size_t)b.osd * (size_t)ncw_max);
    b.dst = hal_dma_alloc(8u * (size_t)ncw_max);
  }
  if (((mask & 4) && (!b.ein || !b.eout)) || ((mask & 1) && (!b.din || !b.dout || !b.dst))) {
    ss_error("dma_alloc", ncw_max);
    return;
  }
  /* IP2 table: fmt 1 lut[r] (read region), fmt 2 full[q] (grid region) */
  X.tl = bp_now();
  if (mask & 2) {
    int bad = fmt == 1 ? dec_lut_load(&X.dec, cd->L->lut, cd->rc->nreg)
                       : dec_lut_load(&X.dec, cd->L->full, cd->g->npt + 1);
    uint32_t e = ip_err_clear(&X.dec);
    lap(K_LUT);
    ss_check(bad == 0, "lut_readback", bad, 0);
    ss_check(e == 0, "lut_err", (long)e, 0);
  }
  t0 = bp_now();
  for (f = X.f0; f < X.f0 + X.nf; f += k, ncall++) {
    int it = (int)X.iters[ncall % X.niters], et = (int)X.ets[ncall % X.nets];
    int wmode = X.wait == 2 ? (ncall & 1) : (int)X.wait;
    k = (int)X.ncws[ncall % X.nncw];
    if (k < 1) k = 1;
    if (k > NCW_MAX) k = NCW_MAX;
    if (f + k > X.f0 + X.nf) k = (int)(X.f0 + X.nf - f);
    if (call(cd, ci, &b, f, k, it, et, wmode)) break;
  }
  total = bp_now() - t0 + X.t[K_LUT];
  total -= X.t[K_CHK];
  arm = X.t[K_MSG] + X.t[K_ENC] + X.t[K_CVT] + X.t[K_CHAN] + X.t[K_LLR] + X.t[K_PACK] + X.t[K_DEC] + X.t[K_SYND];
  o_key("RUN");
  o_s("c", cd->name);
  o_u("m", (uint64_t)mask);
  o_u("fmt", (uint64_t)fmt);
  o_u("frames", (uint64_t)X.nf);
  o_u("calls_enc", (uint64_t)X.calls_enc);
  o_u("calls_dec", (uint64_t)X.calls_dec);
  o_u("ticks", total);
  o_q3("us_frame", total * 1000000u, bp_tps() * (uint64_t)(X.nf ? X.nf : 1));
  o_end();
  o_key("TSPLIT");
  o_s("c", cd->name);
  o_u("m", (uint64_t)mask);
  o_u("fmt", (uint64_t)fmt);
  for (i = 0; i < NK; i++) o_u(KN[i], X.t[i]);
  o_u("pl_enc", X.pl_enc);
  o_u("pl_dec", X.pl_dec);
  o_end();
  o_key("SPLIT");
  o_s("c", cd->name);
  o_u("m", (uint64_t)mask);
  o_u("fmt", (uint64_t)fmt);
  o_u("arm", arm);
  o_u("pl", X.pl_enc + X.pl_dec);
  o_u("mv", X.t[K_FLUSH] + X.t[K_INVAL]);
  o_i("call", (int64_t)(X.t[K_CENC] + X.t[K_CDEC]) - (int64_t)(X.pl_enc + X.pl_dec));
  o_u("lut", X.t[K_LUT]);
  o_u("total", total);
  o_end();
  if (mask & 5) {
    o_key("IPSTAT");
    o_s("c", cd->name);
    o_u("m", (uint64_t)mask);
    o_u("fmt", (uint64_t)fmt);
    o_u("cyc_enc", X.cyc_enc);
    o_u("rds_enc", X.rds_enc);
    o_u("wrs_enc", X.wrs_enc);
    o_u("cyc_dec", X.cyc_dec);
    o_u("rds_dec", X.rds_dec);
    o_u("wrs_dec", X.wrs_dec);
    o_u("polls", (uint64_t)X.polls);
    o_end();
  }
}

/* ---------------------------------------------------------------- main */
int sysa_main(void)
{
  int i, ci, mi, fi, bad = 0;
  long mis0;
  memset(&SS, 0, sizeof SS);
  bp_init();
  if (hal_init()) ss_error("hal_init", 0);
  if (sd_init()) ss_error("sd_init", 0);
  o_line_begin("SYSA");
  memset(&X, 0, sizeof X);
  X.gcond = -1;
  if (sc_code_open(&X.c)) goto end;
  X.n = X.c.n;
  X.k = X.c.k;
  X.kw = (X.k + 31) / 32;
  X.ob = (X.n + 7) / 8;
  X.os_enc = r8(X.ob);
  X.is_enc = X.k / 8;
  /* settings */
  X.nconds = sc_list("SA_CONDS", SA_CONDS, X.conds, LMAX);
  X.nmasks = sc_list("SA_MASKS", SA_MASKS, X.masks, LMAX);
  X.nfmts = sc_list("SA_FMTS", SA_FMTS, X.fmts, LMAX);
  X.nncw = sc_list("SA_NCW", SA_NCW, X.ncws, LMAX);
  X.niters = sc_list("SA_ITERS", SA_ITERS, X.iters, LMAX);
  X.nets = sc_list("SA_ET", SA_ET, X.ets, LMAX);
  X.nf = sc_l("SA_NF", SA_NF);
  X.f0 = sc_l("SA_F0", SA_F0);
  X.wait = sc_l("SA_WAIT", SA_WAIT);
  X.outinfo = sc_l("SA_OUTINFO", SA_OUTINFO);
  X.hchg_th = sc_l("SA_HCHG_TH", SA_HCHG_TH);
  X.verbose = sc_l("SA_VERBOSE", SA_VERBOSE);
  o_key("SET");
  o_u("nconds", (uint64_t)X.nconds);
  o_u("nmasks", (uint64_t)X.nmasks);
  o_u("nf", (uint64_t)X.nf);
  o_u("f0", (uint64_t)X.f0);
  o_u("ncw0", (uint64_t)X.ncws[0]);
  o_u("nncw", (uint64_t)X.nncw);
  o_u("it0", (uint64_t)X.iters[0]);
  o_u("et0", (uint64_t)X.ets[0]);
  o_u("wait", (uint64_t)X.wait);
  o_u("outinfo", (uint64_t)X.outinfo);
  o_u("hchg_th", (uint64_t)X.hchg_th);
  o_end();
  if (X.nf < 1 || X.nconds < 1 || X.nmasks < 1 || X.nncw < 1 || X.niters < 1 || X.nets < 1) {
    ss_error("settings", X.nf);
    goto end;
  }
  for (i = 0; i < X.niters; i++)
    if (X.iters[i] < 1 || X.iters[i] > 63) bad++;
  for (i = 0; i < X.nets; i++)
    if (X.ets[i] < 0 || X.ets[i] > 2) bad++;
  if (bad) {
    ss_error("settings_iters_et", bad);
    goto end;
  }
  /* ARM arrays */
  X.u = plat_alloc((size_t)X.k);
  X.q = plat_alloc((size_t)X.n);
  X.tmp = plat_alloc((size_t)X.n);
  X.llr = plat_alloc((size_t)X.n);
  X.cwb = plat_alloc((size_t)X.n * NCW_MAX);
  X.ahard = plat_alloc((size_t)X.ob * NCW_MAX);
  X.g_it = plat_alloc(sizeof(int) * (size_t)X.nf);
  X.g_et = plat_alloc(sizeof(int) * (size_t)X.nf);
  X.g_cwv = plat_alloc((size_t)X.nf);
  X.g_cw = plat_alloc((size_t)X.ob * (size_t)X.nf);
  X.g_hard = plat_alloc((size_t)X.ob * (size_t)X.nf);
  X.g_st0 = plat_alloc(sizeof(uint32_t) * (size_t)X.nf);
  X.g_st1 = plat_alloc(sizeof(uint32_t) * (size_t)X.nf);
  if (!X.u || !X.q || !X.tmp || !X.llr || !X.cwb || !X.ahard || !X.g_it || !X.g_et || !X.g_cwv || !X.g_cw ||
      !X.g_hard || !X.g_st0 || !X.g_st1) {
    ss_error("alloc", X.nf);
    goto end;
  }
  /* hardware */
  for (mi = 0; mi < X.nmasks; mi++) {
    if (X.masks[mi] & 3) X.have_dec = 1;
    if (X.masks[mi] & 4) X.have_enc = 1;
    if ((X.masks[mi] & 2) && !(X.masks[mi] & 1)) {
      ss_error("mask_ip2_without_ip1", X.masks[mi]);
      goto end;
    }
  }
  if (X.have_dec) {
    if (ip_open(&X.dec, "dec", SYS_DEC_BASE, SYS_IRQ_DEC, DEC_ID)) ss_error("dec_id", (long)X.dec.id);
    if (hw_check(&X.dec, 1)) goto end;
    X.ops_dec = ip_rd(&X.dec, DEC_OPS);
    if (ip_err_clear(&X.dec)) ss_error("dec_err_at_start", 0);
    if (hal_irq_setup(SYS_IRQ_DEC)) ss_error("irq_setup_dec", 0);
  }
  if (X.have_enc) {
    if (ip_open(&X.enc, "enc", SYS_ENC_BASE, SYS_IRQ_ENC, ENC_ID)) ss_error("enc_id", (long)X.enc.id);
    if (hw_check(&X.enc, 0)) goto end;
    X.ops_enc = ip_rd(&X.enc, ENC_OPS);
    if (ip_err_clear(&X.enc)) ss_error("enc_err_at_start", 0);
    if (hal_irq_setup(SYS_IRQ_ENC)) ss_error("irq_setup_enc", 0);
  }
  if (SS.errors) goto end;
  /* runs */
  for (i = 0; i < X.nconds; i++) {
    const sd_cond_t *cd = sd_cond((int)X.conds[i]);
    ci = (int)X.conds[i];
    if (!cd) {
      ss_error("cond", ci);
      continue;
    }
    o_key("COND");
    o_u("i", (uint64_t)ci);
    o_s("c", cd->name);
    o_u("levels", (uint64_t)cd->levels);
    o_u("npt", (uint64_t)cd->g->npt);
    o_u("nreg", (uint64_t)cd->rc->nreg);
    o_u("seed", cd->seed);
    o_u("point", (uint64_t)cd->point);
    {
      uint32_t th = nb_tab_hash(cd->g, cd->rc, cd->L);
      o_x("tab_hash", th);
      o_s("tab", !cd->tab_hash ? "unchecked" : th == cd->tab_hash ? "ok" : "corrupt");
      if (cd->tab_hash && th != cd->tab_hash) ss_error("tab_hash", (long)th);
    }
    o_end();
    for (mi = 0; mi < X.nmasks; mi++) {
      int m = (int)X.masks[mi];
      int nf2 = (m & 2) ? X.nfmts : 1;
      for (fi = 0; fi < nf2; fi++) {
        int fmt = (m & 2) ? (int)X.fmts[fi] : 0;
        if ((m & 2) && (fmt < 1 || fmt > 2)) {
          ss_error("fmt", fmt);
          continue;
        }
        if (fmt == 1 && cd->rc->nreg > 16) {
          o_key("SKIP");
          o_s("c", cd->name);
          o_u("m", (uint64_t)m);
          o_u("fmt", 1);
          o_s("why", "nreg>16");
          o_end();
          continue;
        }
        mis0 = SS.mism + SS.errors;
        run(cd, ci, m, fmt);
        o_key("CHECK");
        o_s("c", cd->name);
        o_u("m", (uint64_t)m);
        o_u("fmt", (uint64_t)fmt);
        o_u("cw", (uint64_t)X.nf);
        o_u("dec_fail", (uint64_t)X.r_fail);
        o_u("frame_err", (uint64_t)X.r_fe);
        o_i("bad", SS.mism + SS.errors - mis0);
        o_end();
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
  o_u("cw", (uint64_t)SS.cw);
  o_u("calls", (uint64_t)SS.calls);
  o_u("checks", (uint64_t)SS.checks);
  o_i("mismatches", SS.mism);
  o_i("errors", SS.errors);
  o_s("result", (SS.mism || SS.errors || SS.cw == 0) ? "FAIL" : "PASS");
  o_end();
  o_raw("SYSA END\r\n");
  return (SS.mism || SS.errors || SS.cw == 0) ? 1 : 0;
}
