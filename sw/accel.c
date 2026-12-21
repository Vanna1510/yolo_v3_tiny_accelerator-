#include "accel.h"
#include <string.h>
#if ACCEL_USE_DMA
#include "axi_dma.h"
#endif

static int8_t tile_buf[ACCEL_IN_WORDS * 8] __attribute__((aligned(64)));
static int8_t out_buf[ACCEL_OUT_WORDS * 8] __attribute__((aligned(64)));

uint32_t accel_rd(uint32_t off) { return *(volatile uint32_t *)(ACCEL_BASEADDR + off); }
void accel_wr(uint32_t off, uint32_t val) { *(volatile uint32_t *)(ACCEL_BASEADDR + off) = val; }

static int conv_h(const accel_conv_t *L) { return L->in_h + 2 * L->pad - L->k + 1; }
static int conv_w(const accel_conv_t *L) { return L->in_w + 2 * L->pad - L->k + 1; }
static int pooled(int n, int pool) { return pool == 2 ? (n - 1) / 2 + 1 : n; }

int accel_out_h(const accel_conv_t *L) { return pooled(conv_h(L), L->pool); }
int accel_out_w(const accel_conv_t *L) { return pooled(conv_w(L), L->pool); }

#if !ACCEL_USE_DMA
static void put_words(uint32_t off, const void *src, int n32)
{
    volatile uint32_t *d = (volatile uint32_t *)(ACCEL_BASEADDR + off);
    const uint8_t *s = (const uint8_t *)src;
    for (int i = 0; i < n32; i++) {
        uint32_t w;
        memcpy(&w, s + 4 * i, 4);
        d[i] = w;
    }
}
#endif

/* Copy nw 64-bit words into an accelerator buffer (word address 0). */
static int load_block(int target, const void *src, int nw)
{
#if ACCEL_USE_DMA
    accel_wr(ACCEL_REG_SIN_CFG, (uint32_t)target);
    accel_wr(ACCEL_REG_SIN_BASE, 0);
    accel_wr(ACCEL_REG_SIN_COUNT, (uint32_t)nw);  /* arms the stream receiver */
    return dma_mm2s(src, (size_t)nw * 8);
#else
    static const uint32_t off[3] = { ACCEL_IN_OFF, ACCEL_WGT_OFF, ACCEL_BIAS_OFF };
    put_words(off[target], src, nw * 2);
    return 0;
#endif
}

/* Copy nw 64-bit words from the output buffer (word address 0). */
static int read_block(int8_t *dst, int nw)
{
#if ACCEL_USE_DMA
    accel_wr(ACCEL_REG_SOUT_BASE, 0);
    dma_s2mm_start(dst, (size_t)nw * 8);
    accel_wr(ACCEL_REG_SOUT_COUNT, (uint32_t)nw);  /* starts the stream transmitter */
    return dma_s2mm_wait(dst, (size_t)nw * 8);
#else
    volatile uint32_t *s = (volatile uint32_t *)(ACCEL_BASEADDR + ACCEL_OUT_OFF);
    for (int i = 0; i < nw * 2; i++) {
        uint32_t w = s[i];
        memcpy(dst + 4 * i, &w, 4);
    }
    return 0;
#endif
}

static void wait_status(uint32_t mask)
{
    while (!(accel_rd(ACCEL_REG_STATUS) & mask)) { }
}

/* Largest output tile (th x tw) within the M / input / output buffer limits.
 * pool 2: tile origins and sizes stay even (except at the image edge); pool 1: whole layer in one tile. */
static int choose_tile(int ho, int wo, int k, int cing, int og_sub, int pool, int *th, int *tw)
{
    if (pool == 1) {
        if (ho * wo > ACCEL_MAX_M || (ho + k - 1) * (wo + k - 1) * cing > ACCEL_IN_WORDS ||
            ho * wo * og_sub > ACCEL_OUT_WORDS)
            return -3;
        *th = ho;
        *tw = wo;
        return 0;
    }
    int best = 0;
    for (int w = 1; w <= wo; w++) {
        if (pool == 2 && (w & 1) && w != wo) continue;
        int h = ACCEL_MAX_M / w;
int h_in = ACCEL_IN_WORDS / ((w + k - 1) * cing) - (k - 1);
        int h_out = ACCEL_OUT_WORDS / (w * og_sub);
        if (h_in < h) h = h_in;
        if (h_out < h) h = h_out;
        if (h > ho) h = ho;
        if (pool == 2 && (h & 1) && h != ho) h--;
        if (h >= 1 && h * w > best) { best = h * w; *th = h; *tw = w; }
    }
    return best ? 0 : -1;
}

