/* Golden kernel-boundary API (N3): flat C functions for RTL test benches (DPI-C), the vector generator
 * (tools/vgen.c) and the ARM baseline. Thin wrappers over the golden modules; the decoder results come
 * from dfix_decode itself (the trace is recorded through its dump hook), the unit kernels (shifter, CNU,
 * R select, APP update, one channel cell) restate numeric.md 3.2 and 4.2-4.4 for one check / one cell and
 * are checked value by value against the dfix_decode trace and chan_sample in tests/tg.c.
 *
 * DPI-C type map (model/README.md): gctx_t* / gch_t* = chandle, const char* = string, int = int,
 * int8_t / uint8_t arrays = byte arrays, int16_t arrays = shortint arrays, uint32_t = int unsigned,
 * uint64_t = longint unsigned, double = real. Arrays are caller-allocated with the sizes given below.
 * No file I/O (src/ rule): code and parameter tables are passed as text. */
#ifndef GAPI_H
#define GAPI_H
#include <stdint.h>

typedef struct gctx gctx_t;
typedef struct gch gch_t;

/* ---------------------------------------------------------------- context: code + decoder config */
/* QC table text (model/code/qc_*.txt). Decoder config = IP1 default (g_cfg_default). NULL on error. */
gctx_t *g_new(const char *qc_text);
void g_del(gctx_t *g);
/* fixed-point decoder config (numeric.md 4.1). par = nms_num (corr 0, NMS) or oms_beta (corr 1, OMS),
 * et 0 none / 1 ET-A / 2 ET-B, aupd 0 SAT / 1 EXACT. Returns 0, -1 if dfix_init rejects it. */
int g_cfg(gctx_t *g, int wc, int wm, int wa, int corr, int par, int iters, int et, int aupd);
/* IP1 default (scope.md decision 2): (6,7,8), NMS 12/16, 20 iterations, ET-A, EXACT */
int g_cfg_default(gctx_t *g);
enum { G_N = 0, G_K, G_M, G_MB, G_NB, G_Z, G_NEDGE, G_DCMAX, G_DVMAX, G_ITERS, G_WC, G_WM, G_WA, G_AUPD, G_ET };
int g_info(const gctx_t *g, int what);
int g_shift(const gctx_t *g, int r, int c);            /* S[r][c] (-1 = zero block) */
int g_layer_cols(const gctx_t *g, int L, int *cols);   /* block columns of layer L ascending; returns dc */

/* ---------------------------------------------------------------- whole decoder, encoder, syndrome */
/* llr[n] -> hard[n]; *iters = iterations used, *synd = unsatisfied checks of hard (NULL allowed).
 * Returns the ok flag of the decoder (numeric.md 4.5). */
int g_decode(gctx_t *g, const int8_t *llr, uint8_t *hard, int *iters, int *synd);
int g_syndrome(const gctx_t *g, const uint8_t *x);      /* unsatisfied checks */
int g_encode(const gctx_t *g, const uint8_t *u, uint8_t *cw);   /* u[k] -> cw[n], 0 ok */
uint32_t g_hash(const uint8_t *b, int n);               /* FNV-1a 32 over n bytes */
/* bits[n] (0/1) -> hex text, nibble k = bits 4k..4k+3 (bit 4k = nibble LSB), char 0 = nibble 0;
 * out needs (n + 3) / 4 + 1 bytes */
void g_bits_hex(const uint8_t *bits, int n, char *out);

/* ---------------------------------------------------------------- trace (intermediate dump) */
/* same as g_decode, and records every kernel boundary of numeric.md 4.6 (all layers, all iterations).
 * Memory: iters * mb * layer_edges * 10 B + iters * (m * 6 + n * 3) B (m128, 20 iterations: about 8 MB). */
int g_decode_trace(gctx_t *g, const int8_t *llr, uint8_t *hard, int *iters, int *synd);
enum { G_LI = 0, G_Q, G_ROLD, G_RNEW, G_LO };          /* lane_in, Q, R_old, R_new, lane_out */
/* values of layer L in iteration it, layer edge order (check i of the layer, then its edges); returns
 * the count (Z * dc), -1 if not recorded */
