/* fx_stream.m — Metal kernels for the stream stages (see
 * fx_stream.h): vapor and swarm.
 *
 * Batch 6 (vapor): integer-only mirrors of vapor_composite,
 * vapor_update and vapor_streak_pass in dotpipe/dotpipe.c, so the
 * port is byte-identical, not just class D. Trail and prev live in
 * ping-pong GPU buffers: update reads the OLD prev (left/right
 * neighbours) and OLD trail, writes NEW trail/prev, then the
 * current pair flips. The streak pass is sequential along x, so
 * one thread handles a whole row (per channel), doing the
 * left-to-right, right-to-left and merge passes in order.
 * Batch 7 adds swarm.
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <stddef.h>
#include <stdlib.h>
#include <string.h>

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
    "}\n"
    "struct VaporCompP { int faint; };\n"
    "kernel void fx_vapor_composite(device const uint8_t *px [[buffer(0)]],\n"
    "                               device const uint8_t *ghost [[buffer(1)]],\n"
    "                               device uint8_t *out [[buffer(2)]],\n"
    "                               constant VaporCompP &p [[buffer(3)]],\n"
    "                               uint tid [[thread_position_in_grid]]) {\n"
    "    /* n is encoded in the dispatch count; guard via ghost length\n"
    "     * is unnecessary: host dispatches exactly nbytes threads. */\n"
    "    int d = (int)ghost[tid] - (int)px[tid];\n"
    "    out[tid] = uint8_t((uint32_t)px[tid] + (uint32_t)(d > 0 ? d * p.faint / 100 : 0));\n"
    "}\n"
    "struct VaporUpdP { int w; int h; int decay; };\n"
    "kernel void fx_vapor_update(device const uint8_t *px [[buffer(0)]],\n"
    "                            device const uint8_t *trail_old [[buffer(1)]],\n"
    "                            device const uint8_t *prev_old [[buffer(2)]],\n"
    "                            device uint8_t *trail_new [[buffer(3)]],\n"
    "                            device uint8_t *prev_new [[buffer(4)]],\n"
    "                            constant VaporUpdP &p [[buffer(5)]],\n"
    "                            uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.w * p.h) return;\n"
    "    int x = (int)tid % p.w;\n"
    "    int y = (int)tid / p.w;\n"
    "    int i = (y * p.w + x) * 3;\n"
    "    int lateral = (x > 0 && (prev_old[i - 3] > 0 || prev_old[i - 2] > 0 || prev_old[i - 1] > 0))\n"
    "               || (x < p.w - 1 && (prev_old[i + 3] > 0 || prev_old[i + 4] > 0 || prev_old[i + 5] > 0));\n"
    "    for (int c = 0; c < 3; c++) {\n"
    "        int j = i + c;\n"
    "        int t = (int)trail_old[j] * p.decay / 100;\n"
    "        int d = (int)px[j] - (int)prev_old[j];\n"
    "        if (d > 0 && lateral && d > t) t = d;\n"
    "        prev_new[j] = px[j];\n"
    "        trail_new[j] = uint8_t(t);\n"
    "    }\n"
    "}\n"
    "struct VaporStreakP { int w; int h; int streak; int dir; };\n"
    "kernel void fx_vapor_streak(device const uint8_t *src [[buffer(0)]],\n"
    "                            device uint8_t *dst [[buffer(1)]],\n"
    "                            device uint8_t *scratch [[buffer(2)]],\n"
    "                            constant VaporStreakP &p [[buffer(3)]],\n"
    "                            uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= (uint)p.h) return;\n"
    "    int y = (int)tid;\n"
    "    const uint8_t *row = src + (size_t)y * (size_t)p.w * 3;\n"
    "    uint8_t *g = dst + (size_t)y * (size_t)p.w * 3;\n"
    "    uint8_t *t = scratch + (size_t)y * (size_t)p.w * 3;\n"
    "    for (int c = 0; c < 3; c++) {\n"
    "        if (p.dir == 0 || p.dir == 1) {\n"
    "            for (int x = 0; x < p.w; x++) {\n"
    "                int v = (x > 0) ? (int)g[(x - 1) * 3 + c] * p.streak / 100 : 0;\n"
    "                int s = (int)row[x * 3 + c];\n"
    "                g[x * 3 + c] = uint8_t(v > s ? v : s);\n"
    "            }\n"
    "        }\n"
    "        if (p.dir == 0 || p.dir == 2) {\n"
    "            for (int x = 0; x < p.w; x++) t[x * 3 + c] = row[x * 3 + c];\n"
    "            for (int x = p.w - 1; x >= 0; x--) {\n"
    "                int v = (x < p.w - 1) ? (int)t[(x + 1) * 3 + c] * p.streak / 100 : 0;\n"
    "                if (v > (int)t[x * 3 + c]) t[x * 3 + c] = uint8_t(v);\n"
    "            }\n"
    "            if (p.dir == 0) {\n"
    "                for (int x = 0; x < p.w; x++)\n"
    "                    if (t[x * 3 + c] > g[x * 3 + c]) g[x * 3 + c] = t[x * 3 + c];\n"
    "            } else {\n"
    "                for (int x = 0; x < p.w; x++) g[x * 3 + c] = t[x * 3 + c];\n"
    "            }\n"
    "        }\n"
    "    }\n"
    "}\n";
}

