/*
 * Common part of the system programs (sys_com.h).
 */
#include <string.h>
#include "sys_com.h"
#include "bplat.h"
#include "hal.h"
#include "out.h"
#include "sysd.h"

sys_stat_t SS;

/* ---------------------------------------------------------------- settings */
static long parse_l(const char **s)
{
  const char *p = *s;
  long v = 0;
  int neg = 0, base = 10;
  while (*p == ' ') p++;
  if (*p == '-') {
    neg = 1;
    p++;
  }
  if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) {
    base = 16;
    p += 2;
  }
  for (;; p++) {
    int d;
    if (*p >= '0' && *p <= '9') d = *p - '0';
    else if (base == 16 && *p >= 'a' && *p <= 'f') d = *p - 'a' + 10;
    else if (base == 16 && *p >= 'A' && *p <= 'F') d = *p - 'A' + 10;
    else break;
    v = v * base + d;
  }
  *s = p;
  return neg ? -v : v;
}

long sc_l(const char *key, long dflt)
{
  const char *s = hal_env(key);
  if (!s || !*s) return dflt;
  return parse_l(&s);
}

int sc_list(const char *key, const char *dflt, long *out, int max)
{
  const char *s = hal_env(key);
  int n = 0;
  if (!s || !*s) s = dflt;
  while (s && *s && n < max) {
    out[n++] = parse_l(&s);
    while (*s && *s != ',') s++;
    if (*s == ',') s++;
  }
  return n;
}

/* ---------------------------------------------------------------- log */
void o_sci(const char *name, double v)
{
  char b[32];
  int e = 0, k = 0, i;
  uint64_t m;
  if (v < 0) v = -v;
  if (v > 0) {
    while (v >= 10.0) { v /= 10.0; e++; }
    while (v < 1.0) { v *= 10.0; e--; }
  }
  m = (uint64_t)(v * 1000.0 + 0.5);   /* 4 significant digits */
  if (m >= 10000u) { m /= 10u; e++; }
  b[k++] = (char)('0' + (int)(m / 1000u));
  b[k++] = '.';
  b[k++] = (char)('0' + (int)(m / 100u % 10u));
  b[k++] = (char)('0' + (int)(m / 10u % 10u));
  b[k++] = (char)('0' + (int)(m % 10u));
  b[k++] = 'e';
  b[k++] = e < 0 ? '-' : '+';
  if (e < 0) e = -e;
  b[k++] = (char)('0' + e / 10);
  b[k++] = (char)('0' + e % 10);
  b[k] = 0;
  bp_putc(' ');
  for (i = 0; name[i]; i++) bp_putc(name[i]);
  bp_putc('=');
  o_raw(b);
}

void o_line_begin(const char *prog)
{
  o_raw(prog);
  o_raw(" BEGIN fmt=1\r\n");
  o_key("BUILD");
  o_s("prog", prog);
#ifdef __OPTIMIZE__
  o_u("optimize", 1);
#else
  o_u("optimize", 0);
#endif
  o_u("ptr_bits", (uint64_t)(8u * sizeof(void *)));
  o_s("cc", __VERSION__);
  o_end();
  bp_info();
  o_key("HAL");
  o_s("name", hal_name());
  o_s("data", sd_src());
  o_u("dma_cap", (uint64_t)hal_dma_cap());
  o_end();
}

/* ---------------------------------------------------------------- results */
void ss_check(int ok, const char *what, long a, long b)
{
  SS.checks++;
  if (ok) return;
  SS.mism++;
  if (SS.mis_print++ < 40) {
    o_key("MIS");
    o_s("what", what);
    o_i("got", a);
    o_i("want", b);
    o_end();
  }
}

void ss_error(const char *what, long v)
{
  SS.errors++;
  if (SS.mis_print++ < 40) {
    o_key("ERROR");
    o_s("what", what);
    o_i("v", v);
    o_end();
  }
}

