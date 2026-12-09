/*
 * Common part of the system programs sys_a.c and sys_f.c (docs/spec/system.md 7, 8): run settings,
 * log helpers, code checks, the golden decoders, the time split and the result counters.
 */
#ifndef SYS_COM_H
#define SYS_COM_H
#include <stdint.h>
#include "code.h"
#include "dec_fix.h"

/* ---------------- run settings: hal_env(key) if set, else the compile-time default ---------------- */
long sc_l(const char *key, long dflt);
/* list "a,b,c" -> out[]; returns the count (at least 1 if dflt is non-empty) */
int sc_list(const char *key, const char *dflt, long *out, int max);

/* ---------------- log ---------------- */
void o_sci(const char *name, double v);           /* "1.234e-05" */
void o_line_begin(const char *prog);              /* "<prog> BEGIN fmt=1" + BUILD + PLAT + HAL lines */

/* ---------------- result counters (also read by the RTL testbench, tb/sys_com/sys_tb.c) ---------------- */
typedef struct {
  long checks;        /* compared items (codewords, status words, registers, counters) */
  long mism;          /* compare differences */
  long errors;        /* protocol / setup errors (ID, hash, ERR bits, timeout, BAD_*) */
  long cw;            /* codewords decoded and compared (build A) or frames replayed (build F) */
  long calls;         /* IP calls (build A: dec + enc) or runs (build F) */
  long mis_print;
} sys_stat_t;
extern sys_stat_t SS;
void ss_check(int ok, const char *what, long a, long b);   /* one compare; prints MIS on difference */
void ss_error(const char *what, long v);                   /* prints ERROR */

/* ---------------- code ---------------- */
/* FNV-1a 32 of the shift table (mb x nb int16, little-endian): CODE_HASH of the RTL tops */
uint32_t sc_code_hash(const code_t *c);
int sc_code_open(code_t *c);                       /* parse sd_code_text(); CODE line; 0 = ok */

/* ---------------- bits ---------------- */
void sc_pack(const uint8_t *bits, int n, uint8_t *bytes);   /* bit j -> byte j/8 bit j%8, (n+7)/8 bytes */
void sc_unpack(const uint8_t *bytes, int n, uint8_t *bits);

/* ---------------- golden decoders (IP1 format (6,7,8) NMS 12/16 EXACT; iters, et per call) ---------------- */
dfix_t *sc_golden(const code_t *c, int iters, int et);   /* cached; NULL if out of slots */
/* status record words of a decoded frame (ip1_arch.md 8.3, sat = 0) */
void sc_status(const dfix_t *d, int nunsat, uint32_t *w0, uint32_t *w1);

/* ---------------- time split ---------------- */
uint64_t sc_pl_ticks(uint64_t cycles, uint32_t fclk_mhz);   /* PL cycles -> bp ticks */

#endif
