/* fx_crt.h — Metal ports of the CRT effects (core/crt.c).
 *
 * Batch 1 (scaffolding): the MSL and the lazy compile entry point
 * exist, but no effect is ported yet — every fx_crt_* entry point
 * validates, triggers fx_crt_ensure(), and returns -1, so
 * dotpipe's RETROFX_BACKEND=metal dispatch falls back to the CPU
 * core exactly as it does for the dot effects. Real kernels land
 * in batches 2 (per-pixel) and 3 (sampling). Same signatures and
 * buffer contract as core/crt.h; 0 = success, -1 = not ported /
 * Metal failed (buffer untouched).
 */

#ifndef FX_CRT_H
#define FX_CRT_H

#include "crt.h"

const char *fx_crt_msl(void);
int fx_crt_ensure(void);
void fx_crt_shutdown(void);

int fx_crt_scanlines(uint8_t *pixels, int width, int height, int stride,
                     const crt_scanlines_params_t *params, int frame);
int fx_crt_shadow_mask(uint8_t *pixels, int width, int height, int stride,
                       const crt_shadow_mask_params_t *params, int frame);
int fx_crt_barrel(uint8_t *pixels, int width, int height, int stride,
                  const crt_barrel_params_t *params, int frame);
int fx_crt_bloom(uint8_t *pixels, int width, int height, int stride,
                 const crt_bloom_params_t *params, int frame);
int fx_crt_vignette(uint8_t *pixels, int width, int height, int stride,
                    const crt_vignette_params_t *params, int frame);
int fx_crt_overscan(uint8_t *pixels, int width, int height, int stride,
                    const crt_overscan_params_t *params, int frame);

#endif /* FX_CRT_H */
