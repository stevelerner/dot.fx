/* metal_fx.h — Metal (GPU) implementation of --look. Metal-only.
 *
 * C API only (the implementation, core/metal_fx.m, is Objective-C but
 * the surface is plain C). Return values: 0 = success (including the
 * identity no-op), -1 = Metal unavailable/failed — the caller must
 * exit non-zero, never fall back. */

#ifndef METAL_FX_H
#define METAL_FX_H

int  metal_fx_init(void);
void metal_fx_shutdown(void);

#endif /* METAL_FX_H */
