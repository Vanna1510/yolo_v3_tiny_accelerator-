#ifndef PS_LAYERS_H
#define PS_LAYERS_H

#include <stdint.h>

/* Layers that stay on the ARM core (NHWC int8). */
void maxpool_nhwc(const int8_t *in, int8_t *out, int h, int w, int c, int size, int stride);
void upsample2x_nhwc(const int8_t *in, int8_t *out, int h, int w, int c);
/* Concatenate along channels; each source is right-shifted by (shift_i) to a common exponent. */
void concat_nhwc(const int8_t *a, int ca, int shift_a, const int8_t *b, int cb, int shift_b,
                 int8_t *out, int h, int w);

#endif