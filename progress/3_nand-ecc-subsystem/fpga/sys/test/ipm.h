/*
 * C register models of the three PL tops for the host test (docs/spec/system.md 9.1). Written from the
 * register maps and call rules of the IP documents (ip1_arch.md 8, ip2_arch.md 3/6/7, ip3_arch.md 6,
 * fer_arch.md 3/10), not from the RTL. The data path uses the model library (dfix_decode, enc_qc), so a
 * host pass shows that the program's flow, buffer formats, register sequences and cache maintenance
 * agree with the documents; it says nothing about the RTL (that is the RTL system testbench).
 * Calls end synchronously at the CTRL write (dec, enc). fer runs lazily: every register access of a
 * busy loop processes up to SYS_FERSTEP frames (default 3), so that a stop can arrive mid-run.
 * CYCLES / CYC are closed-form estimates (marked est in the host log), not RTL values.
 * Fault knob SYS_FAULT=fer_be: the fer model adds 1 to the BE counter of every run.
 */
#ifndef IPM_H
#define IPM_H
#include <stdint.h>

int ipm_init(const char *code_text);   /* 0 = ok; the code of the modelled hardware */
uint32_t ipm_dec_rd(uint32_t off);
void ipm_dec_wr(uint32_t off, uint32_t v);
int ipm_dec_irq(void);
uint32_t ipm_enc_rd(uint32_t off);
void ipm_enc_wr(uint32_t off, uint32_t v);
int ipm_enc_irq(void);
uint32_t ipm_fer_rd(uint32_t off);
void ipm_fer_wr(uint32_t off, uint32_t v);
int ipm_fer_irq(void);

#endif
