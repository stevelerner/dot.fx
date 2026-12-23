/* fx_vhs.h — Metal ports of the VHS effects (core/vhs.c).
 *
 * Batch 4: bleed, lumar, rainbow and wow. MSL plus lazy compile
 * entry point, as fx_crt.h. Same signatures and buffer contract
 * as core/vhs.h; 0 = success (including host early-returns that
 * leave the buffer untouched), -1 = Metal failed (buffer
 * untouched). RETROFX_BACKEND=metal selects these; CPU default
 * until batch 8.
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
