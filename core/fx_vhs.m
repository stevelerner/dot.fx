/* fx_vhs.m — Metal kernels for the VHS effects (see fx_vhs.h).
 *
 * Batch 1: only the identity probe kernel exists. It is compiled
 * lazily by fx_vhs_ensure() on first use — never at start-up —
 * and no effect dispatches it. Batch 4 replaces it with the real
 * kernels and fills in the entry points below.
 */

#include <stddef.h>

#include "fx_common.h"
#include "fx_vhs.h"

const char *fx_vhs_msl(void)
{
    return
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "kernel void fx_vhs_identity(device const uint8_t *src [[buffer(0)]],\n"
    "                            device uint8_t *dst [[buffer(1)]],\n"
    "                            constant int &n [[buffer(2)]],\n"
    "                            uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid < n) dst[tid] = src[tid];\n"
    "}\n";
}

static void *g_pipe = NULL;
static int g_state = 0; /* 0 = uncompiled, 1 = ok, -1 = failed (cached) */

int fx_vhs_ensure(void)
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
    if (fx_common_compile_pipeline(fx_vhs_msl(), "fx_vhs_identity", "fx_vhs",
                                   &g_pipe) != 0) {
        g_state = -1;
        fx_common_unlock();
        return -1;
    }
    g_state = 1;
    fx_common_unlock();
    return 0;
}

void fx_vhs_shutdown(void)
{
    if (fx_common_lock() != 0)
        return;
    fx_common_release(g_pipe);
    g_pipe = NULL;
    g_state = 0;
    fx_common_unlock();
}

static int fx_vhs_valid(const uint8_t *pixels, int width, int height,
                        int stride, const void *params)
{
    return pixels != NULL && width > 0 && height > 0 &&
           stride >= width * 3 && params != NULL;
}

#define FX_VHS_STUB(name, params_type)                                     \
    int name(uint8_t *pixels, int width, int height, int stride,            \
             const params_type *params, int frame)                          \
    {                                                                       \
        (void)frame;                                                        \
        if (!fx_vhs_valid(pixels, width, height, stride, params))           \
            return -1;                                                      \
        (void)fx_vhs_ensure(); /* lazy compile; kernel not ported yet */   \
        return -1;                                                          \
    }

FX_VHS_STUB(fx_vhs_chroma_bleed, vhs_chroma_bleed_params_t)
FX_VHS_STUB(fx_vhs_luma_ring, vhs_luma_ring_params_t)
FX_VHS_STUB(fx_vhs_rainbow_phase, vhs_rainbow_params_t)
FX_VHS_STUB(fx_vhs_tape_wow, vhs_tape_wow_params_t)
