/*
 * Board entry of the build A system program (sys_a.c). The model library allocates from one static
 * block (PLAT_ARENA, as the N3 baseline fpga/sw/src/main.c); the IP buffers come from hal_dma_alloc.
 */
#include "bplat.h"
#include "plat.h"

#ifndef ARENA_BYTES
#define ARENA_BYTES (8u * 1024u * 1024u)
#endif

int sysa_main(void);

#ifdef PLAT_ARENA
static unsigned char arena[ARENA_BYTES] __attribute__((aligned(64)));
#endif

int main(void)
{
  int rc;
#ifdef PLAT_ARENA
  plat_arena(arena, sizeof arena);
#endif
  rc = sysa_main();
  bp_exit(rc);
  return rc;
}
