#ifndef ACCEL_H
#define ACCEL_H

#include <stdint.h>

#ifndef ACCEL_BASEADDR
#define ACCEL_BASEADDR 0x43C00000u
#endif

#define ACCEL_REG_CTRL      0x00
#define ACCEL_REG_STATUS    0x04
#define ACCEL_REG_CFG_IN    0x08
#define ACCEL_REG_CFG_OUT   0x0C
#define ACCEL_REG_CFG_CH    0x10
#define ACCEL_REG_CFG_MODE  0x14
#define ACCEL_REG_M_TOTAL   0x18
#define ACCEL_REG_WGT_BASE  0x1C
#define ACCEL_REG_BIAS_BASE 0x20
#define ACCEL_REG_CYCLES    0x24
#define ACCEL_REG_ID        0x28
#define ACCEL_REG_HWCFG     0x2C
#define ACCEL_REG_SIN_CFG   0x30
#define ACCEL_REG_SIN_BASE  0x34
#define ACCEL_REG_SIN_COUNT 0x38
#define ACCEL_REG_SOUT_BASE 0x3C
#define ACCEL_REG_SOUT_COUNT 0x40
#define ACCEL_REG_DMA_STATUS 0x44
#define ACCEL_REG_POOL_CTRL 0x48

#define ACCEL_ST_DONE       (1u << 1)
#define ACCEL_ST_POOL_DONE  (1u << 3)

enum { ACCEL_TGT_INPUT = 0, ACCEL_TGT_WEIGHT = 1, ACCEL_TGT_BIAS = 2 };

/* 1: move data with AXI DMA (needs the DMA IP at DMA_BASEADDR), 0: AXI-Lite word accesses */
#ifndef ACCEL_USE_DMA
#define ACCEL_USE_DMA 1
#endif

#define ACCEL_IN_OFF   0x10000u
#define ACCEL_WGT_OFF  0x20000u
#define ACCEL_BIAS_OFF 0x30000u
#define ACCEL_OUT_OFF  0x40000u

/* Buffer capacities in 64-bit words; must match IN_AW / WGT_AW / OUT_AW in RTL */
#define ACCEL_IN_WORDS  4096
#define ACCEL_WGT_WORDS 8192
#define ACCEL_OUT_WORDS 4096
#define ACCEL_MAX_M     1024
#define ACCEL_MAX_OG    128

enum { ACT_LINEAR = 0, ACT_LEAKY = 1, ACT_RELU = 2 };

/* One stride-1 convolution layer, optionally followed by a fused 2x2 max-pool. Tensors are NHWC int8
 * with channels padded to a multiple of 8.
 * wgt: hardware layout [og][ky][kx][cg][k][n] (see tools/quantize_export.py), 8-byte aligned
 * bias: int32[cout_p], 8-byte aligned
 * pool: 0 none, 1 = 2x2 stride 1 (needs the whole layer in one tile), 2 = 2x2 stride 2
 * The output tensor has accel_out_h()/accel_out_w() rows/columns. */
typedef struct {
    int k;        /* 1 or 3 */
    int pad;      /* 0 or k/2 */
    int in_h, in_w;
    int cin_p, cout_p;
    int shift;    /* 0..31 */
    int act;
    const int8_t  *wgt;
    const int32_t *bias;
    int pool;
} accel_conv_t;

int accel_out_h(const accel_conv_t *L);
int accel_out_w(const accel_conv_t *L);

uint32_t accel_rd(uint32_t off);
void     accel_wr(uint32_t off, uint32_t val);

/* Returns 0 on success, <0 if the layer cannot be tiled onto the hardware buffers. */
int accel_conv_layer(const accel_conv_t *L, const int8_t *in, int8_t *out, uint64_t *hw_cycles);

#endif
