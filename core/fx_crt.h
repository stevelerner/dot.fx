/* fx_crt.h — Metal ports of the CRT effects (core/crt.c).
 *
 * Batches 2-3: all CRT effects are ported — scanlines, shadow mask,
 * vignette, overscan, barrel and bloom. Same signatures and buffer
 * contract as core/crt.h; 0 = success, -1 = Metal failed (buffer
 * untouched). Identity settings return 0 without touching the buffer.
 * RETROFX_BACKEND=metal selects them via dotpipe's dispatch; the CPU
 * core stays the default until batch 8.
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
