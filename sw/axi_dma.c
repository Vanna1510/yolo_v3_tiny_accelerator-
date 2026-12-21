#include "axi_dma.h"
#include "xil_types.h"
#include "xil_cache.h"

#define MM2S_DMACR 0x00
#define MM2S_DMASR 0x04
#define MM2S_SA    0x18
#define MM2S_LEN   0x28
#define S2MM_DMACR 0x30
#define S2MM_DMASR 0x34
#define S2MM_DA    0x48
#define S2MM_LEN   0x58

#define CR_RUN     0x1u
#define CR_RESET   0x4u
#define SR_IOC     0x1000u
#define SR_ERR     0x0770u  /* DMAIntErr | DMASlvErr | DMADecErr (+ SG errors) */

static inline uint32_t rd(uint32_t off) { return *(volatile uint32_t *)(DMA_BASEADDR + off); }
static inline void wr(uint32_t off, uint32_t v) { *(volatile uint32_t *)(DMA_BASEADDR + off) = v; }

void dma_init(void)
{
    wr(MM2S_DMACR, CR_RESET);
    wr(S2MM_DMACR, CR_RESET);
    while ((rd(MM2S_DMACR) & CR_RESET) || (rd(S2MM_DMACR) & CR_RESET)) { }
    wr(MM2S_DMACR, CR_RUN);
    wr(S2MM_DMACR, CR_RUN);
}

static int wait_ioc(uint32_t sr_off)
{
    uint32_t sr;
    do { sr = rd(sr_off); } while (!(sr & (SR_IOC | SR_ERR)));
    wr(sr_off, SR_IOC | SR_ERR);  /* write-1-to-clear */
    return (sr & SR_ERR) ? -1 : 0;
}

int dma_mm2s(const void *src, size_t bytes)
{
    Xil_DCacheFlushRange((UINTPTR)src, bytes);
    wr(MM2S_SA, (uint32_t)(uintptr_t)src);
    wr(MM2S_LEN, (uint32_t)bytes);  /* starts the transfer */
    return wait_ioc(MM2S_DMASR);
}

void dma_s2mm_start(void *dst, size_t bytes)
{
    Xil_DCacheInvalidateRange((UINTPTR)dst, bytes);
    wr(S2MM_DA, (uint32_t)(uintptr_t)dst);
    wr(S2MM_LEN, (uint32_t)bytes);
}

int dma_s2mm_wait(void *dst, size_t bytes)
{
    int rc = wait_ioc(S2MM_DMASR);
    Xil_DCacheInvalidateRange((UINTPTR)dst, bytes);
    return rc;
}