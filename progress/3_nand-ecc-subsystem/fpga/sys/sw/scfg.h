/*
 * Compile-time defaults of the system programs (board; override with -D, e.g. XSCT DEFS). On the host
 * and in the RTL testbench the same keys can be set at run time (environment / plusargs, hal_env);
 * the run-time value wins. Lists are comma-separated decimal (0x.. allowed). docs/spec/system.md 7, 8.
 */
#ifndef SCFG_H
#define SCFG_H

/* ---------------- build A (sys_a.c) ---------------- */
#ifndef SA_CONDS
#define SA_CONDS "0,1,2,3,4,5"      /* condition indices (sysd.h): H1 H2 H3 S1 S2 S3 */
#endif
#ifndef SA_MASKS
#define SA_MASKS "0,1,3,7"          /* offload masks: bit0 IP1 decode, bit1 IP2 LLR (needs bit0), bit2 IP3 encode */
#endif
#ifndef SA_FMTS
#define SA_FMTS "1,2"               /* input formats of the runs with bit1 (fmt 1 skipped if nreg > 16) */
#endif
#ifndef SA_NF
#define SA_NF 32                    /* frames per condition and run */
#endif
#ifndef SA_F0
#define SA_F0 0                     /* first frame index */
#endif
#ifndef SA_NCW
#define SA_NCW "8"                  /* batch sizes (codewords per IP call), cycled per call */
#endif
#ifndef SA_ITERS
#define SA_ITERS "20"               /* ITER_MAX per call (cycled) */
#endif
#ifndef SA_ET
#define SA_ET "1"                   /* early termination per call (cycled): 0 none, 1 ET-A, 2 ET-B */
#endif
#ifndef SA_WAIT
#define SA_WAIT 0                   /* end of a call: 0 STATUS polling, 1 irq level, 2 alternate */
#endif
#ifndef SA_OUTINFO
#define SA_OUTINFO 0                /* 1: IP1 writes the information bits only (FLAGS.out_info) */
#endif
#ifndef SA_HCHG_TH
#define SA_HCHG_TH 4096             /* IP1 HCHG_TH (NSUSP threshold) */
#endif
#ifndef SA_VERBOSE
#define SA_VERBOSE 1                /* 1: one CALL line per IP call */
#endif

/* ---------------- build F (sys_f.c) ---------------- */
#ifndef SF_CONDS
#define SF_CONDS "0,1,2,3,4,5"
#endif
#ifndef SF_NFR
#define SF_NFR "200"                /* frames of the short runs (cycled per run); checked by ARM replay */
#endif
#ifndef SF_RUNS
#define SF_RUNS 1                   /* short runs per condition */
#endif
#ifndef SF_MAXFE
#define SF_MAXFE "0"                /* MAX_FE per short run (cycled), 0 = none */
#endif
#ifndef SF_ITERS
#define SF_ITERS "20"
#endif
#ifndef SF_ET
#define SF_ET "1"
#endif
#ifndef SF_ZERO
#define SF_ZERO "0"                 /* zero_cw per short run (cycled) */
#endif
#ifndef SF_STOP
#define SF_STOP "0"                 /* per short run (cycled): 0 none, n = CTRL stop after n progress reads */
#endif
#ifndef SF_WAIT
#define SF_WAIT 0                   /* 0 polling, 1 irq level, 2 alternate */
#endif
#ifndef SF_SEED
#define SF_SEED 0                   /* 0: the condition's seed; else this seed for every condition */
#endif
#ifndef SF_F0
#define SF_F0 0                     /* first stream of run r = SF_F0 + r * 2^32 */
#endif
#ifndef SF_REPLAY_MAX
#define SF_REPLAY_MAX 100000        /* ARM replay of a short run only up to this many frames */
#endif
#ifndef SF_LONG_NFR
#define SF_LONG_NFR 0               /* long run per condition (counters + Wilson interval, no replay); 0 = none */
#endif
#ifndef SF_LONG_MAXFE
#define SF_LONG_MAXFE 100
#endif

#endif
