/* Experimental fixed-point layered min-sum (N2b mechanism study). NOT the RTL golden (src/dec_fix.c).
 * Same schedule and rules as dec_fix (numeric.md 4) when every variant switch is 0; R is stored per
 * edge. Variant switches isolate single rule changes:
 *   appw  1: APP update from the unsaturated difference: APP = sat_a((APP - R_old) + R_new); Q is
 *            saturated only for the check-node input (min/sign). 0: APP = sat_a(sat_m(APP - R_old) + R_new)
 *   rcap  >0: |R| limited to rcap after the correction (R saturation width alone)
 *   asym  1: two's complement saturation [-2^(w-1), 2^(w-1)-1] for Q and APP (default symmetric)
 *   rnd   NMS rounding of (m*num)/16: 0 floor (golden), 1 nearest (half up), 2 ceil
 *   flood 1: flooding schedule (all checks read the iteration-start APP; Q = APP - R_old,
 *            APP_end = ch + sum R_new, saturated as above per edge) for comparison
 * Statistics (per iteration) and an optional per-edge hook for value-level traces. */
#ifndef DEXP_H
#define DEXP_H
#include <stdint.h>
#include "../src/code.h"
#include "../src/dec_fix.h"

typedef struct {
  dfix_cfg_t f;
  int appw, rcap, asym, rnd, flood;
} dexp_cfg_t;

#define DX_MAXIT 64
typedef struct {
  long qclip;      /* edges with sat_m(APP - R_old) != APP - R_old */
  long qclip_amt;  /* sum of |clipped amount| */
  long rmax;       /* edges with |R_new| == f(mmax) (or rcap) */
  long appsat;     /* APP writes that saturated */
  long g2b, b2g;   /* hard flips correct->wrong, wrong->correct (needs ref cw) */
  long qwrong;     /* edges whose Q sign disagrees with the transmitted bit (needs ref cw) */
  int nerr;        /* wrong hard bits at iteration end (needs ref cw) */
  int unsat;       /* unsatisfied checks at iteration end */
  int incons;      /* variables with APP != ch + sum_e R_e at iteration end */
  long incons_amt; /* sum |(ch + sum R) - APP| */
} dexp_st_t;

struct dexp;
/* per edge after its APP write: iteration, layer, variable, edge, APP read, R_old, Q (unsat), Q (sat),
 * R_new, APP written */
typedef void (*dexp_edge_fn)(void *user, int it, int L, int v, int e, int a, int ro, int qw, int q, int rn, int an);

typedef struct dexp {
  const code_t *c;
  dexp_cfg_t cfg;
  int mmax, mmin, amax, amin, fmax;
  int16_t *app, *R, *ch, *qbuf, *app0;
  uint8_t *hard;
  const uint8_t *ref;       /* optional transmitted codeword for statistics */
  int iters_used, ok;
  int stat_on;
  dexp_st_t st[DX_MAXIT];
  dexp_edge_fn ehook;
  void *user;
} dexp_t;

int dexp_init(dexp_t *d, const code_t *c, const dexp_cfg_t *cfg);
void dexp_free(dexp_t *d);
int dexp_decode(dexp_t *d, const int8_t *llr);
int dexp_corr(const dexp_cfg_t *cfg, int m);

#endif
