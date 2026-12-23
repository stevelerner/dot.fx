/* fx_stream.m — Metal kernels for the stream stages (see
 * fx_stream.h): vapor and swarm.
 *
 * Batch 1: only the identity probe kernel exists, compiled
 * lazily by fx_stream_ensure() on first use — never at start-up.
 * Batches 6 (vapor) and 7 (swarm) add GPU-resident state and
 * the real kernels.
 */

#include <stddef.h>

#include "fx_common.h"
#include "fx_stream.h"

const char *fx_stream_msl(void)
{
    return
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "kernel void fx_stream_identity(device const uint8_t *src [[buffer(0)]],\n"
    "                               device uint8_t *dst [[buffer(1)]],\n"
    "                               constant int &n [[buffer(2)]],\n"
    "                               uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid < n) dst[tid] = src[tid];\n"
    "}\n";
}

static void *g_pipe = NULL;
static int g_state = 0; /* 0 = uncompiled, 1 = ok, -1 = failed (cached) */

int fx_stream_ensure(void)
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
    if (fx_common_compile_pipeline(fx_stream_msl(), "fx_stream_identity",
                                   "fx_stream", &g_pipe) != 0) {
        g_state = -1;
        fx_common_unlock();
        return -1;
    }
    g_state = 1;
    fx_common_unlock();
    return 0;
}

void fx_stream_shutdown(void)
{
    if (fx_common_lock() != 0)
        return;
    fx_common_release(g_pipe);
    g_pipe = NULL;
    g_state = 0;
    fx_common_unlock();
}
