/* fx_crt.m — Metal kernels for the CRT effects (see fx_crt.h).
 *
 * Batch 1: only the identity probe kernel exists. It is compiled
 * lazily by fx_crt_ensure() on first use — never at start-up —
 * and no effect dispatches it. Batches 2-3 replace it with the
 * real kernels and fill in the entry points below.
 */

#include <stddef.h>

#include "fx_common.h"
#include "fx_crt.h"

const char *fx_crt_msl(void)
{
    return
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "kernel void fx_crt_identity(device const uint8_t *src [[buffer(0)]],\n"
    "                            device uint8_t *dst [[buffer(1)]],\n"
    "                            constant int &n [[buffer(2)]],\n"
    "                            uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid < n) dst[tid] = src[tid];\n"
    "}\n";
}

static void *g_pipe = NULL;
static int g_state = 0; /* 0 = uncompiled, 1 = ok, -1 = failed (cached) */

int fx_crt_ensure(void)
{
    if (fx_common_lock() != 0)
        return -1;
    if (g_state == 1) {
        fx_common_unlock();
        return 0;
    }
    if (g_state == -1) {
        fx_common_unlock();
        return -1;
    }
    if (fx_common_init() != 0) {
        fx_common_unlock();
        return -1;
    }
    if (fx_common_compile_pipeline(fx_crt_msl(), "fx_crt_identity", "fx_crt",
                                   &g_pipe) != 0) {
        g_state = -1;
        fx_common_unlock();
        return -1;
    }
    g_state = 1;
    fx_common_unlock();
    return 0;
}

void fx_crt_shutdown(void)
{
    if (fx_common_lock() != 0)
        return;
    fx_common_release(g_pipe);
    g_pipe = NULL;
    g_state = 0;
    fx_common_unlock();
}

static int fx_crt_valid(const uint8_t *pixels, int width, int height,
                        int stride, const void *params)
{
    return pixels != NULL && width > 0 && height > 0 &&
           stride >= width * 3 && params != NULL;
}

#define FX_CRT_STUB(name, params_type)                                     \
    int name(uint8_t *pixels, int width, int height, int stride,            \
             const params_type *params, int frame)                          \
    {                                                                       \
        (void)frame;                                                        \
        if (!fx_crt_valid(pixels, width, height, stride, params))           \
            return -1;                                                      \
        (void)fx_crt_ensure(); /* lazy compile; kernel not ported yet */   \
        return -1;                                                          \
    }

FX_CRT_STUB(fx_crt_scanlines, crt_scanlines_params_t)
FX_CRT_STUB(fx_crt_shadow_mask, crt_shadow_mask_params_t)
FX_CRT_STUB(fx_crt_barrel, crt_barrel_params_t)
FX_CRT_STUB(fx_crt_bloom, crt_bloom_params_t)
FX_CRT_STUB(fx_crt_vignette, crt_vignette_params_t)
FX_CRT_STUB(fx_crt_overscan, crt_overscan_params_t)
