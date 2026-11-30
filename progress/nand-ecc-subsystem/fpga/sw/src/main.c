/*
 * ARM (Zynq-7000 Cortex-A9, bare-metal) baseline of the NAND ECC C golden model (model/src).
 * Prints a machine-readable log between "LDPCBASE BEGIN" and "LDPCBASE END"
 * (format: fpga/README.md, parser: tools/parse_log.py).
 */
#include <stdint.h>
#include <string.h>
#include "bcfg.h"
#include "bench.h"
#include "out.h"
#include "plat.h"

static unsigned char arena[ARENA_BYTES] __attribute__((aligned(64)));
static bctx_t X;

static void build_line(void)
{
  o_key("BUILD");
  o_s("plat", bp_name());
  o_i("opt", BUILD_OPT);
#ifdef __OPTIMIZE__
  o_u("optimize", 1);
#else
  o_u("optimize", 0);
#endif
#ifdef __ARM_NEON
  o_u("neon", 1);
#else
  o_u("neon", 0);
#endif
#ifdef __ARM_PCS_VFP
  o_u("hardfloat", 1);
#endif
  o_u("ptr_bits", (uint64_t)(8u * sizeof(void *)));
  o_u("nf_max", NF_MAX);
  o_u("nf_float_max", NF_FLOAT_MAX);
  o_u("nf_bch_max", NF_BCH_MAX);
  o_x("cond_mask", COND_MASK);
  o_x("run_mask", RUN_MASK);
  o_s("cc", __VERSION__);
  o_end();
}

int main(void)
{
  bres_t r = {0, 0, 0};
  int ci, code_ok = 0;
  uint64_t t0, t1;
  uintptr_t sp0;
  bp_init();
  sp0 = bp_sp();
  o_raw("LDPCBASE BEGIN fmt=1\r\n");
  build_line();
  r.errors += bp_info();
  bench_overhead();
  plat_arena(arena, sizeof arena);
  /* model objects: code from the embedded table text, decoders, BCH (init time, not part of any run) */
  t0 = bp_now();
  if (code_parse_qc(&X.c, EXP.code_txt) == 0 && X.c.ddiag) {
    uint32_t h = nb_code_hash(&X.c);
    code_ok = h == EXP.code_hash;
    o_key("CODE");
    o_u("n", (uint64_t)X.c.n);
    o_u("k", (uint64_t)X.c.k);
    o_u("edges", (uint64_t)X.c.nedge);
    o_x("hash", h);
    o_x("want", EXP.code_hash);
    o_s("status", code_ok ? "ok" : "corrupt");
    o_end();
  } else {
    o_key("CODE");
    o_s("status", "parse_error");
    o_end();
  }
  if (!code_ok) r.errors++;
  if (code_ok && (dfix_init(&X.df, &X.c, &EXP.fix) || dref_init(&X.dr, &X.c, &EXP.flt))) {
    o_key("INIT");
    o_s("status", "decoder_init_failed");
    o_end();
    r.errors++;
    code_ok = 0;
  }
  if (code_ok && (RUN_MASK & 8u)) X.have_bch = bch_init(&X.bch, EXP.bch_m, EXP.bch_poly, EXP.bch_t, EXP.bch_k) == 0;
  t1 = bp_now();
  o_key("MEM");
  o_u("arena_cap", (uint64_t)sizeof arena);
  o_u("arena_used", (uint64_t)plat_arena_used());
  o_u("init_ticks", t1 - t0);
  o_x("sp_main", (uint32_t)sp0);
  o_end();
  if (code_ok) {
    o_key("DECCFG");
    o_i("wc", EXP.fix.wc);
    o_i("wm", EXP.fix.wm);
    o_i("wa", EXP.fix.wa);
    o_i("nms_num", EXP.fix.nms_num);
    o_i("iters", EXP.fix.iters);
    o_i("et", EXP.fix.et);
    o_i("aupd", EXP.fix.aupd);
    o_s("float", "nms_layered");
    o_i("float_iters", EXP.flt.iters);
    o_i("bch", X.have_bch);
    o_end();
    for (ci = 0; ci < EXP.ncond; ci++)
      if (COND_MASK & (1u << ci)) bench_cond(&X, &EXP.c[ci], ci, &r);
  }
  o_key("RESULT");
  o_u("conds_run", (uint64_t)r.conds);
  o_i("mismatches", r.mismatches);
  o_i("errors", r.errors);
  o_s("result", (r.mismatches || r.errors || r.conds == 0) ? "FAIL" : "PASS");
  o_end();
  o_raw("LDPCBASE END\r\n");
  bp_exit((r.mismatches || r.errors || r.conds == 0) ? 1 : 0);
  return 0;
}
