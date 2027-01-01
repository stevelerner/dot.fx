/* fx_crt.m — Metal kernels for the CRT effects (see fx_crt.h).
 *
 * Scanlines, shadow mask (grille/slot/triad), vignette
 * and overscan are pure per-pixel ops (kernel reads/writes the same
 * pixel in place). Barrel samples bilinearly from a full-frame
 * snapshot buffer, and bloom is a separable box blur: a gate +
 * horizontal pass into an intermediate buffer, then a vertical pass
 * that blends over the snapshot.
 *
 * Float matching follows core/metal_fx.m: expression-for-expression
 * mirrors of core/crt.c (in the old CPU program), explicit fma where the CPU contracts a
 * product into a sum, fx_div (integer-exact, correctly rounded)
 * for every division, crsqrt for sqrt, and fx_cosf for cosf (range
 * reduction + Taylor polynomial, as fx_sinf does for sin). Geometry
 * and reciprocals (barrel z / inv_h2*, bloom cutoff / inv_span) are
 * precomputed on the host with C float division. All kernels are
 * compiled lazily by fx_crt_ensure() on first use — never at
 * start-up.
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <stddef.h>
#include <string.h>

#include "fx_common.h"
#include "fx_crt.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc23-extensions"
static const unsigned char kFxCrtMSL[] = {
#embed "fx_crt.metal"
    , 0
};
#pragma clang diagnostic pop

const char *fx_crt_msl(void)
{
    return (const char *)kFxCrtMSL;
}

static void *g_pipe_scanlines = NULL;
static void *g_pipe_mask = NULL;
static void *g_pipe_vignette = NULL;
static void *g_pipe_overscan = NULL;
static void *g_pipe_barrel = NULL;
static void *g_pipe_bloom_h = NULL;
static void *g_pipe_bloom_v = NULL;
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
    void *library = NULL;
    if (fx_common_compile_library(fx_crt_msl(), "fx_crt", &library) != 0) {
        g_state = -1;
        fx_common_unlock();
        return -1;
    }
    int rc = 0;
    rc |= fx_common_make_pipeline(library, "fx_crt_scanlines", &g_pipe_scanlines);
    rc |= fx_common_make_pipeline(library, "fx_crt_mask", &g_pipe_mask);
    rc |= fx_common_make_pipeline(library, "fx_crt_vignette", &g_pipe_vignette);
    rc |= fx_common_make_pipeline(library, "fx_crt_overscan", &g_pipe_overscan);
    rc |= fx_common_make_pipeline(library, "fx_crt_barrel", &g_pipe_barrel);
    rc |= fx_common_make_pipeline(library, "fx_crt_bloom_h", &g_pipe_bloom_h);
    rc |= fx_common_make_pipeline(library, "fx_crt_bloom_v", &g_pipe_bloom_v);
    fx_common_release(library);
    if (rc != 0) {
        fx_common_release(g_pipe_scanlines); g_pipe_scanlines = NULL;
        fx_common_release(g_pipe_mask);      g_pipe_mask = NULL;
        fx_common_release(g_pipe_vignette);  g_pipe_vignette = NULL;
        fx_common_release(g_pipe_overscan);  g_pipe_overscan = NULL;
        fx_common_release(g_pipe_barrel);    g_pipe_barrel = NULL;
        fx_common_release(g_pipe_bloom_h);   g_pipe_bloom_h = NULL;
        fx_common_release(g_pipe_bloom_v);   g_pipe_bloom_v = NULL;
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
    fx_common_release(g_pipe_scanlines); g_pipe_scanlines = NULL;
    fx_common_release(g_pipe_mask);      g_pipe_mask = NULL;
    fx_common_release(g_pipe_vignette);  g_pipe_vignette = NULL;
    fx_common_release(g_pipe_overscan);  g_pipe_overscan = NULL;
    fx_common_release(g_pipe_barrel);    g_pipe_barrel = NULL;
    fx_common_release(g_pipe_bloom_h);   g_pipe_bloom_h = NULL;
    fx_common_release(g_pipe_bloom_v);   g_pipe_bloom_v = NULL;
    g_state = 0;
    fx_common_unlock();
}

static int fx_crt_valid(const uint8_t *pixels, int width, int height,
                        int stride, const void *params)
{
    return pixels != NULL && width > 0 && height > 0 &&
           stride >= width * 3 && params != NULL;
}

/* Dispatch one per-pixel kernel in place on a copy of the whole
 * stride-padded buffer (padding bytes are untouched by the kernel
 * and copied back verbatim). Caller holds fx_common_lock() and
 * fx_crt_ensure() has succeeded. Buffer untouched on failure. */
