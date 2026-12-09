/*
 * Board entry of the build F system program (sys_f.c). The model library allocates from one static
 * block (PLAT_ARENA, as the N3 baseline fpga/sw/src/main.c); the IP buffers come from hal_dma_alloc.
 */
#include "bplat.h"
#include "plat.h"

#ifndef ARENA_BYTES
#define ARENA_BYTES (8u * 1024u * 1024u)
#endif

int sysf_main(void);

#ifdef PLAT_ARENA
static unsigned char arena[ARENA_BYTES] __attribute__((aligned(64)));
#endif

int main(void)
{
  int rc;
#ifdef PLAT_ARENA
  plat_arena(arena, sizeof arena);
#endif
  rc = sysf_main();
  bp_exit(rc);
  return rc;
}
