/* fx_vhs.m — Metal kernels for the VHS effects (see fx_vhs.h).
 *
 * Bleed, lumar, rainbow and wow. Every kernel reads a
 * full-frame (or per-row, via the snapshot buffer) snapshot and
 * writes a fresh destination buffer, mirroring the CPU row/full-frame
 * snapshot semantics of core/vhs.c (in the old CPU program) so in-place writes never race.
 *
 * Float matching follows core/metal_fx.m and core/fx_crt.m:
 * expression-for-expression mirrors of core/vhs.c (in the old CPU program), explicit fma
 * where the CPU contracts a product into a sum, fx_div
 * (integer-exact, correctly rounded) for every division, fx_sinf /
 * fx_cosf (range reduction + Taylor polynomial) for sinf/cosf, and
 * host precomputed divisions (step, row_ph/time_ph, wow angle) with
 * C float division. All kernels are compiled lazily by
 * fx_vhs_ensure() on first use — never at start-up.
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <stddef.h>
#include <string.h>

#include "fx_common.h"
#include "fx_vhs.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc23-extensions"
static const unsigned char kFxVhsMSL[] = {
#embed "fx_vhs.metal"
    , 0
};
#pragma clang diagnostic pop

const char *fx_vhs_msl(void)
{
    return (const char *)kFxVhsMSL;
}

static void *g_pipe_bleed = NULL;
static void *g_pipe_luma_ring = NULL;
static void *g_pipe_rainbow = NULL;
static void *g_pipe_wow = NULL;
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
    void *library = NULL;
    if (fx_common_compile_library(fx_vhs_msl(), "fx_vhs", &library) != 0) {
        g_state = -1;
        fx_common_unlock();
        return -1;
    }
    int rc = 0;
    rc |= fx_common_make_pipeline(library, "fx_vhs_bleed", &g_pipe_bleed);
    rc |= fx_common_make_pipeline(library, "fx_vhs_luma_ring", &g_pipe_luma_ring);
    rc |= fx_common_make_pipeline(library, "fx_vhs_rainbow_phase", &g_pipe_rainbow);
    rc |= fx_common_make_pipeline(library, "fx_vhs_tape_wow", &g_pipe_wow);
    fx_common_release(library);
    if (rc != 0) {
        fx_common_release(g_pipe_bleed);     g_pipe_bleed = NULL;
        fx_common_release(g_pipe_luma_ring); g_pipe_luma_ring = NULL;
        fx_common_release(g_pipe_rainbow);   g_pipe_rainbow = NULL;
        fx_common_release(g_pipe_wow);       g_pipe_wow = NULL;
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
    fx_common_release(g_pipe_bleed);     g_pipe_bleed = NULL;
    fx_common_release(g_pipe_luma_ring); g_pipe_luma_ring = NULL;
    fx_common_release(g_pipe_rainbow);   g_pipe_rainbow = NULL;
    fx_common_release(g_pipe_wow);       g_pipe_wow = NULL;
    g_state = 0;
    fx_common_unlock();
}

static int fx_vhs_valid(const uint8_t *pixels, int width, int height,
                        int stride, const void *params)
{
    return pixels != NULL && width > 0 && height > 0 &&
           stride >= width * 3 && params != NULL;
}

static float fx_vhs_clamp01(float v)
{
    if (v < 0.0f) v = 0.0f;
    if (v > 1.0f) v = 1.0f;
    return v;
}

static float fx_vhs_clamp02(float v)
{
    if (v < 0.0f) v = 0.0f;
    if (v > 2.0f) v = 2.0f;
    return v;
}

/* Dispatch a sampling kernel: buffer 0 is a snapshot of the input,
 * buffer 1 is a fresh destination, params at buffer 2. Caller holds
 * fx_common_lock() and fx_vhs_ensure() has succeeded. Buffer
 * untouched on failure. */
static int fx_vhs_dispatch_src_dst(void *pipe, const void *params,
                                   size_t param_len, uint8_t *pixels,
                                   int width, int height, int stride)
{
    if (pipe == NULL || fx_common_queue() == NULL)
        return -1;
    size_t buf_bytes = (size_t)height * (size_t)stride;
    void *src = fx_common_new_buffer_bytes(pixels, buf_bytes);
    void *dst = fx_common_new_buffer(buf_bytes);
    if (src == NULL || dst == NULL) {
        fx_common_release(src);
        fx_common_release(dst);
        return -1;
    }
    int rc = -1;
    @autoreleasepool {
        void *cb = fx_common_command_buffer(fx_common_queue());
        void *enc = (cb != NULL) ? fx_common_compute_encoder(cb) : NULL;
        if (cb != NULL && enc != NULL) {
            [(id<MTLComputeCommandEncoder>)enc
                setComputePipelineState:(id<MTLComputePipelineState>)pipe];
            [(id<MTLComputeCommandEncoder>)enc setBuffer:src offset:0 atIndex:0];
            [(id<MTLComputeCommandEncoder>)enc setBuffer:dst offset:0 atIndex:1];
            [(id<MTLComputeCommandEncoder>)enc setBytes:params length:param_len atIndex:2];
            fx_common_dispatch_1d(enc, (unsigned int)(width * height), 256);
            fx_common_end_encoding(enc);
            rc = fx_common_commit_wait(cb);
        }
        if (rc == 0) {
            const void *contents = fx_common_buffer_contents(dst);
            if (contents == NULL)
                rc = -1;
            else
                memcpy(pixels, contents, buf_bytes);
        }
    }
    fx_common_release(src);
    fx_common_release(dst);
    return rc;
}