static int fx_crt_dispatch(void *pipe, const void *params, size_t param_len,
                           uint8_t *pixels, int width, int height, int stride)
{
    if (pipe == NULL || fx_common_queue() == NULL)
        return -1;
    size_t buf_bytes = (size_t)height * (size_t)stride;
    void *buffer = fx_common_new_buffer_bytes(pixels, buf_bytes);
    if (buffer == NULL)
        return -1;
    int rc = -1;
    @autoreleasepool {
        void *cb = fx_common_command_buffer(fx_common_queue());
        void *enc = (cb != NULL) ? fx_common_compute_encoder(cb) : NULL;
        if (cb != NULL && enc != NULL) {
            [(id<MTLComputeCommandEncoder>)enc
                setComputePipelineState:(id<MTLComputePipelineState>)pipe];
            [(id<MTLComputeCommandEncoder>)enc setBuffer:buffer offset:0 atIndex:0];
            [(id<MTLComputeCommandEncoder>)enc setBytes:params length:param_len atIndex:1];
            fx_common_dispatch_1d(enc, (unsigned int)(width * height), 256);
            fx_common_end_encoding(enc);
            rc = fx_common_commit_wait(cb);
        }
        if (rc == 0) {
            const void *contents = fx_common_buffer_contents(buffer);
            if (contents == NULL)
                rc = -1;
            else
                memcpy(pixels, contents, buf_bytes);
        }
    }
    fx_common_release(buffer);
    return rc;
}

static float fx_crt_clamp01(float v)
{
    if (v < 0.0f) v = 0.0f;
    if (v > 1.0f) v = 1.0f;
    return v;
}

int fx_crt_scanlines(uint8_t *pixels, int width, int height, int stride,
                     const crt_scanlines_params_t *params, int frame)
{
    (void)frame;
    if (!fx_crt_valid(pixels, width, height, stride, params))
        return -1;
    if (params->period < 2)
        return 0;
    struct { float intensity; int period; int offset; int w; int h; int stride; } p;
    p.intensity = fx_crt_clamp01(params->intensity);
    p.period = params->period;
    p.offset = params->offset;
    p.w = width; p.h = height; p.stride = stride;
    if (fx_common_lock() != 0)
        return -1;
    if (fx_crt_ensure() != 0) {
        fx_common_unlock();
        return -1;
    }
    int rc = fx_crt_dispatch(g_pipe_scanlines, &p, sizeof(p),
                             pixels, width, height, stride);
    fx_common_unlock();
    return rc;
}

int fx_crt_shadow_mask(uint8_t *pixels, int width, int height, int stride,
                       const crt_shadow_mask_params_t *params, int frame)
{
    (void)frame;
    if (!fx_crt_valid(pixels, width, height, stride, params))
        return -1;
    if (params->pitch < 1)
        return 0;
    float intensity = fx_crt_clamp01(params->intensity);
    if (intensity == 0.0f)
        return 0;
    struct { int type; float intensity; int pitch; int w; int h; int stride; } p;
    p.type = (int)params->type;
    p.intensity = intensity;
    p.pitch = params->pitch;
    p.w = width; p.h = height; p.stride = stride;
    if (fx_common_lock() != 0)
        return -1;
    if (fx_crt_ensure() != 0) {
        fx_common_unlock();
        return -1;
    }
    int rc = fx_crt_dispatch(g_pipe_mask, &p, sizeof(p),
                             pixels, width, height, stride);
    fx_common_unlock();
    return rc;
}