static void *g_pipe = NULL;
static void *g_pipe_composite = NULL;
static void *g_pipe_update = NULL;
static void *g_pipe_streak = NULL;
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
    void *library = NULL;
    if (fx_common_compile_library(fx_stream_msl(), "fx_stream", &library) != 0) {
        g_state = -1;
        fx_common_unlock();
        return -1;
    }
    int rc = 0;
    rc |= fx_common_make_pipeline(library, "fx_stream_identity", &g_pipe);
    rc |= fx_common_make_pipeline(library, "fx_vapor_composite", &g_pipe_composite);
    rc |= fx_common_make_pipeline(library, "fx_vapor_update", &g_pipe_update);
    rc |= fx_common_make_pipeline(library, "fx_vapor_streak", &g_pipe_streak);
    fx_common_release(library);
    if (rc != 0) {
        fx_common_release(g_pipe); g_pipe = NULL;
        fx_common_release(g_pipe_composite); g_pipe_composite = NULL;
        fx_common_release(g_pipe_update); g_pipe_update = NULL;
        fx_common_release(g_pipe_streak); g_pipe_streak = NULL;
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
    fx_common_release(g_pipe); g_pipe = NULL;
    fx_common_release(g_pipe_composite); g_pipe_composite = NULL;
    fx_common_release(g_pipe_update); g_pipe_update = NULL;
    fx_common_release(g_pipe_streak); g_pipe_streak = NULL;
    g_state = 0;
    fx_common_unlock();
}

struct fx_vapor {
    int w, h;
    size_t nbytes;
    void *trail[2]; /* ping-pong; trail[cur] is current */
    void *prev[2];  /* ping-pong; prev[cur] is previous frame */
    void *ghost;    /* streak output */
    void *scratch;  /* right-to-left streak temp */
    int cur;
};

static void *fx_vapor_zero_buffer(size_t nbytes)
{
    uint8_t *zeros = (uint8_t *)calloc(1, nbytes);
    if (zeros == NULL)
        return NULL;
    void *buf = fx_common_new_buffer_bytes(zeros, nbytes);
    free(zeros);
    return buf;
}

fx_vapor_t *fx_vapor_new(int width, int height)
{
    if (width <= 0 || height <= 0)
        return NULL;
    if (fx_common_lock() != 0)
        return NULL;
    if (fx_stream_ensure() != 0) {
        fx_common_unlock();
        return NULL;
    }
    fx_vapor_t *v = (fx_vapor_t *)calloc(1, sizeof *v);
    if (v == NULL) {
        fx_common_unlock();
        return NULL;
    }
    v->w = width;
    v->h = height;
    v->nbytes = (size_t)width * (size_t)height * 3;
    v->cur = 0;
    for (int k = 0; k < 2; k++) {
        v->trail[k] = fx_vapor_zero_buffer(v->nbytes);
        v->prev[k] = fx_vapor_zero_buffer(v->nbytes);
    }
    v->ghost = fx_vapor_zero_buffer(v->nbytes);
    v->scratch = fx_vapor_zero_buffer(v->nbytes);
    fx_common_unlock();
    if (v->trail[0] == NULL || v->trail[1] == NULL || v->prev[0] == NULL ||
        v->prev[1] == NULL || v->ghost == NULL || v->scratch == NULL) {
        fx_vapor_free(v);
        return NULL;
    }
    return v;
}

