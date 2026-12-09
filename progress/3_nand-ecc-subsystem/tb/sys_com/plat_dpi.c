/*
 * bplat.h (fpga/sw/src) for the RTL system testbenches (docs/spec/system.md 9.2): time is the simulation
 * cycle count of the testbench (exported sv_cycles; 100 MHz clock, so tick = PL cycle and bp_tps = 1e8),
 * console lines go to the simulator transcript through the exported sv_line. ARM-side work takes no
 * simulation time, so the time split of a simulated run contains only PL and AXI4-Lite time.
 */
#include <stdint.h>
#include "bplat.h"
#include "out.h"

extern long long sv_cycles(void);
extern void sv_line(const char *s);

static char line[2048];
static int nl;

void bp_init(void) { nl = 0; }
const char *bp_name(void) { return "rtl_dpi"; }
uint64_t bp_now(void) { return (uint64_t)sv_cycles(); }
uint64_t bp_tps(void) { return 100000000u; }
uint32_t bp_cyc(void) { return (uint32_t)sv_cycles(); }

void bp_putc(int c)
{
  if (c == '\r') return;
  if (c == '\n' || nl == (int)sizeof line - 1) {
    line[nl] = 0;
    sv_line(line);
    nl = 0;
    if (c == '\n') return;
  }
  line[nl++] = (char)c;
}

void bp_cache_flush(void) {}

int bp_info(void)
{
  o_key("PLAT");
  o_s("name", "rtl_dpi");
  o_s("timer", "sim_cycles");
  o_u("tps", bp_tps());
  o_end();
  return 0;
}

uintptr_t bp_sp(void) { return (uintptr_t)__builtin_frame_address(0); }
void bp_exit(int rc) { (void)rc; }