int g_tr_layer(const gctx_t *g, int it, int L, int kind, int16_t *out);
/* lane view: Z values of the j-th block column of layer L (out[i] = check i, edge j) = one shifter word */
int g_tr_lane(const gctx_t *g, int it, int L, int kind, int j, int16_t *out);
/* compressed check state of layer L after phase 1 (Z entries each) */
int g_tr_cn(const gctx_t *g, int it, int L, int16_t *f1, int16_t *f2, uint8_t *idx, uint8_t *sgn);
/* end of iteration it: app[n], hard[n] */
int g_tr_iter(const gctx_t *g, int it, int16_t *app, uint8_t *hard);

/* ---------------------------------------------------------------- unit kernels (pure) */
void g_shift_fwd(int Z, int s, const int16_t *blk, int16_t *lane);   /* lane[i] = blk[(i + s) mod Z] */
void g_shift_inv(int Z, int s, const int16_t *lane, int16_t *blk);   /* blk[(i + s) mod Z] = lane[i] */
int g_corr(const gctx_t *g, int m);                                   /* f(m) of the configured rule */
/* phase 1 of one check (numeric.md 4.4): a[dc] (shifter output), rold[dc] -> q[dc],
 * st = {f1, f2, idx, sgn, par} (par = XOR of a < 0, ET-B) */
void g_cnu(const gctx_t *g, int dc, const int16_t *a, const int16_t *rold, int16_t *q, int *st);
int g_rsel(int f1, int f2, int idx, int sgn, int sq, int j);         /* R of edge j (numeric.md 4.2) */
int g_app_upd(const gctx_t *g, int a, int rold, int q, int rnew);    /* phase 2 APP by the aupd rule */

/* ---------------------------------------------------------------- channel, sense, LLR (IP2, IP5) */
/* TLC fit table text (data/params/tlc_cui2021.txt) at (days, pe), sigma scale alpha, page, grid G points
 * per boundary with step, read config (levels 1/3/5/7, dstep). LLR table: levels 1 -> +-hardA,
 * otherwise soft LUT (width w, scale) from the same channel (matched). NULL on error. */
gch_t *g_ch_new(const char *tlc_text, int days, int pe, double alpha, int page, int G, double step,
                int levels, int dstep, int w, double scale, int hardA);
void g_ch_del(gch_t *h);
enum { G_NPT = 0, G_NREG, G_NSTATE, G_OTHER_BITS, G_LEVELS };
int g_ch_info(const gch_t *h, int what);
uint32_t g_ch_T(const gch_t *h, int s, int j);                 /* T[s][j] */
int g_ch_state(const gch_t *h, int bit, uint32_t r1);          /* state of a cell from its first word */
int g_ch_q(const gch_t *h, int bit, uint32_t r1, uint32_t u);  /* grid region of one cell (numeric.md 3.2) */
int g_ch_reg(const gch_t *h, int q);                           /* read region of grid region q */
int g_ch_llr(const gch_t *h, int q);                           /* int8 LLR of grid region q (llr_map) */
double g_ch_llr_f(const gch_t *h, int q);                      /* float-decoder LLR of q (llr_map_f) */
double g_ch_rber(const gch_t *h);                              /* analytic raw BER of the hard read */
/* opaque pointers for C callers (vgen, ARM table generator) */
const void *g_ch_grid(const gch_t *h);    /* const grid_t* */
const void *g_ch_rdcfg(const gch_t *h);   /* const rdcfg_t* */
const void *g_ch_lut(const gch_t *h);     /* const llrlut_t* */

/* ---------------------------------------------------------------- frame (numeric.md 2 order) */
/* the frame of tools/fer.c: rng_seed(seed, stream); k message bits (32 per word); enc_qc; one cell
 * sample per codeword bit; llr_map. zero_cw = 1 skips the message (all-zero codeword). Any output may be
 * NULL. fer uses seed = cfg seed ^ (point << 48), stream = frame index. Returns 0. */
