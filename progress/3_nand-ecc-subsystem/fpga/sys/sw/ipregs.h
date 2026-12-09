/*
 * Address map and register maps of the N5 board builds (docs/spec/system.md 2, 3).
 * Register maps: ldpc_dec_top docs/spec/ip1_arch.md 8.1 (+ ip2_arch.md 6), ldpc_enc_top ip3_arch.md 6.1,
 * fer_top fer_arch.md 10.1. Offsets are byte offsets inside the 4 KiB register window of an IP
 * (ADDR_W = 12 in the RTL tops); the block design gives each IP a 64 KiB segment on GP0.
 */
#ifndef IPREGS_H
#define IPREGS_H
#include <stdint.h>

/* ---------------- address map (system.md 2.2) ---------------- */
#define SYS_GP0_BASE 0x43C00000u      /* first IP segment on M_AXI_GP0 */
#define SYS_SEG      0x00010000u      /* 64 KiB per IP */
#define SYS_DEC_BASE (SYS_GP0_BASE + 0u * SYS_SEG)   /* build A: ldpc_dec_top, HP0, IRQ_F2P[0] */
#define SYS_ENC_BASE (SYS_GP0_BASE + 1u * SYS_SEG)   /* build A: ldpc_enc_top, HP1, IRQ_F2P[1] */
#define SYS_FER_BASE (SYS_GP0_BASE + 0u * SYS_SEG)   /* build F: fer_top, IRQ_F2P[0] */
#define SYS_IRQ_DEC 0
#define SYS_IRQ_ENC 1
#define SYS_IRQ_FER 0
#define SYS_GIC_ID0 61u               /* GIC interrupt ID of IRQ_F2P[0] (Zynq-7000 TRM, table 7-4) */

/* ---------------- common to the three tops ---------------- */
#define R_ID        0x00u
#define R_CONFIG    0x04u
#define R_CTRL      0x08u
#define R_STATUS    0x0Cu
#define R_ERR       0x10u
#define R_CODE_ID   0x24u
#define R_CODE_HASH 0x28u
#define ST_BUSY     0x1u
#define ST_DONE     0x2u
#define ST_ERR      0x4u

/* ---------------- ldpc_dec_top (IP1 + IP2), ip1_arch.md 8.1 ---------------- */
#define DEC_ID         0x4C440002u
#define DEC_CYCLES     0x14u
#define DEC_RD_STALL   0x18u
#define DEC_WR_STALL   0x1Cu
#define DEC_OPS        0x20u
#define DEC_CYCLES_HI  0x2Cu
#define DEC_IN_ADDR    0x40u
#define DEC_OUT_ADDR   0x44u
#define DEC_STAT_ADDR  0x48u
#define DEC_NCW        0x4Cu
#define DEC_ITER_MAX   0x50u
#define DEC_FLAGS      0x54u
#define DEC_HCHG_TH    0x58u
#define DEC_LAST_ST0   0x60u
#define DEC_LAST_ST1   0x64u
#define DEC_SUM_ITERS  0x68u
#define DEC_NFAIL      0x6Cu
#define DEC_MAX_ITERS  0x70u
#define DEC_NCW_DONE   0x74u
#define DEC_NSUSP      0x78u
#define DEC_SUM_HCHG   0x7Cu
#define DEC_LUT(i)     (0x100u + 4u * (uint32_t)(i))
#define DEC_CTRL_GO    0x11u          /* start, op 1 = DECODE */
#define DEC_F_ET(e)    ((uint32_t)(e) & 3u)
#define DEC_F_OUT_EN   0x04u
#define DEC_F_STAT_EN  0x08u
#define DEC_F_OUT_INFO 0x10u
#define DEC_F_FMT(f)   (((uint32_t)(f) & 3u) << 5)
/* ERR bits */
#define DEC_E_START_BUSY 0x01u
#define DEC_E_BAD_OP     0x02u
#define DEC_E_BAD_DESC   0x04u
#define DEC_E_MISALIGN   0x08u
#define DEC_E_RD_RESP    0x10u
#define DEC_E_WR_RESP    0x20u
#define DEC_E_LLR_RANGE  0x40u
#define DEC_E_LUT_BUSY   0x80u
/* CONFIG fields */
#define DEC_CFG_FCLK(c)  ((c) & 0xFFu)
#define DEC_CFG_WCH(c)   (((c) >> 8) & 0xFu)
#define DEC_CFG_WM(c)    (((c) >> 12) & 0xFu)
#define DEC_CFG_WA(c)    (((c) >> 16) & 0xFu)
#define DEC_CFG_LZ(c)    (((c) >> 20) & 0xFu)
#define DEC_CFG_LP(c)    (((c) >> 24) & 0xFu)
#define DEC_CFG_AUPD(c)  (((c) >> 28) & 1u)
#define DEC_CFG_ETA(c)   (((c) >> 29) & 1u)
#define DEC_CFG_FMT12(c) (((c) >> 30) & 1u)
/* status record word 0 (ip1_arch.md 8.3) */
#define ST0_ITERS(w)  ((w) & 0x3Fu)
#define ST0_OK(w)     (((w) >> 6) & 1u)
#define ST0_SAT(w)    (((w) >> 7) & 1u)
#define ST0_NUNSAT(w) (((w) >> 16) & 0x7FFu)

