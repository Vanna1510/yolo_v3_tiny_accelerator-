#include "ps_layers.h"

/* Darknet semantics: output = floor((dim + size - 1 - size)/stride) + 1, bottom/right padded with -inf. */
void maxpool_nhwc(const int8_t *in, int8_t *out, int h, int w, int c, int size, int stride)
{
    const int ho = (h - 1) / stride + 1, wo = (w - 1) / stride + 1;
    for (int y = 0; y < ho; y++)
        for (int x = 0; x < wo; x++)
            for (int ch = 0; ch < c; ch++) {
                int8_t m = -128;
                for (int ky = 0; ky < size; ky++)
                    for (int kx = 0; kx < size; kx++) {
                        const int iy = y * stride + ky, ix = x * stride + kx;
                        if (iy < h && ix < w) {
                            const int8_t v = in[((size_t)iy * w + ix) * c + ch];
                            if (v > m) m = v;
                        }
                    }
                out[((size_t)y * wo + x) * c + ch] = m;
            }
}

void upsample2x_nhwc(const int8_t *in, int8_t *out, int h, int w, int c)
{
    for (int y = 0; y < 2 * h; y++)
        for (int x = 0; x < 2 * w; x++)
            for (int ch = 0; ch < c; ch++)
                out[((size_t)y * 2 * w + x) * c + ch] = in[((size_t)(y / 2) * w + x / 2) * c + ch];
}

static int8_t rshift_round(int8_t v, int s)
{
    return s <= 0 ? v : (int8_t)((v + (1 << (s - 1))) >> s);
}

void concat_nhwc(const int8_t *a, int ca, int shift_a, const int8_t *b, int cb, int shift_b,
                 int8_t *out, int h, int w)
{
    for (int p = 0; p < h * w; p++) {
        for (int i = 0; i < ca; i++) out[(size_t)p * (ca + cb) + i] = rshift_round(a[(size_t)p * ca + i], shift_a);
        for (int i = 0; i < cb; i++) out[(size_t)p * (ca + cb) + ca + i] = rshift_round(b[(size_t)p * cb + i], shift_b);
    }
}