/*
 * sysd.h on the board: code m128 and the six channel conditions of the N3 expected-value header
 * (fpga/sw/expect/exp_nb.h through fpga/sw/src/exp.c, unchanged). The frame expectations of that
 * header are not used here (the system programs compare with the ARM golden of the same frame).
 */
#include "sysd.h"
#include "expect.h"

static sd_cond_t C[16];
static int nc;

int sd_init(void)
{
  int i;
  nc = EXP.ncond < 16 ? EXP.ncond : 16;
  for (i = 0; i < nc; i++) {
    const exp_cond_t *e = &EXP.c[i];
    C[i].name = e->name;
    C[i].levels = e->levels;
    C[i].seed = e->seed;
    C[i].point = e->point;
    C[i].g = e->g;
    C[i].rc = e->rc;
    C[i].L = e->L;
    C[i].tab_hash = e->tab_hash;
  }
  return 0;
}

const char *sd_src(void) { return "exp_nb"; }
const char *sd_code_text(void) { return EXP.code_txt; }
int sd_ncond(void) { return nc; }
const sd_cond_t *sd_cond(int i) { return (i >= 0 && i < nc) ? &C[i] : (const sd_cond_t *)0; }