int fx_vhs_chroma_bleed(uint8_t *pixels, int width, int height, int stride,
                        const vhs_chroma_bleed_params_t *params, int frame)
{
    (void)frame;
    if (!fx_vhs_valid(pixels, width, height, stride, params))
        return -1;
    if (params->radius < 0)
        return 0;
    if (params->radius == 0)
        return 0;
    float amount = fx_vhs_clamp01(params->amount);
    if (amount == 0.0f)
        return 0;
    struct { float shift; int w; int h; int stride; } p;
    p.shift = (float)params->radius * amount;
    p.w = width; p.h = height; p.stride = stride;
    if (fx_common_lock() != 0)
        return -1;
    if (fx_vhs_ensure() != 0) {
        fx_common_unlock();
        return -1;
    }
    int rc = fx_vhs_dispatch_src_dst(g_pipe_bleed, &p, sizeof(p),
                                     pixels, width, height, stride);
    fx_common_unlock();
    return rc;
}

int fx_vhs_luma_ring(uint8_t *pixels, int width, int height, int stride,
                     const vhs_luma_ring_params_t *params, int frame)
{
    (void)frame;
    if (!fx_vhs_valid(pixels, width, height, stride, params))
        return -1;
    if (params->wavelength < 2)
        return 0;
    float amount = fx_vhs_clamp02(params->amount);
    if (amount == 0.0f)
        return 0;
    struct { float amount; float step; int w; int h; int stride; } p;
    /* Host float division is correctly rounded, matching fx_div. */
    p.step = 2.0f * 3.14159265358979323846f / (float)params->wavelength;
    p.amount = amount;
    p.w = width; p.h = height; p.stride = stride;
    if (fx_common_lock() != 0)
        return -1;
    if (fx_vhs_ensure() != 0) {
        fx_common_unlock();
        return -1;
    }
    int rc = fx_vhs_dispatch_src_dst(g_pipe_luma_ring, &p, sizeof(p),
                                     pixels, width, height, stride);
    fx_common_unlock();
    return rc;
}

int fx_vhs_rainbow_phase(uint8_t *pixels, int width, int height, int stride,
                         const vhs_rainbow_params_t *params, int frame)
{
    if (!fx_vhs_valid(pixels, width, height, stride, params))
        return -1;
    if (params->period_y < 2 || params->period_t < 2)
        return 0;
    float amount = fx_vhs_clamp02(params->amount);
    if (amount == 0.0f)
        return 0;
    struct { float amount; float row_ph; float time_ph; float frame_abs; int w; int h; int stride; } p;
    /* Host float division is correctly rounded, matching fx_div. */
    p.row_ph = 2.0f * 3.14159265358979323846f / (float)params->period_y;
    p.time_ph = 2.0f * 3.14159265358979323846f / (float)params->period_t;
    p.frame_abs = (float)(frame >= 0 ? frame : -frame);
    p.amount = amount;
    p.w = width; p.h = height; p.stride = stride;
    if (fx_common_lock() != 0)
        return -1;
    if (fx_vhs_ensure() != 0) {
        fx_common_unlock();
        return -1;
    }
    int rc = fx_vhs_dispatch_src_dst(g_pipe_rainbow, &p, sizeof(p),
                                     pixels, width, height, stride);
    fx_common_unlock();
    return rc;
}

int fx_vhs_tape_wow(uint8_t *pixels, int width, int height, int stride,
                    const vhs_tape_wow_params_t *params, int frame)
{
    if (!fx_vhs_valid(pixels, width, height, stride, params))
        return -1;
    if (params->amplitude < 0 || params->period < 2)
        return 0;
    if (params->amplitude == 0)
        return 0;
    struct { float angle; int amplitude; int w; int h; int stride; } p;
    /* Host float division is correctly rounded, matching fx_div;
     * the sine itself is fx_sinf in the kernel. */
    float fr = (float)(frame >= 0 ? frame : -frame);
    p.angle = 2.0f * 3.14159265358979323846f * fr / (float)params->period;
    p.amplitude = params->amplitude;
    p.w = width; p.h = height; p.stride = stride;
    if (fx_common_lock() != 0)
        return -1;
    if (fx_vhs_ensure() != 0) {
        fx_common_unlock();
        return -1;
    }
    int rc = fx_vhs_dispatch_src_dst(g_pipe_wow, &p, sizeof(p),
                                     pixels, width, height, stride);
    fx_common_unlock();
    return rc;
}
