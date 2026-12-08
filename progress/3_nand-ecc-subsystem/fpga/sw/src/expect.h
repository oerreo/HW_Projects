/*
 * Expected values and embedded tables of the ARM baseline (generated on the PC by
 * tools/gen_expect.c into ../expect/exp_nb.h, included once by exp.c).
 *
 * Frame f of condition c (the frame of model/tools/fer.c):
 *   rng_seed(seed ^ (point << 48), f); 8192 message bits (32 per word); enc_qc; chan_sample of the
 *   9216 cells (grid of the condition); read region, LLR from the condition's table.
 *   BCH frame (hard conditions): rng_seed(seed ^ (point << 48) ^ 0xBC4, f); 8192 message bits one per
 *   word (bit 0); bch_encode; chan_sample of the 9207 cells; hard bit = (LLR < 0) of the hard table.
 */
#ifndef EXPECT_H
#define EXPECT_H
#include <stdint.h>
#include "dec_fix.h"
#include "dec_ref.h"
#include "llr.h"
#include "sense.h"

typedef struct {
  uint32_t h;      /* FNV-1a 32 of the hard decisions (n bytes 0/1) */
  uint8_t it;      /* iterations used */
  uint8_t ok;      /* decoder ok flag */
  uint16_t synd;   /* unsatisfied checks of the output */
  uint16_t nerr;   /* output bits different from the codeword (information only, not compared) */
} exp_fr_t;

typedef struct {
  uint32_t h;      /* FNV-1a 32 of the decoded word (n = 9207 bytes 0/1) */
  uint8_t fail;    /* bch_decode returned 1 */
  uint16_t nerr;   /* decoded bits different from the codeword (information only) */
} exp_bch_t;

typedef struct {
  const char *name;          /* H1.., S1.. */
  int levels;                /* 1 hard, 7 = +6 soft */
  int alpha_m;               /* sigma scale alpha x 1000 */
  uint32_t rber_e9;          /* analytic raw BER of the hard read x 1e9 */
  uint64_t seed;
  int point;
  const grid_t *g;
  const rdcfg_t *rc;
  const llrlut_t *L;
  uint32_t tab_hash;         /* nb_tab_hash of (g, rc, L) on the PC */
  int nf, nf_bch;            /* frames with expected values (fix and float: nf, BCH: nf_bch, 0 = no BCH) */
  const exp_fr_t *fix;       /* nf */
  const exp_fr_t *flt;       /* nf */
  const exp_bch_t *bch;      /* nf_bch */
} exp_cond_t;

typedef struct {
  const char *code_txt;      /* model/code/qc_m128.txt */
  uint32_t code_hash;        /* nb_code_hash of the parsed code on the PC */
  dfix_cfg_t fix;            /* fixed-point decoder (IP1 default) */
  dref_cfg_t flt;            /* float reference */
  int bch_m, bch_poly, bch_t, bch_k;
  int ncond;
  const exp_cond_t *c;
  const char *gen;           /* generator config summary */
} exp_set_t;

extern const exp_set_t EXP;

/* hashes shared by the generator and the board program (value-wise, independent of struct layout) */
uint32_t nb_fnv(uint32_t h, const void *p, uint32_t n);
uint32_t nb_tab_hash(const grid_t *g, const rdcfg_t *rc, const llrlut_t *L);
uint32_t nb_code_hash(const code_t *c);

#endif