/* ---------------------------------------------------------------- code */
uint32_t sc_code_hash(const code_t *c)
{
  uint32_t h = 0x811C9DC5u;
  int i, b;
  for (i = 0; i < c->mb * c->nb; i++) {
    uint16_t v = (uint16_t)c->S[i];
    for (b = 0; b < 2; b++) {
      h ^= (uint8_t)(v >> (8 * b));
      h *= 0x01000193u;
    }
  }
  return h;
}

int sc_code_open(code_t *c)
{
  int rc = code_parse_qc(c, sd_code_text());
  o_key("CODE");
  if (rc || !c->qc || !c->ddiag) {
    o_s("status", "parse_error");
    o_end();
    ss_error("code_parse", rc);
    return -1;
  }
  o_u("n", (uint64_t)c->n);
  o_u("k", (uint64_t)c->k);
  o_u("mb", (uint64_t)c->mb);
  o_u("nb", (uint64_t)c->nb);
  o_u("z", (uint64_t)c->Z);
  o_x("hash", sc_code_hash(c));
  o_s("status", "ok");
  o_end();
  return 0;
}

/* ---------------------------------------------------------------- bits */
void sc_pack(const uint8_t *bits, int n, uint8_t *bytes)
{
  int j;
  memset(bytes, 0, (size_t)(n + 7) / 8u);
  for (j = 0; j < n; j++)
    if (bits[j]) bytes[j >> 3] |= (uint8_t)(1u << (j & 7));
}

void sc_unpack(const uint8_t *bytes, int n, uint8_t *bits)
{
  int j;
  for (j = 0; j < n; j++) bits[j] = (uint8_t)((bytes[j >> 3] >> (j & 7)) & 1u);
}

/* ---------------------------------------------------------------- golden decoders */
/* One decoder per code (dfix_init allocates by the code only); ITER_MAX and the ET mode are read by
 * dfix_decode from d->cfg at decode time (model/src/dec_fix.c), so a call sets them after the same range
 * check as dfix_init. No re-allocation: the board's arena (PLAT_ARENA) never frees. */
static struct {
  const code_t *c;
  int used;
  dfix_t d;
} gold[2];

dfix_t *sc_golden(const code_t *c, int iters, int et)
{
  int i;
  dfix_cfg_t fc;
  if (iters < 1 || iters > 63 || et < 0 || et > 2) return (dfix_t *)0;
  for (i = 0; i < 2; i++)
    if (gold[i].used && gold[i].c == c) break;
  if (i == 2) {
    for (i = 0; i < 2 && gold[i].used; i++) {
    }
    if (i == 2) return (dfix_t *)0;
    memset(&fc, 0, sizeof fc);
    /* IP1 format (scope.md decision 2, ldpc_pkg.sv): independent of what the IP reports */
    fc.wc = 6;
    fc.wm = 7;
    fc.wa = 8;
    fc.corr = DF_NMS;
    fc.nms_num = 12;
    fc.iters = iters;
    fc.et = et;
    fc.aupd = DF_AUPD_EXACT;
    if (dfix_init(&gold[i].d, c, &fc)) return (dfix_t *)0;
    gold[i].c = c;
    gold[i].used = 1;
  }
  gold[i].d.cfg.iters = iters;
  gold[i].d.cfg.et = et;
  return &gold[i].d;
}

void sc_status(const dfix_t *d, int nunsat, uint32_t *w0, uint32_t *w1)
{
  long h = d->hard_changes;
  *w0 = ((uint32_t)d->iters_used & 63u) | ((uint32_t)(d->ok ? 1 : 0) << 6) | (((uint32_t)nunsat & 0x7FFu) << 16);
  *w1 = h > 0xFFFFFFL ? 0xFFFFFFu : (uint32_t)h;
}

/* ---------------------------------------------------------------- time */
uint64_t sc_pl_ticks(uint64_t cycles, uint32_t fclk_mhz)
{
  uint64_t f = (uint64_t)(fclk_mhz ? fclk_mhz : 100u) * 1000000u;
  uint64_t t = bp_tps();
  return (cycles / f) * t + ((cycles % f) * t + f / 2u) / f;   /* no overflow for 48-bit cycles */
}
