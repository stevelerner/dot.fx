/* metal_fx.h — Metal (GPU) implementations of the dot effects and
 * vid.glitch. Metal-only.
 *
 * C API only (the implementation, core/metal_fx.m, is Objective-C but
 * the surface is plain C). Return values: 0 = success (including the
 * identity no-op), -1 = Metal unavailable/failed — the caller must
 * exit non-zero, never fall back. */

#ifndef METAL_FX_H
#define METAL_FX_H

#include <stdint.h>

#include "dot.h"
#include "glitch.h"

int  metal_fx_init(void);
void metal_fx_shutdown(void);

int  metal_dotgate(uint8_t *rgb, int width, int height, int stride,
                   const dotgate_params_t *params, int frame);
int  metal_dotportal(uint8_t *rgb, int width, int height, int stride,
                     const dotportal_params_t *params, int frame);
int  metal_vid_glitch(uint8_t *rgb, int width, int height, int stride,
                      const vid_glitch_params_t *params, int frame);
int  metal_spacengrave(uint8_t *rgb, int width, int height, int stride,
                       const dot_spacengrave_params_t *params, int frame);

#endif /* METAL_FX_H */
