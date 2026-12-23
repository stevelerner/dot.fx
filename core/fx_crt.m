/* fx_crt.m — Metal kernels for the CRT effects (see fx_crt.h).
 *
 * Batches 2-3: scanlines, shadow mask (grille/slot/triad), vignette
 * and overscan are pure per-pixel ops (kernel reads/writes the same
 * pixel in place). Barrel samples bilinearly from a full-frame
 * snapshot buffer, and bloom is a separable box blur: a gate +
 * horizontal pass into an intermediate buffer, then a vertical pass
 * that blends over the snapshot.
 *
 * Float matching follows core/metal_fx.m: expression-for-expression
 * mirrors of core/crt.c, explicit fma where the CPU contracts a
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

const char *fx_crt_msl(void)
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
    "/* One Newton pass with an exact fma residual: bit-exact vs the\n"
    " * CPU's fsqrt (mirror of crsqrt in core/metal_fx.m). */\n"
    "float crsqrt(float x) {\n"
    "    if (x <= 0.0f) return 0.0f;\n"
    "    float r = sqrt(x);\n"
    "    return r + fx_div(fma(-r, r, x), 2.0f * r);\n"
    "}\n"
    "/* cos: range reduction to [-pi, pi] (as fx_sinf) + Taylor\n"
    " * polynomial in r^2 through r^12. */\n"
    "float fx_cosf(float x) {\n"
    "    float k = rint(x * 0.1591549431f);\n"
    "    float r = x - k * 6.2831853072f;\n"
    "    float r2 = r * r;\n"
    "    return 1.0f + r2 * (-0.5f + r2 * (0.0416666667f + r2 * (-0.0013888889f + r2 * (0.0000248015873f + r2 * (-0.000000275573f + r2 * (0.0000000020876757f + r2 * (-0.00000000001147f + r2 * 0.00000000000004779f)))))));\n"
    "}\n"
    "struct ScanP { float intensity; int period; int offset; int w; int h; int stride; };\n"
    "struct MaskP { int type; float intensity; int pitch; int w; int h; int stride; };\n"
    "struct VigP { float cx; float cy; float inv_h2x2; float inv_h2y2; float amount; int w; int h; int stride; };\n"
    "struct OverP { float cx; float cy; float hx; float hy; int radius; int w; int h; int stride; };\n"
    "kernel void fx_crt_scanlines(device uint8_t *px [[buffer(0)]],\n"
    "                             constant ScanP &p [[buffer(1)]],\n"
    "                             uint tid [[thread_position_in_grid]]) {\n"
    "    int npix = p.w * p.h;\n"
    "    if ((int)tid >= npix) return;\n"
    "    int x = (int)tid % p.w;\n"
    "    int y = (int)tid / p.w;\n"
    "    int phase = (y + p.offset) % p.period;\n"
    "    if (phase < 0) phase += p.period;\n"
    "    float f = 0.5f * (1.0f + fx_cosf(fx_div(2.0f * 3.14159265f * (float)phase, (float)p.period)));\n"
    "    float gain = 1.0f - fma(p.intensity, (1.0f - f), 0.0f);\n"
    "    int i = y * p.stride + x * 3;\n"
    "    px[i + 0] = fx_fromf((float)px[i + 0] * gain);\n"
    "    px[i + 1] = fx_fromf((float)px[i + 1] * gain);\n"
    "    px[i + 2] = fx_fromf((float)px[i + 2] * gain);\n"
    "}\n"
    "kernel void fx_crt_mask(device uint8_t *px [[buffer(0)]],\n"
    "                        constant MaskP &p [[buffer(1)]],\n"
    "                        uint tid [[thread_position_in_grid]]) {\n"
    "    int npix = p.w * p.h;\n"
    "    if ((int)tid >= npix) return;\n"
    "    int x = (int)tid % p.w;\n"
    "    int y = (int)tid / p.w;\n"
    "    int i = y * p.stride + x * 3;\n"
    "    float dim = 1.0f - p.intensity;\n"
    "    if (p.type == 2) {\n"
    "        float tile_w = (float)(3 * p.pitch);\n"
    "        float tile_h = (float)p.pitch * 1.7320508075688772f;\n"
    "        float tile_w2 = tile_w * 0.5f;\n"
    "        float tile_h2 = tile_h * 0.5f;\n"
    "        float radius = (float)p.pitch * 0.7f;\n"
    "        float radius2 = radius * radius;\n"
    "        const float dx[6] = { 0.0f, 1.0f, 2.0f, 0.5f, 1.5f, 2.5f };\n"
    "        const float dy[6] = { 0.0f, 0.0f, 0.0f, 0.5f, 0.5f, 0.5f };\n"
    "        const int own[6] = { 0, 1, 2, 2, 0, 1 };\n"
    "        float ty = (float)y;\n"
    "        if (tile_h > 0.0f) {\n"
    "            float q = fx_div(ty, tile_h);\n"
    "            ty -= (float)((int)q) * tile_h;\n"
    "        }\n"
    "        if (ty < 0.0f) ty += tile_h;\n"
    "        float tx = (float)x;\n"
    "        if (tile_w > 0.0f) {\n"
    "            float q = fx_div(tx, tile_w);\n"
    "            tx -= (float)((int)q) * tile_w;\n"
    "        }\n"
    "        if (tx < 0.0f) tx += tile_w;\n"
    "        float best = 1e30f;\n"
    "        int best_own = 0;\n"
    "        for (int j = 0; j < 6; j++) {\n"
    "            float ddx = tx - dx[j] * (float)p.pitch;\n"
    "            if (ddx > tile_w2) ddx -= tile_w;\n"
    "            else if (ddx < -tile_w2) ddx += tile_w;\n"
    "            float ddy = ty - dy[j] * (float)p.pitch;\n"
    "            if (ddy > tile_h2) ddy -= tile_h;\n"
    "            else if (ddy < -tile_h2) ddy += tile_h;\n"
    "            float d2 = fma(ddx, ddx, ddy * ddy);\n"
    "            if (d2 < best) { best = d2; best_own = own[j]; }\n"
    "        }\n"
    "        float weight = 0.0f;\n"
    "        if (best < radius2) {\n"
    "            float t = fx_div(best, radius2);\n"
    "            weight = 1.0f - t;\n"
    "        }\n"
    "        float scale = 1.0f - fma(p.intensity, weight, 0.0f);\n"
    "        float w, g, b;\n"
    "        if (best_own == 0) { w = 1.0f; g = scale; b = scale; }\n"
    "        else if (best_own == 1) { w = scale; g = 1.0f; b = scale; }\n"
    "        else { w = scale; g = scale; b = 1.0f; }\n"
    "        px[i + 0] = fx_fromf((float)px[i + 0] * w);\n"
    "        px[i + 1] = fx_fromf((float)px[i + 1] * g);\n"
    "        px[i + 2] = fx_fromf((float)px[i + 2] * b);\n"
    "        return;\n"
    "    }\n"
    "    int own;\n"
    "    if (p.type == 1) {\n"
    "        int rowblock = (y / (p.pitch * 2)) % 2;\n"
    "        own = ((x / p.pitch) + rowblock) % 3;\n"
    "    } else {\n"
    "        own = (x / p.pitch) % 3;\n"
    "    }\n"
    "    float w, g, b;\n"
    "    if (own == 0) { w = 1.0f; g = dim; b = dim; }\n"
    "    else if (own == 1) { w = dim; g = 1.0f; b = dim; }\n"
    "    else { w = dim; g = dim; b = 1.0f; }\n"
    "    px[i + 0] = fx_fromf((float)px[i + 0] * w);\n"
    "    px[i + 1] = fx_fromf((float)px[i + 1] * g);\n"
    "    px[i + 2] = fx_fromf((float)px[i + 2] * b);\n"
    "}\n"
    "kernel void fx_crt_vignette(device uint8_t *px [[buffer(0)]],\n"
    "                            constant VigP &p [[buffer(1)]],\n"
    "                            uint tid [[thread_position_in_grid]]) {\n"
    "    int npix = p.w * p.h;\n"
    "    if ((int)tid >= npix) return;\n"
    "    int x = (int)tid % p.w;\n"
    "    int y = (int)tid / p.w;\n"
    "    float dxo = (float)x - p.cx;\n"
    "    float dyo = (float)y - p.cy;\n"
    "    float k = fma(0.5f, p.amount, 0.0f);\n"
    "    float gain = 1.0f - k * (dyo * dyo * p.inv_h2y2 + dxo * dxo * p.inv_h2x2);\n"
    "    if (gain < 0.0f) gain = 0.0f;\n"
    "    int i = y * p.stride + x * 3;\n"
    "    px[i + 0] = fx_fromf((float)px[i + 0] * gain);\n"
    "    px[i + 1] = fx_fromf((float)px[i + 1] * gain);\n"
    "    px[i + 2] = fx_fromf((float)px[i + 2] * gain);\n"
    "}\n"
    "kernel void fx_crt_overscan(device uint8_t *px [[buffer(0)]],\n"
    "                            constant OverP &p [[buffer(1)]],\n"
    "                            uint tid [[thread_position_in_grid]]) {\n"
    "    int npix = p.w * p.h;\n"
    "    if ((int)tid >= npix) return;\n"
    "    int x = (int)tid % p.w;\n"
    "    int y = (int)tid / p.w;\n"
    "    float ax = fabs((float)x - p.cx) - (p.hx - (float)p.radius);\n"
    "    if (ax < 0.0f) ax = 0.0f;\n"
    "    float ay = fabs((float)y - p.cy) - (p.hy - (float)p.radius);\n"
    "    if (ay < 0.0f) ay = 0.0f;\n"
    "    float d = crsqrt(fma(ax, ax, ay * ay)) - (float)p.radius;\n"
    "    float gain = 1.0f - fx_div(d, 2.0f);\n"
    "    if (gain >= 1.0f) return;\n"
    "    if (gain <= 0.0f) gain = 0.0f;\n"
    "    int i = y * p.stride + x * 3;\n"
    "    px[i + 0] = fx_fromf((float)px[i + 0] * gain);\n"
    "    px[i + 1] = fx_fromf((float)px[i + 1] * gain);\n"
    "    px[i + 2] = fx_fromf((float)px[i + 2] * gain);\n"
    "}\n"
    "struct BarrelP { float cx; float cy; float inv_h2x2; float inv_h2y2; float z; float amount; int w; int h; int stride; };\n"
    "kernel void fx_crt_barrel(device const uint8_t *src [[buffer(0)]],\n"
    "                          device uint8_t *dst [[buffer(1)]],\n"
    "                          constant BarrelP &p [[buffer(2)]],\n"
    "                          uint tid [[thread_position_in_grid]]) {\n"
    "    int npix = p.w * p.h;\n"
    "    if ((int)tid >= npix) return;\n"
    "    int x = (int)tid % p.w;\n"
    "    int y = (int)tid / p.w;\n"
    "    float dyo = (float)y - p.cy;\n"
    "    float r2y = dyo * dyo * p.inv_h2y2;\n"
    "    float dxo = (float)x - p.cx;\n"
    "    float scale = p.z * fma(0.5f * p.amount, r2y + dxo * dxo * p.inv_h2x2, 1.0f);\n"
    "    float sx = fma(dxo, scale, p.cx);\n"
    "    float sy = fma(dyo, scale, p.cy);\n"
    "    if (sx < 0.0f) sx = 0.0f;\n"
    "    if (sx > (float)(p.w - 1)) sx = (float)(p.w - 1);\n"
    "    if (sy < 0.0f) sy = 0.0f;\n"
    "    if (sy > (float)(p.h - 1)) sy = (float)(p.h - 1);\n"
    "    int x0 = (int)sx;\n"
    "    float fx = sx - (float)x0;\n"
    "    int x1 = x0 + 1;\n"
    "    if (x1 >= p.w) { x1 = p.w - 1; fx = 0.0f; }\n"
    "    int y0 = (int)sy;\n"
    "    float fy = sy - (float)y0;\n"
    "    int y1 = y0 + 1;\n"
    "    if (y1 >= p.h) { y1 = p.h - 1; fy = 0.0f; }\n"
    "    device const uint8_t *a = src + y0 * p.stride + x0 * 3;\n"
    "    device const uint8_t *b = src + y0 * p.stride + x1 * 3;\n"
    "    device const uint8_t *c = src + y1 * p.stride + x0 * 3;\n"
    "    device const uint8_t *d = src + y1 * p.stride + x1 * 3;\n"
    "    device uint8_t *px = dst + y * p.stride + x * 3;\n"
    "    for (int ch = 0; ch < 3; ch++) {\n"
    "        float top = fma(fx, (float)b[ch], (1.0f - fx) * (float)a[ch]);\n"
    "        float bot = fma(fx, (float)d[ch], (1.0f - fx) * (float)c[ch]);\n"
    "        px[ch] = fx_fromf(fma(fy, bot, (1.0f - fy) * top));\n"
    "    }\n"
    "}\n"
    "struct BloomP { float amount; float cutoff; float inv_span; int radius; int w; int h; int stride; };\n"
    "kernel void fx_crt_bloom_h(device const uint8_t *src [[buffer(0)]],\n"
    "                           device uint8_t *horiz [[buffer(1)]],\n"
    "                           constant BloomP &p [[buffer(2)]],\n"
    "                           uint tid [[thread_position_in_grid]]) {\n"
    "    int npix = p.w * p.h;\n"
    "    if ((int)tid >= npix) return;\n"
    "    int x = (int)tid % p.w;\n"
    "    int y = (int)tid / p.w;\n"
    "    int lo = x - p.radius; if (lo < 0) lo = 0;\n"
    "    int hi = x + p.radius; if (hi >= p.w) hi = p.w - 1;\n"
    "    int count = hi - lo + 1;\n"
    "    device uint8_t *dp = horiz + y * p.stride + x * 3;\n"
    "    for (int ch = 0; ch < 3; ch++) {\n"
    "        float sum = 0.0f;\n"
    "        for (int i = lo; i <= hi; i++) {\n"
    "            device const uint8_t *q = src + y * p.stride + i * 3;\n"
    "            float Y = fma(0.114f, (float)q[2], fma(0.299f, (float)q[0], 0.587f * (float)q[1]));\n"
    "            float w = (Y - p.cutoff) * p.inv_span;\n"
    "            if (w < 0.0f) w = 0.0f;\n"
    "            else if (w > 1.0f) w = 1.0f;\n"
    "            sum += (float)uint8_t(fma(w, (float)q[ch], 0.5f));\n"
    "        }\n"
    "        dp[ch] = uint8_t(fx_div(sum, (float)count) + 0.5f);\n"
    "    }\n"
    "}\n"
    "kernel void fx_crt_bloom_v(device const uint8_t *src [[buffer(0)]],\n"
    "                           device const uint8_t *horiz [[buffer(1)]],\n"
    "                           device uint8_t *dst [[buffer(2)]],\n"
    "                           constant BloomP &p [[buffer(3)]],\n"
    "                           uint tid [[thread_position_in_grid]]) {\n"
    "    int npix = p.w * p.h;\n"
    "    if ((int)tid >= npix) return;\n"
    "    int x = (int)tid % p.w;\n"
    "    int y = (int)tid / p.w;\n"
    "    int lo = y - p.radius; if (lo < 0) lo = 0;\n"
    "    int hi = y + p.radius; if (hi >= p.h) hi = p.h - 1;\n"
    "    int count = hi - lo + 1;\n"
    "    device uint8_t *px = dst + y * p.stride + x * 3;\n"
    "    for (int ch = 0; ch < 3; ch++) {\n"
    "        float sum = 0.0f;\n"
    "        for (int i = lo; i <= hi; i++)\n"
    "            sum += (float)horiz[i * p.stride + x * 3 + ch];\n"
    "        float bloom = fx_div(sum, (float)count);\n"
    "        px[ch] = fx_fromf(fma(p.amount, bloom, (float)src[y * p.stride + x * 3 + ch]));\n"
    "    }\n"
    "}\n";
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
