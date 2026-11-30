#include <string.h>
#include "expect.h"

uint32_t nb_fnv(uint32_t h, const void *p, uint32_t n)
{
  const unsigned char *b = (const unsigned char *)p;
  uint32_t i;
  for (i = 0; i < n; i++) {
    h ^= b[i];
    h *= 0x01000193u;
  }
  return h;
}

static uint32_t fnv_u32(uint32_t h, uint32_t v)
{
  unsigned char b[4];
  b[0] = (unsigned char)v; b[1] = (unsigned char)(v >> 8); b[2] = (unsigned char)(v >> 16); b[3] = (unsigned char)(v >> 24);
  return nb_fnv(h, b, 4);
}

/* every field the run-time kernels read: sampler (npt, other_bits, state_of, T), read map, hard bits,
 * int8 LUT, and the float LLR (bit pattern of the double, little-endian as on both targets) */
uint32_t nb_tab_hash(const grid_t *g, const rdcfg_t *rc, const llrlut_t *L)
{
  uint32_t h = 0x811C9DC5u;
  int s, j;
  h = fnv_u32(h, (uint32_t)g->npt);
  h = fnv_u32(h, (uint32_t)g->other_bits);
  h = fnv_u32(h, (uint32_t)g->nstate);
  h = nb_fnv(h, g->state_of, sizeof g->state_of);
  for (s = 0; s < g->nstate; s++)
    for (j = 0; j < g->npt; j++) h = fnv_u32(h, g->T[s][j]);
  h = fnv_u32(h, (uint32_t)rc->nreg);
  h = nb_fnv(h, rc->map, (uint32_t)g->npt + 1u);
  h = nb_fnv(h, rc->hbit, (uint32_t)rc->nreg);
  h = nb_fnv(h, L->lut, (uint32_t)rc->nreg);
  h = nb_fnv(h, L->full, (uint32_t)g->npt + 1u);
  for (j = 0; j < rc->nreg; j++) {
    uint64_t b;
    memcpy(&b, &L->llr[j], 8);
    h = fnv_u32(h, (uint32_t)b);
    h = fnv_u32(h, (uint32_t)(b >> 32));
  }
  return h;
}

uint32_t nb_code_hash(const code_t *c)
{
  uint32_t h = 0x811C9DC5u;
  int i;
  h = fnv_u32(h, (uint32_t)c->n);
  h = fnv_u32(h, (uint32_t)c->m);
  h = fnv_u32(h, (uint32_t)c->k);
  for (i = 0; i <= c->m; i++) h = fnv_u32(h, (uint32_t)c->row_ptr[i]);
  for (i = 0; i < c->nedge; i++) h = fnv_u32(h, (uint32_t)c->row_var[i]);
  return h;
}
