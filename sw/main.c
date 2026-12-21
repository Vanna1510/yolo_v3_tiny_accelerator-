/* Bare-metal self-test (Vitis standalone, Zybo Z2): runs random conv layers on the accelerator and
 * compares against an exact software model. With an approximate multiplier build the mismatch count
 * is expected to be non-zero; the printed error statistics quantify the approximation. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "accel.h"
#include "ps_layers.h"
#if ACCEL_USE_DMA
#include "axi_dma.h"
#endif

static void ref_conv(const accel_conv_t *L, const int8_t *in, int8_t *out)
{
    const int k = L->k;
    const int ho = L->in_h + 2 * L->pad - k + 1, wo = L->in_w + 2 * L->pad - k + 1;
    for (int y = 0; y < ho; y++)
        for (int x = 0; x < wo; x++)
            for (int co = 0; co < L->cout_p; co++) {
                const int og = co / 8, n = co % 8;
                const int cing = L->cin_p / 8;
                int32_t acc = L->bias[co];
                for (int ky = 0; ky < k; ky++)
                    for (int kx = 0; kx < k; kx++) {
                        const int iy = y + ky - L->pad, ix = x + kx - L->pad;
                        if (iy < 0 || iy >= L->in_h || ix < 0 || ix >= L->in_w) continue;
                        for (int ci = 0; ci < L->cin_p; ci++) {
                            const int rb = (ky * k + kx) * cing + ci / 8;
                            const int8_t w = L->wgt[(((size_t)og * k * k * cing + rb) * 8 + ci % 8) * 8 + n];
                            acc += (int32_t)in[((size_t)iy * L->in_w + ix) * L->cin_p + ci] * w;
                        }
                    }
                if (L->act == ACT_LEAKY && acc < 0) acc >>= 3;
                else if (L->act == ACT_RELU && acc < 0) acc = 0;
                if (L->shift) acc = (acc + (1 << (L->shift - 1))) >> L->shift;
                if (acc > 127) acc = 127;
                if (acc < -128) acc = -128;
                out[((size_t)y * wo + x) * L->cout_p + co] = (int8_t)acc;
            }
}

static int run_test(int k, int h, int w, int cin, int cout, int act, int shift, int pool)
{
    const int pad = k / 2;
    const int ho = h + 2 * pad - k + 1, wo = w + 2 * pad - k + 1;
    int8_t *in  = malloc((size_t)h * w * cin);
    int8_t *wgt = aligned_alloc(64, ((size_t)cout * k * k * cin + 63) & ~63u);
    int32_t *bias = aligned_alloc(64, ((sizeof(int32_t) * cout) + 63) & ~63u);
    int8_t *o_hw = malloc((size_t)ho * wo * cout), *o_sw = malloc((size_t)ho * wo * cout);
    for (int i = 0; i < h * w * cin; i++) in[i] = (int8_t)(rand() & 0xFF);
    for (int i = 0; i < cout * k * k * cin; i++) wgt[i] = (int8_t)(rand() & 0xFF);
    for (int i = 0; i < cout; i++) bias[i] = (rand() % 40001) - 20000;

    accel_conv_t L = { k, pad, h, w, cin, cout, shift, act, wgt, bias, pool };
    uint64_t cyc = 0;
    int rc = accel_conv_layer(&L, in, o_hw, &cyc);
    ref_conv(&L, in, o_sw);
    int oh = ho, ow = wo;
    if (pool) {
        const int st = pool == 2 ? 2 : 1;
        int8_t *p = malloc((size_t)ho * wo * cout);
maxpool_nhwc(o_sw, p, ho, wo, cout, 2, st);
        free(o_sw);
        o_sw = p;
        oh = accel_out_h(&L);
        ow = accel_out_w(&L);
    }

    long diff = 0, maxd = 0;
    for (int i = 0; i < oh * ow * cout; i++) {
        long d = labs((long)o_hw[i] - o_sw[i]);
        diff += d;
        if (d > maxd) maxd = d;
    }
    printf("k=%d %dx%d cin=%d cout=%d pool=%d : rc=%d hw_cycles=%llu mean|err|=%.3f max|err|=%ld\r\n",
           k, w, h, cin, cout, pool, rc, (unsigned long long)cyc, (double)diff / (oh * ow * cout), maxd);
    free(in); free(wgt); free(bias); free(o_hw); free(o_sw);
    return rc;
}

int main(void)
{
#if ACCEL_USE_DMA
    dma_init();
#endif
    printf("accel ID=%08x HWCFG=%08x\r\n", (unsigned)accel_rd(ACCEL_REG_ID), (unsigned)accel_rd(ACCEL_REG_HWCFG));
    run_test(3, 13, 13, 16, 16, ACT_LEAKY, 11, 0);
    run_test(1, 13, 13, 64, 32, ACT_LINEAR, 10, 0);
    run_test(3, 26, 26, 32, 64, ACT_LEAKY, 12, 2);
    run_test(3, 13, 13, 32, 32, ACT_LEAKY, 12, 1);
    printf("done\r\n");
    return 0;
}