/* ---------------- ldpc_enc_top (IP3), ip3_arch.md 6.1 ---------------- */
#define ENC_ID        0x4C450001u
#define ENC_CYCLES    0x14u
#define ENC_RD_STALL  0x18u
#define ENC_WR_STALL  0x1Cu
#define ENC_OPS       0x20u
#define ENC_CYCLES_HI 0x2Cu
#define ENC_IN_ADDR   0x40u
#define ENC_OUT_ADDR  0x44u
#define ENC_NCW       0x4Cu
#define ENC_NCW_DONE  0x74u
#define ENC_CTRL_GO   0x11u           /* start, op 1 = ENCODE */

/* ---------------- fer_top, fer_arch.md 10.1 ---------------- */
#define FER_ID       0x46450001u
#define FER_RUNS     0x014u
#define FER_SEED_LO  0x040u
#define FER_SEED_HI  0x044u
#define FER_F0_LO    0x048u
#define FER_F0_HI    0x04Cu
#define FER_NFR      0x050u
#define FER_MAX_FE   0x054u
#define FER_ITER_MAX 0x058u
#define FER_FLAGS    0x05Cu
#define FER_CH_CFG   0x060u
#define FER_SOF      0x064u
#define FER_FRAMES   0x080u
#define FER_FE       0x084u
#define FER_FE_INFO  0x088u
#define FER_UNDET    0x08Cu
#define FER_OK       0x090u
#define FER_ITMAX_OK 0x094u
#define FER_RANGE    0x098u
#define FER_BE_LO    0x0A0u
#define FER_BE_HI    0x0A4u
#define FER_ITERS_LO 0x0A8u
#define FER_ITERS_HI 0x0ACu
#define FER_CYC_LO   0x0B0u
#define FER_CYC_HI   0x0B4u
#define FER_LUT(i)   (0x100u + 4u * (uint32_t)(i))
#define FER_TAB(s, j) (0x800u + 4u * (64u * (uint32_t)(s) + (uint32_t)(j)))
#define FER_CTRL_START 0x1u
#define FER_CTRL_STOP  0x2u
#define FER_F_ZERO     0x4u
#define FER_E_START_BUSY 0x01u
#define FER_E_BAD_CFG    0x02u
#define FER_E_CFG_BUSY   0x04u
#define FER_E_TAB_BUSY   0x08u
#define FER_E_LUT_BUSY   0x10u
#define FER_E_LLR_RANGE  0x20u
#define FER_CFG_FCLK(c)  ((c) & 0xFFu)
#define FER_CFG_WCH(c)   (((c) >> 8) & 0xFu)
#define FER_CFG_G(c)     (((c) >> 12) & 0xFu)
#define FER_CFG_LZ(c)    (((c) >> 20) & 0xFu)

#endif
