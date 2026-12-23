/* fx_vhs.m — Metal kernels for the VHS effects (see fx_vhs.h).
 *
 * Batch 4: bleed, lumar, rainbow and wow. Every kernel reads a
 * full-frame (or per-row, via the snapshot buffer) snapshot and
 * writes a fresh destination buffer, mirroring the CPU row/full-frame
 * snapshot semantics of core/vhs.c so in-place writes never race.
 *
 * Float matching follows core/metal_fx.m and core/fx_crt.m:
 * expression-for-expression mirrors of core/vhs.c, explicit fma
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

const char *fx_vhs_msl(void)
{
    return
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "uint8_t fx_fromf(float v) {\n"
    "    if (v < 0.0f) v = 0.0f;\n"
    "    if (v > 255.0f) v = 255.0f;\n"
    "    return uint8_t(v + 0.5f);\n"
    "}\n"
    "/* Integer-exact correctly-rounded division: mirror of fx_div in\n"
    " * core/metal_fx.m (GPU '/' is reciprocal-multiply). Assumes normal\n"
    " * finite x, y (true at all call sites). */\n"
    "float fx_div(float x, float y) {\n"
    "    uint32_t ux = __builtin_bit_cast(uint32_t, x);\n"
    "    uint32_t uy = __builtin_bit_cast(uint32_t, y);\n"
    "    uint32_t neg = (ux ^ uy) >> 31;\n"
    "    uint32_t ax = ux & 0x7FFFFFFFu, ay = uy & 0x7FFFFFFFu;\n"
    "    if (ax == 0u) return neg ? -0.0f : 0.0f;\n"
    "    uint32_t ex = (ax >> 23) & 0xFFu, ey = (ay >> 23) & 0xFFu;\n"
    "    if (ex == 0u || ey == 0u) return x / y;\n"
    "    uint32_t mx = (ax & 0x7FFFFFu) | 0x800000u;\n"
    "    uint32_t my = (ay & 0x7FFFFFu) | 0x800000u;\n"
    "    uint32_t k = (mx < my) ? 24u : 23u;\n"
    "    uint64_t A = (uint64_t)mx << k;\n"
    "    uint64_t Q = A / my;\n"
    "    uint64_t R = A % my;\n"
    "    if (2u * R > my || (2u * R == my && (Q & 1u))) Q++;\n"
    "    int64_t E = (int64_t)ex - (int64_t)ey - (int64_t)(k - 23u) + 127;\n"
    "    if (Q == ((uint64_t)1u << 24)) { Q = (uint64_t)1u << 23; E++; }\n"
    "    if (E < 1 || E > 255) return x / y;\n"
    "    uint32_t b = (uint32_t)(neg << 31) | ((uint32_t)E << 23) | (uint32_t)(Q & 0x7FFFFFu);\n"
    "    return __builtin_bit_cast(float, b);\n"
    "}\n"
    /* sin: range reduction to [-pi, pi] (as fx_sinf in core/metal_fx.m)
     * + Taylor polynomial in r^2 through r^17. The r^9 truncation in
     * metal_fx.m errs ~0.008 at |r|~pi, shifting wow by up to 0.13 px
     * at amplitude 16 and failing class B; extended here only. */
    "float fx_sinf(float x) {\n"
    "    float k = rint(x * 0.1591549431f);\n"
    "    float r = x - k * 6.2831853072f;\n"
    "    float r2 = r * r;\n"
    "    return r * (1.0f + r2 * (-0.1666666716f +\n"
    "                            r2 * (0.0083333339f +\n"
    "                            r2 * (-0.0001984127f +\n"
    "                            r2 * (0.0000027557f +\n"
    "                            r2 * (-0.0000000250521f +\n"
    "                            r2 * (0.00000000016059f +\n"
    "                            r2 * (-0.00000000000076472f +\n"
    "                            r2 * (0.0000000000000028117f +\n"
    "                            r2 * (-0.0000000000000000082206f +\n"
    "                            r2 * 0.00000000000000000001957f))))))))));\n"
    "}\n"
    "/* cos: range reduction to [-pi, pi] (as fx_sinf) + Taylor\n"
    " * polynomial in r^2, as fx_cosf in core/fx_crt.m. */\n"
    "float fx_cosf(float x) {\n"
    "    float k = rint(x * 0.1591549431f);\n"
    "    float r = x - k * 6.2831853072f;\n"
    "    float r2 = r * r;\n"
    "    return 1.0f + r2 * (-0.5f + r2 * (0.0416666667f + r2 * (-0.0013888889f + r2 * (0.0000248015873f + r2 * (-0.000000275573f + r2 * (0.0000000020876757f + r2 * (-0.00000000001147f + r2 * 0.00000000000004779f)))))));\n"
    "}\n"
    "/* Bilinear horizontal sample of one channel from a row snapshot,\n"
    " * clamped at row ends. Mirror of vhs_row_sample in core/vhs.c:\n"
    " * the (1-fx)*a + fx*b sum contracts to fma(fx, b, (1-fx)*a). */\n"
    "float vhs_row_sample(device const uint8_t *row, int width, float xf, int ch) {\n"
    "    if (xf < 0.0f) xf = 0.0f;\n"
    "    if (xf > (float)(width - 1)) xf = (float)(width - 1);\n"
    "    int x0 = (int)xf;\n"
    "    float fx = xf - (float)x0;\n"
    "    int x1 = x0 + 1;\n"
    "    if (x1 >= width) { x1 = width - 1; fx = 0.0f; }\n"
    "    return fma(fx, (float)row[x1 * 3 + ch], (1.0f - fx) * (float)row[x0 * 3 + ch]);\n"
    "}\n"
    "/* Row luma, fma chain as in fx_crt bloom (same expression in\n"
    " * core/vhs.c). */\n"
    "float vhs_luma(device const uint8_t *row, int ix) {\n"
    "    device const uint8_t *q = row + ix * 3;\n"
    "    return fma(0.114f, (float)q[2], fma(0.299f, (float)q[0], 0.587f * (float)q[1]));\n"
    "}\n"
    "struct BleedP { float shift; int w; int h; int stride; };\n"
    "kernel void fx_vhs_bleed(device const uint8_t *src [[buffer(0)]],\n"
    "                         device uint8_t *dst [[buffer(1)]],\n"
    "                         constant BleedP &p [[buffer(2)]],\n"
    "                         uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.w * p.h) return;\n"
    "    int x = (int)tid % p.w;\n"
    "    int y = (int)tid / p.w;\n"
    "    device const uint8_t *srow = src + y * p.stride;\n"
    "    device uint8_t *drow = dst + y * p.stride;\n"
    "    drow[x * 3 + 0] = fx_fromf(vhs_row_sample(srow, p.w, (float)x - p.shift, 0));\n"
    "    drow[x * 3 + 1] = srow[x * 3 + 1];\n"
    "    drow[x * 3 + 2] = fx_fromf(vhs_row_sample(srow, p.w, (float)x + p.shift, 2));\n"
    "}\n"
    "struct LumarP { float amount; float step; int w; int h; int stride; };\n"
    "kernel void fx_vhs_luma_ring(device const uint8_t *src [[buffer(0)]],\n"
    "                             device uint8_t *dst [[buffer(1)]],\n"
    "                             constant LumarP &p [[buffer(2)]],\n"
    "                             uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.w * p.h) return;\n"
    "    int x = (int)tid % p.w;\n"
    "    int y = (int)tid / p.w;\n"
    "    device const uint8_t *srow = src + y * p.stride;\n"
    "    device uint8_t *drow = dst + y * p.stride;\n"
    "    int xm = x > 0 ? x - 1 : x;\n"
    "    int xp = x < p.w - 1 ? x + 1 : x;\n"
    "    float s = fx_div(vhs_luma(srow, xp) - vhs_luma(srow, xm), 255.0f);\n"
    "    if (s > 1.0f) s = 1.0f;\n"
    "    if (s < -1.0f) s = -1.0f;\n"
    "    float dY = p.amount * 192.0f * s * fx_cosf(p.step * (float)x);\n"
    "    drow[x * 3 + 0] = fx_fromf((float)srow[x * 3 + 0] + dY);\n"
    "    drow[x * 3 + 1] = fx_fromf((float)srow[x * 3 + 1] + dY);\n"
    "    drow[x * 3 + 2] = fx_fromf((float)srow[x * 3 + 2] + dY);\n"
    "}\n"
    "struct RainbowP { float amount; float row_ph; float time_ph; float frame_abs; int w; int h; int stride; };\n"
    "kernel void fx_vhs_rainbow_phase(device const uint8_t *src [[buffer(0)]],\n"
    "                                 device uint8_t *dst [[buffer(1)]],\n"
    "                                 constant RainbowP &p [[buffer(2)]],\n"
    "                                 uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.w * p.h) return;\n"
    "    int x = (int)tid % p.w;\n"
    "    int y = (int)tid / p.w;\n"
    "    device const uint8_t *srow = src + y * p.stride;\n"
    "    device uint8_t *drow = dst + y * p.stride;\n"
    "    float cosph = fx_cosf(fma(p.time_ph, p.frame_abs, p.row_ph * (float)y));\n"
    "    int xm = x > 0 ? x - 1 : x;\n"
    "    int xp = x < p.w - 1 ? x + 1 : x;\n"
    "    float s = fx_div(vhs_luma(srow, xp) - vhs_luma(srow, xm), 255.0f);\n"
    "    if (s > 1.0f) s = 1.0f;\n"
    "    if (s < -1.0f) s = -1.0f;\n"
    "    float d = 8.0f * p.amount * s * cosph;\n"
    "    drow[x * 3 + 0] = fx_fromf(vhs_row_sample(srow, p.w, (float)x - d, 0));\n"
    "    drow[x * 3 + 1] = srow[x * 3 + 1];\n"
    "    drow[x * 3 + 2] = fx_fromf(vhs_row_sample(srow, p.w, (float)x + d, 2));\n"
    "}\n"
    "struct WowP { float angle; int amplitude; int w; int h; int stride; };\n"
    "kernel void fx_vhs_tape_wow(device const uint8_t *src [[buffer(0)]],\n"
    "                            device uint8_t *dst [[buffer(1)]],\n"
    "                            constant WowP &p [[buffer(2)]],\n"
    "                            uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.w * p.h) return;\n"
    "    int x = (int)tid % p.w;\n"
    "    int y = (int)tid / p.w;\n"
    "    float dy = (float)p.amplitude * fx_sinf(p.angle);\n"
    "    float fy = (float)y - dy;\n"
    "    int y0 = (int)fy;\n"
    "    float fyf = fy - (float)y0;\n"
    "    if (fyf < 0.0f) { y0--; fyf = 1.0f + fyf; }\n"
    "    y0 %= p.h;\n"
    "    if (y0 < 0) y0 += p.h;\n"
    "    int y1 = (y0 + 1) % p.h;\n"
    "    device const uint8_t *r0 = src + y0 * p.stride;\n"
    "    device const uint8_t *r1 = src + y1 * p.stride;\n"
    "    device uint8_t *drow = dst + y * p.stride;\n"
    "    for (int ch = 0; ch < 3; ch++) {\n"
    "        float v = fma(fyf, (float)r1[x * 3 + ch], (1.0f - fyf) * (float)r0[x * 3 + ch]);\n"
    "        drow[x * 3 + ch] = fx_fromf(v);\n"
    "    }\n"
    "}\n";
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