int g_frame(const gctx_t *g, const gch_t *h, uint64_t seed, uint64_t stream, int zero_cw,
            uint8_t *u, uint8_t *cw, uint8_t *q, int8_t *llr);
void g_rng_words(uint64_t seed, uint64_t stream, uint32_t *w, int nw);   /* raw xoshiro128** words */

/* ================================================================ N4-0 additions (hierarchy.md 5, G1-G7) */
/* G1: syndrome bit of every check, s[m] (check r*Z + i = layer r, row i), returns the unsatisfied count */
int g_syndrome_vec(const gctx_t *g, const uint8_t *x, uint8_t *s);

/* G2: hard decisions that changed during the last g_decode / g_decode_trace (dfix hard_changes; the
 * initial hard = llr < 0 is not counted). Per iteration: g_tr_etb. */
int g_hchg(const gctx_t *g);

/* G3 (trace): par of every check of layer L in iteration it (XOR of the signs of the values read in
 * phase 1, a < 0), Z entries; returns Z or -1 */
int g_tr_par(const gctx_t *g, int it, int L, uint8_t *par);
/* G3/G2 (trace): end of iteration it: st[0] etb_sat (no check had par 1), st[1] etb_chg (a hard decision
 * changed in this iteration), st[2] hard changes in this iteration, st[3] cumulative hard changes up to
 * the end of this iteration. ET-B stops when st[0] && !st[1]. Returns 0 or -1. */
int g_tr_etb(const gctx_t *g, int it, int *st);

/* G4: edge (block column) order of the checks of layer L, e.g. the RTL ROM read order (rtl/gen,
 * model/tools/romgen.py). cols = a permutation of the layer's block columns. The decoder then processes
 * the edges of every check of L in this order: the min1 position idx (g_tr_cn) is the position in this
 * order (= the RTL read slot), ties resolved by "first in this order", and g_tr_layer / g_tr_lane use this
 * edge order (g_tr_lane j = block column cols[j]). APP, R, hard, iterations and hard changes are the same
 * as in ascending order (docs/spec/ip1_arch.md 7.2; tests/tn4.c and tests/perm.c). L = -1 restores
 * ascending order for all layers. Keeps the decoder config. Returns 0, -1 on a bad argument.
 * Allocates a code copy (with PLAT_ARENA call it once, not per frame). */
int g_cfg_order(gctx_t *g, int L, const int *cols);
/* active edge order of layer L (ascending unless set by g_cfg_order); returns dc */
int g_layer_order(const gctx_t *g, int L, int *cols);

/* G6: codeword bits -> DDR byte image (ip1_arch.md 8.3): bit j -> byte j/8, bit j%8 (LSB first),
 * bytes[(n + 7) / 8], unused high bits of the last byte 0 */
void g_pack_bits(const uint8_t *bits, int n, uint8_t *bytes);
/* G6: status record of one codeword (ip1_arch.md 8.3): w[0] = [5:0] iters, [6] ok, [7] llr_sat,
 * [26:16] nunsat; w[1] = [23:0] hchg. Out-of-field values: iters & 63, nunsat & 0x7FF; hchg saturates
 * at 2^24 - 1 (not reachable with the codes here: hchg <= iters x n x dv_max = 63 x 9216 x 4). */
void g_status(int iters, int ok, int nunsat, int hchg, int sat, uint32_t *w);

/* G7: input LLR outside the decoder range (numeric.md 4.1, ip1_arch.md 8.3, O13): saturate to
 * +-(2^(wc-1) - 1). g_llr_sat_vec writes out[n] (in place allowed) and returns how many inputs were
 * outside the range (the llr_sat status bit is count > 0). */
int g_llr_sat(int x, int wc);
int g_llr_sat_vec(const int8_t *in, int n, int wc, int8_t *out);

#endif
