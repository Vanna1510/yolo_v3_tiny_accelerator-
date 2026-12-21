#ifndef AXI_DMA_H
#define AXI_DMA_H

#include <stddef.h>
#include <stdint.h>

#ifndef DMA_BASEADDR
#define DMA_BASEADDR 0x40400000u
#endif

/* Minimal Xilinx AXI DMA driver: direct-register mode, no scatter-gather, polling.
 * Buffers must be 8-byte aligned (cache-line aligned is recommended). Returns 0 on success. */
void dma_init(void);
int  dma_mm2s(const void *src, size_t bytes);              /* DDR -> accelerator, blocking */
void dma_s2mm_start(void *dst, size_t bytes);              /* accelerator -> DDR, non-blocking */
int  dma_s2mm_wait(void *dst, size_t bytes);               /* blocks, then invalidates the cache range */

#endif