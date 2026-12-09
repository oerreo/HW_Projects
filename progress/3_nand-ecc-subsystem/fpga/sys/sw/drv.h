/*
 * Drivers of the three PL tops (docs/spec/system.md 5). Register sequences follow the PS call orders
 * of the IP documents: ldpc_dec_top ip1_arch.md 8.5, ldpc_enc_top ip3_arch.md 6.5, fer_top
 * fer_arch.md 10.3. The drivers only touch registers (through hal.h); buffers, cache maintenance and
 * timing are the programs' job (system.md 5.3), so that the program can time each part separately.
 */
#ifndef DRV_H
#define DRV_H
#include <stdint.h>
#include "ipregs.h"

typedef struct {
  const char *name;
  uint32_t base;          /* GP0 address of the register window */
  int irq;                /* PL interrupt line (hal_irq_level) */
  uint32_t id, config, code_id, code_hash;
  uint32_t fclk_mhz;      /* CONFIG[7:0] */
  uint32_t sh[32];        /* last value written to offsets 0x40..0xBC (descriptor shadow) */
  uint32_t sh_ok;         /* bit i: sh[i] valid */
  long n_rd, n_wr, n_skip;/* register reads, writes, descriptor writes skipped (unchanged) */
} ipdev_t;

uint32_t ip_rd(ipdev_t *d, uint32_t off);
void ip_wr(ipdev_t *d, uint32_t off, uint32_t v);
/* descriptor register 0x40..0xBC: written only when the value differs from the last write */
void ip_wr_desc(ipdev_t *d, uint32_t off, uint32_t v);
void ip_forget(ipdev_t *d);  /* invalidate the shadow (after a reset or a failed call) */
/* reads ID, CONFIG, CODE_ID, CODE_HASH; returns 0 if ID == want_id */
int ip_open(ipdev_t *d, const char *name, uint32_t base, int irq, uint32_t want_id);

/* end of a call: mode 0 = poll STATUS until busy = 0, mode 1 = wait for the irq level, then read
 * STATUS. limit_cyc = PL cycles after which the wait gives up (converted to time with fclk_mhz). */
typedef struct {
  uint32_t status;
  long polls;             /* STATUS reads (mode 0) or level checks (mode 1) */
  int timeout;            /* 1: busy (or no irq) after limit_cyc */
  int irq_seen;           /* mode 1: the irq level was seen */
} ipwait_t;
int ip_wait(ipdev_t *d, int mode, uint64_t limit_cyc, ipwait_t *w);   /* returns w->timeout */
/* ERR read and W1C of the bits read (returns the value read) */
uint32_t ip_err_clear(ipdev_t *d);

/* ---------------- ldpc_dec_top ---------------- */
typedef struct {
  uint32_t in_pa, out_pa, stat_pa, ncw, iter_max, flags, hchg_th;
} dec_desc_t;
typedef struct {
  uint32_t status, err;
  uint64_t cycles;
  uint32_t rd_stall, wr_stall, ops;
  uint32_t last_st0, last_st1, sum_iters, nfail, max_iters, ncw_done, nsusp, sum_hchg;
} dec_res_t;
/* LLR table: entries 0..n-1 from v, n..63 written 0. Returns the number of read-back differences
 * (stored value = the int8 written, sign-extended; v must lie in the W_CH range). */
int dec_lut_load(ipdev_t *d, const int8_t *v, int n);
void dec_go(ipdev_t *d, const dec_desc_t *x);         /* descriptor (changed registers), CTRL */
void dec_result(ipdev_t *d, dec_res_t *r);            /* ERR (cleared), counters, results */

/* ---------------- ldpc_enc_top ---------------- */
typedef struct {
  uint32_t status, err;
  uint64_t cycles;
  uint32_t rd_stall, wr_stall, ops, ncw_done;
} enc_res_t;
void enc_go(ipdev_t *d, uint32_t in_pa, uint32_t out_pa, uint32_t ncw);
void enc_result(ipdev_t *d, enc_res_t *r);

/* ---------------- fer_top ---------------- */
typedef struct {
  uint64_t seed, f0;
  uint32_t nfr, max_fe, iter_max, flags;
} fer_cfg_t;
typedef struct {
  uint32_t status, err, runs;
  uint32_t frames, fe, fe_info, undet, ok, itmax_ok, range;
  uint64_t be, iters, cyc;
} fer_cnt_t;
/* channel tables (idle only): TAB[s][j] for s 0..7, j < npt; CH_CFG; SOF entry (b, i) = sof[b][i].
 * LUT[q] = full[q] for q <= npt, 0 above. Returns read-back differences of the LUT. */
int fer_load(ipdev_t *d, int npt, int ob, const uint32_t T[8][63], const uint8_t sof[2][4],
             const int8_t *full);
void fer_config(ipdev_t *d, const fer_cfg_t *c);
void fer_start(ipdev_t *d);
void fer_stop(ipdev_t *d);
void fer_ack(ipdev_t *d);                              /* CTRL = 0: done_sticky / irq clear */
/* counters (pairs LO then HI), RUNS, STATUS, ERR (not cleared) */
void fer_read(ipdev_t *d, fer_cnt_t *c);
/* progress while running: FRAMES and FE */
void fer_progress(ipdev_t *d, uint32_t *frames, uint32_t *fe);

#endif
