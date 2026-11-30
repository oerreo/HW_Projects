/*
 * Host (PC, gcc) implementation of bplat.h for the host test. Not part of the board build
 * (xsct_build.tcl skips this file).
 */
#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include "bplat.h"
#include "out.h"

void bp_init(void) {}
const char *bp_name(void) { return "host"; }

uint64_t bp_now(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}

uint64_t bp_tps(void) { return 1000000000u; }
uint32_t bp_cyc(void) { return (uint32_t)bp_now(); }
void bp_putc(int c) { putchar(c); }
void bp_cache_flush(void) {}

int bp_info(void)
{
  o_key("PLAT");
  o_s("name", "host");
  o_s("timer", "clock_monotonic_ns");
  o_end();
  return 0;
}

uintptr_t bp_sp(void) { return (uintptr_t)__builtin_frame_address(0); }

void bp_exit(int rc)
{
  fflush(stdout);
  exit(rc);
}