int fx_crt_vignette(uint8_t *pixels, int width, int height, int stride,
                    const crt_vignette_params_t *params, int frame)
{
    (void)frame;
    if (!fx_crt_valid(pixels, width, height, stride, params))
        return -1;
    float amount = fx_crt_clamp01(params->amount);
    if (amount == 0.0f)
        return 0;
    struct { float cx; float cy; float inv_h2x2; float inv_h2y2; float amount; int w; int h; int stride; } p;
    /* Host float division is correctly rounded, matching fx_div. */
    p.cx = (float)(width - 1) * 0.5f;
    p.cy = (float)(height - 1) * 0.5f;
    p.inv_h2x2 = 4.0f / ((float)width * (float)width);
    p.inv_h2y2 = 4.0f / ((float)height * (float)height);
    p.amount = amount;
    p.w = width; p.h = height; p.stride = stride;
    if (fx_common_lock() != 0)
        return -1;
    if (fx_crt_ensure() != 0) {
        fx_common_unlock();
        return -1;
    }
    int rc = fx_crt_dispatch(g_pipe_vignette, &p, sizeof(p),
                             pixels, width, height, stride);
    fx_common_unlock();
    return rc;
}

int fx_crt_overscan(uint8_t *pixels, int width, int height, int stride,
                    const crt_overscan_params_t *params, int frame)
{
    (void)frame;
    if (!fx_crt_valid(pixels, width, height, stride, params))
        return -1;
    if (params->radius < 0 || params->margin < 0)
        return 0;
    if (params->radius == 0 && params->margin == 0)
        return 0;
    struct { float cx; float cy; float hx; float hy; int radius; int w; int h; int stride; } p;
    p.cx = (float)(width - 1) * 0.5f;
    p.cy = (float)(height - 1) * 0.5f;
    p.hx = (float)(width - 1) * 0.5f - (float)params->margin;
    p.hy = (float)(height - 1) * 0.5f - (float)params->margin;
    p.radius = params->radius;
    p.w = width; p.h = height; p.stride = stride;
    if (fx_common_lock() != 0)
        return -1;
    if (fx_crt_ensure() != 0) {
        fx_common_unlock();
        return -1;
    }
    int rc = fx_crt_dispatch(g_pipe_overscan, &p, sizeof(p),
                             pixels, width, height, stride);
    fx_common_unlock();
    return rc;
}

static float fx_crt_clamp02(float v)
{
    if (v < 0.0f) v = 0.0f;
    if (v > 2.0f) v = 2.0f;
    return v;
}

/* Dispatch a sampling kernel: buffer 0 is a snapshot of the input,
 * buffer 1 is a fresh destination, params at buffer 2. Caller holds
 * fx_common_lock() and fx_crt_ensure() has succeeded. Buffer
 * untouched on failure. */
