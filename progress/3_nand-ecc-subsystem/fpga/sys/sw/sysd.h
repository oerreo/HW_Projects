/*
 * Data of the system programs: the code table text and the channel conditions (docs/spec/system.md 6).
 *   board, default  sysd_exp.c: the N3 tables of fpga/sw/expect/exp_nb.h (code m128, conditions H1, H2,
 *                   H3 (hard) and S1, S2, S3 (+6 soft), integer tables made on the PC; the board does
 *                   not build tables with double / libm)
 *   host, RTL TB    ../test/sysd_host.c: code text from a file (SYS_CODE, the code of the simulated
 *                   tops: t8, s32 or m128), the same six conditions, and optional extra conditions
 *                   built at run time from the TLC table (SYS_XCH, SYS_TLC) with the model library
 * The channel tables do not depend on the code, so the six board conditions also run on t8 and s32.
 */
#ifndef SYSD_H
#define SYSD_H
#include <stdint.h>
#include "llr.h"
#include "sense.h"

typedef struct {
  const char *name;
  int levels;              /* 1 hard, 3/5/7 soft */
  uint64_t seed;           /* frame f = rng_seed(seed ^ (point << 48), f) (model/tools/fer.c) */
  int point;
  const grid_t *g;
  const rdcfg_t *rc;
  const llrlut_t *L;
  uint32_t tab_hash;       /* expected nb_tab_hash (0 = none) */
} sd_cond_t;

int sd_init(void);                       /* 0 = ok */
const char *sd_src(void);                /* "exp_nb" or "host" */
const char *sd_code_text(void);
int sd_ncond(void);
const sd_cond_t *sd_cond(int i);

#endif
