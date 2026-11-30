/*
 * Runs of one condition and the probe scheme (docs/spec/measure.md).
 * "Lap" probes: each probe reads the time base once and charges the time since the previous probe to one
 * kernel category, so the categories of a run partition its timed part exactly. bench_skip() moves the
 * reference point without charging (expected-value checks and frame regeneration are not timed).
 */
#ifndef BENCH_H
#define BENCH_H
#include <stdint.h>
#include "bplat.h"
#include "bch.h"
#include "expect.h"

enum {
  K_MSG, K_ENC, K_CHAN, K_SENSE, K_LLR, K_DINIT, K_DITER, K_SYND,   /* LDPC chain (runs E, P) */
  K_FLLR, K_FDEC,                                                   /* float reference (run F) */
  K_BMSG, K_BENC, K_BCHAN, K_BDEC, K_BSYND, K_BBM, K_BCHIEN, K_BFIX,  /* BCH (run B) */
  K_N
};
extern const char *const K_NAME[K_N];

typedef struct {
  uint64_t last;
  uint64_t t[K_N];
  uint32_t n[K_N];
} prof_t;

static inline void bench_lap(prof_t *p, int k)
{
  uint64_t now = bp_now();
  p->t[k] += now - p->last;
  p->n[k]++;
  p->last = now;
}
static inline void bench_skip(prof_t *p) { p->last = bp_now(); }

typedef struct {
  int conds, mismatches, errors;
} bres_t;

/* model objects shared by all conditions (built once in main) */
typedef struct {
  code_t c;
  dfix_t df;
  dref_t dr;
  bch_t bch;
  int have_bch;
} bctx_t;

void bench_overhead(void);
void bench_cond(bctx_t *x, const exp_cond_t *ec, int ci, bres_t *r);

#endif