void fx_vapor_free(fx_vapor_t *v)
{
    if (v == NULL)
        return;
    for (int k = 0; k < 2; k++) {
        fx_common_release(v->trail[k]);
        fx_common_release(v->prev[k]);
    }
    fx_common_release(v->ghost);
    fx_common_release(v->scratch);
    free(v);
}

int fx_vapor_copy(fx_vapor_t *v, const uint8_t *px, uint8_t *out,
                  int decay, int faint, int streak, int dir)
{
    if (v == NULL || px == NULL || out == NULL)
        return -1;
    if (fx_common_lock() != 0)
        return -1;
    if (fx_stream_ensure() != 0) {
        fx_common_unlock();
        return -1;
    }
    void *src = fx_common_new_buffer_bytes(px, v->nbytes);
    void *dst = fx_common_new_buffer(v->nbytes);
    if (src == NULL || dst == NULL) {
        fx_common_release(src);
        fx_common_release(dst);
        fx_common_unlock();
        return -1;
    }
    int cur = v->cur, nxt = 1 - cur;
    int rc = -1;
    @autoreleasepool {
        void *cb = fx_common_command_buffer(fx_common_queue());
        void *enc = (cb != NULL) ? fx_common_compute_encoder(cb) : NULL;
        if (cb != NULL && enc != NULL) {
            id<MTLComputeCommandEncoder> e = (id<MTLComputeCommandEncoder>)enc;
            if (streak > 0) {
                struct { int w; int h; int streak; int dir; } sp;
                sp.w = v->w; sp.h = v->h; sp.streak = streak; sp.dir = dir;
                [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_streak];
                [e setBuffer:v->trail[cur] offset:0 atIndex:0];
                [e setBuffer:v->ghost offset:0 atIndex:1];
                [e setBuffer:v->scratch offset:0 atIndex:2];
                [e setBytes:&sp length:sizeof(sp) atIndex:3];
                fx_common_dispatch_1d(enc, (unsigned int)v->h, 256);
            }
            {
                struct { int faint; } cp;
                cp.faint = faint;
                [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_composite];
                [e setBuffer:src offset:0 atIndex:0];
                [e setBuffer:streak > 0 ? v->ghost : v->trail[cur] offset:0 atIndex:1];
                [e setBuffer:dst offset:0 atIndex:2];
                [e setBytes:&cp length:sizeof(cp) atIndex:3];
                fx_common_dispatch_1d(enc, (unsigned int)v->nbytes, 256);
            }
            {
                struct { int w; int h; int decay; } up;
                up.w = v->w; up.h = v->h; up.decay = decay;
                [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_update];
                [e setBuffer:src offset:0 atIndex:0];
                [e setBuffer:v->trail[cur] offset:0 atIndex:1];
                [e setBuffer:v->prev[cur] offset:0 atIndex:2];
                [e setBuffer:v->trail[nxt] offset:0 atIndex:3];
                [e setBuffer:v->prev[nxt] offset:0 atIndex:4];
                [e setBytes:&up length:sizeof(up) atIndex:5];
                fx_common_dispatch_1d(enc, (unsigned int)(v->w * v->h), 256);
            }
            fx_common_end_encoding(enc);
            rc = fx_common_commit_wait(cb);
        }
        if (rc == 0) {
            const void *contents = fx_common_buffer_contents(dst);
            if (contents == NULL)
                rc = -1;
            else
                memcpy(out, contents, v->nbytes);
        }
    }
    fx_common_release(src);
    fx_common_release(dst);
    if (rc == 0)
        v->cur = nxt; /* only advance state on success */
    fx_common_unlock();
    return rc;
}