int accel_conv_layer(const accel_conv_t *L, const int8_t *in, int8_t *out, uint64_t *hw_cycles)
{
    const int k = L->k, cing = L->cin_p / 8, og_total = L->cout_p / 8;
    const int ho = conv_h(L), wo = conv_w(L);
    const int fw = accel_out_w(L);
    const int rb = k * k * cing;

    if (rb * 8 > ACCEL_WGT_WORDS) return -1;

    int og_sub = ACCEL_WGT_WORDS / (rb * 8);
    if (og_sub > og_total) og_sub = og_total;
    if (og_sub > ACCEL_MAX_OG) og_sub = ACCEL_MAX_OG;

    int th = 0, tw = 0;
    int rc = choose_tile(ho, wo, k, cing, og_sub, L->pool, &th, &tw);
    if (rc < 0) return rc;

    if (hw_cycles) *hw_cycles = 0;

    for (int og0 = 0; og0 < og_total; og0 += og_sub) {
        const int og_n = (og_total - og0 < og_sub) ? (og_total - og0) : og_sub;

        if (load_block(ACCEL_TGT_WEIGHT, L->wgt + (size_t)og0 * rb * 64, og_n * rb * 8)) return -10;
        if (load_block(ACCEL_TGT_BIAS, L->bias + og0 * 8, og_n * 4)) return -11;
        accel_wr(ACCEL_REG_WGT_BASE, 0);
        accel_wr(ACCEL_REG_BIAS_BASE, 0);
        accel_wr(ACCEL_REG_CFG_CH, (uint32_t)cing | ((uint32_t)og_n << 16));
        accel_wr(ACCEL_REG_CFG_MODE, (uint32_t)k | ((uint32_t)L->act << 4) | ((uint32_t)L->shift << 8));

        for (int ty = 0; ty < ho; ty += th) {
            for (int tx = 0; tx < wo; tx += tw) {
                const int h = (ho - ty < th) ? (ho - ty) : th;
                const int w = (wo - tx < tw) ? (wo - tx) : tw;
                const int ih = h + k - 1, iw = w + k - 1;

                /* zero-padded input tile (software padding) */
                for (int r = 0; r < ih; r++) {
                    const int y = ty + r - L->pad;
                    for (int c = 0; c < iw; c++) {
                        const int x = tx + c - L->pad;
                        int8_t *d = tile_buf + (size_t)(r * iw + c) * L->cin_p;
                        if (y >= 0 && y < L->in_h && x >= 0 && x < L->in_w)
                            memcpy(d, in + ((size_t)y * L->in_w + x) * L->cin_p, L->cin_p);
                        else
                            memset(d, 0, L->cin_p);
                    }
                }
                if (load_block(ACCEL_TGT_INPUT, tile_buf, ih * iw * cing)) return -12;

                accel_wr(ACCEL_REG_CFG_IN, (uint32_t)iw);
                accel_wr(ACCEL_REG_CFG_OUT, (uint32_t)w | ((uint32_t)h << 16));
                accel_wr(ACCEL_REG_M_TOTAL, (uint32_t)(h * w));
                accel_wr(ACCEL_REG_CTRL, 1);
                wait_status(ACCEL_ST_DONE);
                if (hw_cycles) *hw_cycles += accel_rd(ACCEL_REG_CYCLES);
int ph = h, pw = w, oy0 = ty, ox0 = tx;
                if (L->pool) {
                    accel_wr(ACCEL_REG_POOL_CTRL, L->pool == 2 ? 3u : 1u);
                    wait_status(ACCEL_ST_POOL_DONE);
                    ph = pooled(h, L->pool);
                    pw = pooled(w, L->pool);
                    if (L->pool == 2) { oy0 = ty / 2; ox0 = tx / 2; }
                }

                if (read_block(out_buf, ph * pw * og_n)) return -13;

                /* word (p*og_n + og) holds 8 channels of pooled pixel p */
                for (int p = 0; p < ph * pw; p++) {
                    int8_t *dst = out + ((size_t)(oy0 + p / pw) * fw + ox0 + p % pw) * L->cout_p + og0 * 8;
                    memcpy(dst, out_buf + (size_t)p * og_n * 8, (size_t)og_n * 8);
                }
            }
        }
    }
    return 0;
}