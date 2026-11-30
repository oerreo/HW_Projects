#include "out.h"
#include "bplat.h"

void o_raw(const char *s)
{
  while (*s) bp_putc(*s++);
}

static void put_u(uint64_t v)
{
  char b[24];
  int n = 0;
  do {
    b[n++] = (char)('0' + (int)(v % 10u));
    v /= 10u;
  } while (v);
  while (n) bp_putc(b[--n]);
}

static void put_name(const char *name)
{
  bp_putc(' ');
  o_raw(name);
  bp_putc('=');
}

void o_key(const char *key) { o_raw(key); }

void o_s(const char *name, const char *v)
{
  put_name(name);
  if (!v || !*v) {
    bp_putc('-');
    return;
  }
  for (; *v; v++) bp_putc((*v == ' ' || *v == '\t' || *v == '\r' || *v == '\n') ? '_' : *v);
}

void o_u(const char *name, uint64_t v)
{
  put_name(name);
  put_u(v);
}

void o_i(const char *name, int64_t v)
{
  put_name(name);
  if (v < 0) {
    bp_putc('-');
    put_u((uint64_t)(-(v + 1)) + 1u);
  } else {
    put_u((uint64_t)v);
  }
}

void o_x(const char *name, uint32_t v)
{
  static const char hx[] = "0123456789abcdef";
  int i;
  put_name(name);
  bp_putc('0');
  bp_putc('x');
  for (i = 28; i >= 0; i -= 4) bp_putc(hx[(v >> i) & 15u]);
}

void o_q3(const char *name, uint64_t v, uint64_t den)
{
  uint64_t ip, fp;
  put_name(name);
  if (den == 0) {
    bp_putc('-');
    return;
  }
  ip = v / den;
  fp = ((v % den) * 1000u + den / 2u) / den;
  if (fp >= 1000u) {
    ip++;
    fp -= 1000u;
  }
  put_u(ip);
  bp_putc('.');
  bp_putc((char)('0' + (int)(fp / 100u)));
  bp_putc((char)('0' + (int)(fp / 10u % 10u)));
  bp_putc((char)('0' + (int)(fp % 10u)));
}

void o_end(void)
{
  bp_putc('\r');
  bp_putc('\n');
}
