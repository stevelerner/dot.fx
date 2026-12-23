/* fx_vhs.h — Metal ports of the VHS effects (core/vhs.c).
 *
 * Batch 1 (scaffolding): as fx_crt.h — MSL plus lazy compile entry
 * point only. Every fx_vhs_* entry point validates, triggers
 * fx_vhs_ensure(), and returns -1, so dotpipe's
 * RETROFX_BACKEND=metal dispatch falls back to the CPU core.
 * Real kernels land in batch 4. Same signatures and buffer
 * contract as core/vhs.h; 0 = success, -1 = not ported / Metal
 * failed (buffer untouched).
 */

#ifndef FX_VHS_H
#define FX_VHS_H

#include "vhs.h"

const char *fx_vhs_msl(void);
int fx_vhs_ensure(void);
void fx_vhs_shutdown(void);

int fx_vhs_chroma_bleed(uint8_t *pixels, int width, int height, int stride,
                        const vhs_chroma_bleed_params_t *params, int frame);
int fx_vhs_luma_ring(uint8_t *pixels, int width, int height, int stride,
                     const vhs_luma_ring_params_t *params, int frame);
int fx_vhs_rainbow_phase(uint8_t *pixels, int width, int height, int stride,
                         const vhs_rainbow_params_t *params, int frame);
int fx_vhs_tape_wow(uint8_t *pixels, int width, int height, int stride,
                    const vhs_tape_wow_params_t *params, int frame);

#endif /* FX_VHS_H */
