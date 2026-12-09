/* host syntax-check stub of the Xilinx standalone BSP header (declarations only; N5 adds the range calls) */
#ifndef XIL_CACHE_H
#define XIL_CACHE_H
#include <stdint.h>
typedef intptr_t INTPTR;
typedef uint32_t u32;
void Xil_DCacheFlush(void);
void Xil_DCacheFlushRange(INTPTR adr, u32 len);
void Xil_DCacheInvalidateRange(INTPTR adr, u32 len);
#endif