static int fx_crt_dispatch_src_dst(void *pipe, const void *params,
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

int fx_crt_barrel(uint8_t *pixels, int width, int height, int stride,
                  const crt_barrel_params_t *params, int frame)
{
    (void)frame;
    if (!fx_crt_valid(pixels, width, height, stride, params))
        return -1;
    float amount = fx_crt_clamp01(params->amount);
    if (amount == 0.0f)
        return 0;
    float zoom = fx_crt_clamp01(params->zoom);
    struct { float cx; float cy; float inv_h2x2; float inv_h2y2; float z; float amount; int w; int h; int stride; } p;
    /* Host float division is correctly rounded, matching fx_div. */
    p.z = 1.0f / (1.0f + amount * zoom);
    p.cx = (float)(width - 1) * 0.5f;
    p.cy = (float)(height - 1) * 0.5f;
    float h2x = (float)width * 0.5f;
    float h2y = (float)height * 0.5f;
    p.inv_h2x2 = 1.0f / (h2x * h2x);
    p.inv_h2y2 = 1.0f / (h2y * h2y);
    p.amount = amount;
    p.w = width; p.h = height; p.stride = stride;
    if (fx_common_lock() != 0)
        return -1;
    if (fx_crt_ensure() != 0) {
        fx_common_unlock();
        return -1;
    }
    int rc = fx_crt_dispatch_src_dst(g_pipe_barrel, &p, sizeof(p),
                                     pixels, width, height, stride);
    fx_common_unlock();
    return rc;
}

int fx_crt_bloom(uint8_t *pixels, int width, int height, int stride,
                 const crt_bloom_params_t *params, int frame)
{
    (void)frame;
    if (!fx_crt_valid(pixels, width, height, stride, params))
        return -1;
    if (params->radius < 0 || params->radius == 0)
        return 0;
    float amount = fx_crt_clamp02(params->amount);
    if (amount == 0.0f)
        return 0;
    float threshold = fx_crt_clamp01(params->threshold);
    struct { float amount; float cutoff; float inv_span; int radius; int w; int h; int stride; } p;
    p.cutoff = 255.0f * threshold;
    if (p.cutoff >= 255.0f)
        return 0;
    p.inv_span = 1.0f / (255.0f - p.cutoff);
    p.amount = amount;
    p.radius = params->radius;
    p.w = width; p.h = height; p.stride = stride;
    if (fx_common_lock() != 0)
        return -1;
    if (fx_crt_ensure() != 0) {
        fx_common_unlock();
        return -1;
    }
    int rc = -1;
    if (g_pipe_bloom_h != NULL && g_pipe_bloom_v != NULL &&
        fx_common_queue() != NULL) {
        size_t buf_bytes = (size_t)height * (size_t)stride;
        void *src = fx_common_new_buffer_bytes(pixels, buf_bytes);
        void *horiz = fx_common_new_buffer(buf_bytes);
        void *dst = fx_common_new_buffer(buf_bytes);
        if (src != NULL && horiz != NULL && dst != NULL) {
            @autoreleasepool {
                void *cb = fx_common_command_buffer(fx_common_queue());
                if (cb != NULL) {
                    void *enc = fx_common_compute_encoder(cb);
                    if (enc != NULL) {
                        [(id<MTLComputeCommandEncoder>)enc
                            setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_bloom_h];
                        [(id<MTLComputeCommandEncoder>)enc setBuffer:src offset:0 atIndex:0];
                        [(id<MTLComputeCommandEncoder>)enc setBuffer:horiz offset:0 atIndex:1];
                        [(id<MTLComputeCommandEncoder>)enc setBytes:&p length:sizeof(p) atIndex:2];
                        fx_common_dispatch_1d(enc, (unsigned int)(width * height), 256);
                        fx_common_end_encoding(enc);
                    }
                    enc = fx_common_compute_encoder(cb);
                    if (enc != NULL) {
                        [(id<MTLComputeCommandEncoder>)enc
                            setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_bloom_v];
                        [(id<MTLComputeCommandEncoder>)enc setBuffer:src offset:0 atIndex:0];
                        [(id<MTLComputeCommandEncoder>)enc setBuffer:horiz offset:0 atIndex:1];
                        [(id<MTLComputeCommandEncoder>)enc setBuffer:dst offset:0 atIndex:2];
                        [(id<MTLComputeCommandEncoder>)enc setBytes:&p length:sizeof(p) atIndex:3];
                        fx_common_dispatch_1d(enc, (unsigned int)(width * height), 256);
                        fx_common_end_encoding(enc);
                    }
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
        }
        fx_common_release(src);
        fx_common_release(horiz);
        fx_common_release(dst);
    }
    fx_common_unlock();
    return rc;
}
