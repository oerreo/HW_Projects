/*
 * Drivers of ldpc_dec_top, ldpc_enc_top and fer_top (drv.h, docs/spec/system.md 5).
 */
#include "drv.h"
#include "bplat.h"
#include "hal.h"

uint32_t ip_rd(ipdev_t *d, uint32_t off)
{
  d->n_rd++;
  return hal_rd(d->base + off);
}

void ip_wr(ipdev_t *d, uint32_t off, uint32_t v)
{
  d->n_wr++;
  hal_wr(d->base + off, v);
  if (off >= 0x40u && off < 0xC0u) {
    d->sh[(off - 0x40u) / 4u] = v;
    d->sh_ok |= 1u << ((off - 0x40u) / 4u);
  }
}

void ip_wr_desc(ipdev_t *d, uint32_t off, uint32_t v)
{
  uint32_t i = (off - 0x40u) / 4u;
  if (off >= 0x40u && off < 0xC0u && (d->sh_ok >> i & 1u) && d->sh[i] == v) {
    d->n_skip++;
    return;
  }
  ip_wr(d, off, v);
}

void ip_forget(ipdev_t *d) { d->sh_ok = 0; }

int ip_open(ipdev_t *d, const char *name, uint32_t base, int irq, uint32_t want_id)
{
  d->name = name;
  d->base = base;
  d->irq = irq;
  d->sh_ok = 0;
  d->n_rd = d->n_wr = d->n_skip = 0;
  d->id = ip_rd(d, R_ID);
  d->config = ip_rd(d, R_CONFIG);
  d->code_id = ip_rd(d, R_CODE_ID);
  d->code_hash = ip_rd(d, R_CODE_HASH);
  d->fclk_mhz = d->config & 0xFFu;
  return d->id == want_id ? 0 : -1;
}

/* host test only: the C models are much slower than the PL, SYS_WAIT_SCALE multiplies the bound */
static uint64_t wait_scale(void)
{
  const char *s = hal_env("SYS_WAIT_SCALE");
  uint64_t v = 0;
  if (!s) return 1u;
  while (*s >= '0' && *s <= '9') v = v * 10u + (uint64_t)(*s++ - '0');
  return v ? v : 1u;
}

int ip_wait(ipdev_t *d, int mode, uint64_t limit_cyc, ipwait_t *w)
{
  uint64_t mhz = d->fclk_mhz ? d->fclk_mhz : 100u;
  uint64_t t0 = bp_now(), lim = limit_cyc * wait_scale() * bp_tps() / (mhz * 1000000u) + 1u;
  w->polls = 0;
  w->timeout = 0;
  w->irq_seen = 0;
  if (mode == 1) {
    for (;;) {
      w->polls++;
      if (hal_irq_level(d->irq)) {
        w->irq_seen = 1;
        break;
      }
      if (bp_now() - t0 > lim) break;
      hal_pause(32u);
    }
  }
  for (;;) {
    w->status = ip_rd(d, R_STATUS);
    if (mode == 0) w->polls++;
    if (!(w->status & ST_BUSY)) break;
    if (bp_now() - t0 > lim) {
      w->timeout = 1;
      break;
    }
    if (mode == 1) hal_pause(32u);
  }
  return w->timeout;
}

uint32_t ip_err_clear(ipdev_t *d)
{
  uint32_t e = ip_rd(d, R_ERR);
  if (e) ip_wr(d, R_ERR, e);
  return e;
}

/* ---------------------------------------------------------------- ldpc_dec_top */
int dec_lut_load(ipdev_t *d, const int8_t *v, int n)
{
  int i, bad = 0;
  for (i = 0; i < 64; i++) ip_wr(d, DEC_LUT(i), (uint32_t)(uint8_t)(i < n ? v[i] : 0));
  for (i = 0; i < 64; i++) {
    int32_t want = i < n ? v[i] : 0;
    if ((int32_t)ip_rd(d, DEC_LUT(i)) != want) bad++;
  }
  return bad;
}

void dec_go(ipdev_t *d, const dec_desc_t *x)
{
  ip_wr_desc(d, DEC_IN_ADDR, x->in_pa);
  ip_wr_desc(d, DEC_OUT_ADDR, x->out_pa);
  ip_wr_desc(d, DEC_STAT_ADDR, x->stat_pa);
  ip_wr_desc(d, DEC_NCW, x->ncw);
  ip_wr_desc(d, DEC_ITER_MAX, x->iter_max);
  ip_wr_desc(d, DEC_FLAGS, x->flags);
  ip_wr_desc(d, DEC_HCHG_TH, x->hchg_th);
  hal_dsb();
  ip_wr(d, R_CTRL, DEC_CTRL_GO);
}

void dec_result(ipdev_t *d, dec_res_t *r)
{
  uint32_t lo;
  r->status = ip_rd(d, R_STATUS);
  r->err = ip_err_clear(d);
  lo = ip_rd(d, DEC_CYCLES);
  r->cycles = ((uint64_t)ip_rd(d, DEC_CYCLES_HI) << 32) | lo;
  r->rd_stall = ip_rd(d, DEC_RD_STALL);
  r->wr_stall = ip_rd(d, DEC_WR_STALL);
  r->ops = ip_rd(d, DEC_OPS);
  r->last_st0 = ip_rd(d, DEC_LAST_ST0);
  r->last_st1 = ip_rd(d, DEC_LAST_ST1);
  r->sum_iters = ip_rd(d, DEC_SUM_ITERS);
  r->nfail = ip_rd(d, DEC_NFAIL);
  r->max_iters = ip_rd(d, DEC_MAX_ITERS);
  r->ncw_done = ip_rd(d, DEC_NCW_DONE);
  r->nsusp = ip_rd(d, DEC_NSUSP);
  r->sum_hchg = ip_rd(d, DEC_SUM_HCHG);
}

