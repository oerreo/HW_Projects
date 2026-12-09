/*
 * C entry of the RTL system testbenches (docs/spec/system.md 9.2): the imported DPI-C context task
 * tb_c_main runs one of the board programs (0 = sys_a.c, 1 = sys_f.c, unchanged sources) and returns its
 * result counters (sys_com.h SS) to the SV side, which checks them against the expected values of the run.
 */
#include "sys_com.h"

int sysa_main(void);
int sysf_main(void);
extern long tb_bad_beats;

int tb_c_main(int prog, int *rc, int *cw, int *mism, int *errs, int *calls);
int tb_c_main(int prog, int *rc, int *cw, int *mism, int *errs, int *calls)
{
  *rc = prog == 0 ? sysa_main() : sysf_main();
  *cw = (int)SS.cw;
  *mism = (int)SS.mism;
  *errs = (int)(SS.errors + tb_bad_beats);
  *calls = (int)SS.calls;
  return 0;
}