/* ---------------------------------------------------------------- ldpc_enc_top */
void enc_go(ipdev_t *d, uint32_t in_pa, uint32_t out_pa, uint32_t ncw)
{
  ip_wr_desc(d, ENC_IN_ADDR, in_pa);
  ip_wr_desc(d, ENC_OUT_ADDR, out_pa);
  ip_wr_desc(d, ENC_NCW, ncw);
  hal_dsb();
  ip_wr(d, R_CTRL, ENC_CTRL_GO);
}

void enc_result(ipdev_t *d, enc_res_t *r)
{
  uint32_t lo;
  r->status = ip_rd(d, R_STATUS);
  r->err = ip_err_clear(d);
  lo = ip_rd(d, ENC_CYCLES);
  r->cycles = ((uint64_t)ip_rd(d, ENC_CYCLES_HI) << 32) | lo;
  r->rd_stall = ip_rd(d, ENC_RD_STALL);
  r->wr_stall = ip_rd(d, ENC_WR_STALL);
  r->ops = ip_rd(d, ENC_OPS);
  r->ncw_done = ip_rd(d, ENC_NCW_DONE);
}

/* ---------------------------------------------------------------- fer_top */
int fer_load(ipdev_t *d, int npt, int ob, const uint32_t T[8][63], const uint8_t sof[2][4],
             const int8_t *full)
{
  int s, j, b, i, bad = 0;
  uint32_t sv = 0;
  for (s = 0; s < 8; s++)
    for (j = 0; j < npt && j < 63; j++) ip_wr(d, FER_TAB(s, j), T[s][j]);
  ip_wr_desc(d, FER_CH_CFG, ((uint32_t)npt & 63u) | (((uint32_t)ob & 3u) << 8));
  for (b = 0; b < 2; b++)
    for (i = 0; i < 4; i++) sv |= ((uint32_t)sof[b][i] & 7u) << (3 * (4 * b + i));
  ip_wr_desc(d, FER_SOF, sv);
  for (i = 0; i < 64; i++) ip_wr(d, FER_LUT(i), (uint32_t)(uint8_t)(i <= npt ? full[i] : 0));
  for (i = 0; i < 64; i++) {
    int32_t want = i <= npt ? full[i] : 0;
    if ((int32_t)ip_rd(d, FER_LUT(i)) != want) bad++;
  }
  return bad;
}

void fer_config(ipdev_t *d, const fer_cfg_t *c)
{
  ip_wr_desc(d, FER_SEED_LO, (uint32_t)c->seed);
  ip_wr_desc(d, FER_SEED_HI, (uint32_t)(c->seed >> 32));
  ip_wr_desc(d, FER_F0_LO, (uint32_t)c->f0);
  ip_wr_desc(d, FER_F0_HI, (uint32_t)(c->f0 >> 32));
  ip_wr_desc(d, FER_NFR, c->nfr);
  ip_wr_desc(d, FER_MAX_FE, c->max_fe);
  ip_wr_desc(d, FER_ITER_MAX, c->iter_max);
  ip_wr_desc(d, FER_FLAGS, c->flags);
}

void fer_start(ipdev_t *d)
{
  hal_dsb();
  ip_wr(d, R_CTRL, FER_CTRL_START);
}

void fer_stop(ipdev_t *d) { ip_wr(d, R_CTRL, FER_CTRL_STOP); }
void fer_ack(ipdev_t *d) { ip_wr(d, R_CTRL, 0u); }

static uint64_t rd_pair(ipdev_t *d, uint32_t lo_off)
{
  uint32_t lo = ip_rd(d, lo_off); /* LO first: it captures the whole value (fer_arch.md 10.2) */
  return ((uint64_t)ip_rd(d, lo_off + 4u) << 32) | lo;
}

void fer_read(ipdev_t *d, fer_cnt_t *c)
{
  c->status = ip_rd(d, R_STATUS);
  c->err = ip_rd(d, R_ERR);
  c->runs = ip_rd(d, FER_RUNS);
  c->frames = ip_rd(d, FER_FRAMES);
  c->fe = ip_rd(d, FER_FE);
  c->fe_info = ip_rd(d, FER_FE_INFO);
  c->undet = ip_rd(d, FER_UNDET);
  c->ok = ip_rd(d, FER_OK);
  c->itmax_ok = ip_rd(d, FER_ITMAX_OK);
  c->range = ip_rd(d, FER_RANGE);
  c->be = rd_pair(d, FER_BE_LO);
  c->iters = rd_pair(d, FER_ITERS_LO);
  c->cyc = rd_pair(d, FER_CYC_LO);
}

void fer_progress(ipdev_t *d, uint32_t *frames, uint32_t *fe)
{
  *frames = ip_rd(d, FER_FRAMES);
  *fe = ip_rd(d, FER_FE);
}
