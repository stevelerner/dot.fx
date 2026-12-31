#include <metal_stdlib>
using namespace metal;
uint8_t fx_fromf(float v) {
    if (v < 0.0f) v = 0.0f;
    if (v > 255.0f) v = 255.0f;
    return uint8_t(v + 0.5f);
}
/* Integer-exact correctly-rounded division: mirror of fx_div in
 * core/metal_fx.m (GPU '/' is reciprocal-multiply). Assumes normal
 * finite x, y (true at all call sites). */
float fx_div(float x, float y) {
    uint32_t ux = __builtin_bit_cast(uint32_t, x);
    uint32_t uy = __builtin_bit_cast(uint32_t, y);
    uint32_t neg = (ux ^ uy) >> 31;
    uint32_t ax = ux & 0x7FFFFFFFu, ay = uy & 0x7FFFFFFFu;
    if (ax == 0u) return neg ? -0.0f : 0.0f;
    uint32_t ex = (ax >> 23) & 0xFFu, ey = (ay >> 23) & 0xFFu;
    if (ex == 0u || ey == 0u) return x / y;
    uint32_t mx = (ax & 0x7FFFFFu) | 0x800000u;
    uint32_t my = (ay & 0x7FFFFFu) | 0x800000u;
    uint32_t k = (mx < my) ? 24u : 23u;
    uint64_t A = (uint64_t)mx << k;
    uint64_t Q = A / my;
    uint64_t R = A % my;
    if (2u * R > my || (2u * R == my && (Q & 1u))) Q++;
    int64_t E = (int64_t)ex - (int64_t)ey - (int64_t)(k - 23u) + 127;
    if (Q == ((uint64_t)1u << 24)) { Q = (uint64_t)1u << 23; E++; }
    if (E < 1 || E > 255) return x / y;
    uint32_t b = (uint32_t)(neg << 31) | ((uint32_t)E << 23) | (uint32_t)(Q & 0x7FFFFFu);
    return __builtin_bit_cast(float, b);
}
/* One Newton pass with an exact fma residual: bit-exact vs the
 * CPU's fsqrt (mirror of crsqrt in core/metal_fx.m). */
float crsqrt(float x) {
    if (x <= 0.0f) return 0.0f;
    float r = sqrt(x);
    return r + fx_div(fma(-r, r, x), 2.0f * r);
}
/* cos: range reduction to [-pi, pi] (as fx_sinf) + Taylor
 * polynomial in r^2 through r^12. */
float fx_cosf(float x) {
    float k = rint(x * 0.1591549431f);
    float r = x - k * 6.2831853072f;
    float r2 = r * r;
    return 1.0f + r2 * (-0.5f + r2 * (0.0416666667f + r2 * (-0.0013888889f + r2 * (0.0000248015873f + r2 * (-0.000000275573f + r2 * (0.0000000020876757f + r2 * (-0.00000000001147f + r2 * 0.00000000000004779f)))))));
}
struct ScanP { float intensity; int period; int offset; int w; int h; int stride; };
struct MaskP { int type; float intensity; int pitch; int w; int h; int stride; };
struct VigP { float cx; float cy; float inv_h2x2; float inv_h2y2; float amount; int w; int h; int stride; };
struct OverP { float cx; float cy; float hx; float hy; int radius; int w; int h; int stride; };
kernel void fx_crt_scanlines(device uint8_t *px [[buffer(0)]],
                             constant ScanP &p [[buffer(1)]],
                             uint tid [[thread_position_in_grid]]) {
    int npix = p.w * p.h;
    if ((int)tid >= npix) return;
    int x = (int)tid % p.w;
    int y = (int)tid / p.w;
    int phase = (y + p.offset) % p.period;
    if (phase < 0) phase += p.period;
    float f = 0.5f * (1.0f + fx_cosf(fx_div(2.0f * 3.14159265f * (float)phase, (float)p.period)));
    float gain = 1.0f - fma(p.intensity, (1.0f - f), 0.0f);
    int i = y * p.stride + x * 3;
    px[i + 0] = fx_fromf((float)px[i + 0] * gain);
    px[i + 1] = fx_fromf((float)px[i + 1] * gain);
    px[i + 2] = fx_fromf((float)px[i + 2] * gain);
}
kernel void fx_crt_mask(device uint8_t *px [[buffer(0)]],
                        constant MaskP &p [[buffer(1)]],
                        uint tid [[thread_position_in_grid]]) {
    int npix = p.w * p.h;
    if ((int)tid >= npix) return;
    int x = (int)tid % p.w;
    int y = (int)tid / p.w;
    int i = y * p.stride + x * 3;
    float dim = 1.0f - p.intensity;
    if (p.type == 2) {
        float tile_w = (float)(3 * p.pitch);
        float tile_h = (float)p.pitch * 1.7320508075688772f;
        float tile_w2 = tile_w * 0.5f;
        float tile_h2 = tile_h * 0.5f;
        float radius = (float)p.pitch * 0.7f;
        float radius2 = radius * radius;
        const float dx[6] = { 0.0f, 1.0f, 2.0f, 0.5f, 1.5f, 2.5f };
        const float dy[6] = { 0.0f, 0.0f, 0.0f, 0.5f, 0.5f, 0.5f };
        const int own[6] = { 0, 1, 2, 2, 0, 1 };
        float ty = (float)y;
        if (tile_h > 0.0f) {
            float q = fx_div(ty, tile_h);
            ty -= (float)((int)q) * tile_h;
        }
        if (ty < 0.0f) ty += tile_h;
        float tx = (float)x;
        if (tile_w > 0.0f) {
            float q = fx_div(tx, tile_w);
            tx -= (float)((int)q) * tile_w;
        }
        if (tx < 0.0f) tx += tile_w;
        float best = 1e30f;
        int best_own = 0;
        for (int j = 0; j < 6; j++) {
            float ddx = tx - dx[j] * (float)p.pitch;
            if (ddx > tile_w2) ddx -= tile_w;
            else if (ddx < -tile_w2) ddx += tile_w;
            float ddy = ty - dy[j] * (float)p.pitch;
            if (ddy > tile_h2) ddy -= tile_h;
            else if (ddy < -tile_h2) ddy += tile_h;
            float d2 = fma(ddx, ddx, ddy * ddy);
            if (d2 < best) { best = d2; best_own = own[j]; }
        }
        float weight = 0.0f;
        if (best < radius2) {
            float t = fx_div(best, radius2);
            weight = 1.0f - t;
        }
        float scale = 1.0f - fma(p.intensity, weight, 0.0f);
        float w, g, b;
        if (best_own == 0) { w = 1.0f; g = scale; b = scale; }
        else if (best_own == 1) { w = scale; g = 1.0f; b = scale; }
        else { w = scale; g = scale; b = 1.0f; }
        px[i + 0] = fx_fromf((float)px[i + 0] * w);
        px[i + 1] = fx_fromf((float)px[i + 1] * g);
        px[i + 2] = fx_fromf((float)px[i + 2] * b);
        return;
    }
    int own;
    if (p.type == 1) {
        int rowblock = (y / (p.pitch * 2)) % 2;
        own = ((x / p.pitch) + rowblock) % 3;
    } else {
        own = (x / p.pitch) % 3;
    }
    float w, g, b;
    if (own == 0) { w = 1.0f; g = dim; b = dim; }
    else if (own == 1) { w = dim; g = 1.0f; b = dim; }
    else { w = dim; g = dim; b = 1.0f; }
    px[i + 0] = fx_fromf((float)px[i + 0] * w);
    px[i + 1] = fx_fromf((float)px[i + 1] * g);
    px[i + 2] = fx_fromf((float)px[i + 2] * b);
}
kernel void fx_crt_vignette(device uint8_t *px [[buffer(0)]],
                            constant VigP &p [[buffer(1)]],
                            uint tid [[thread_position_in_grid]]) {
    int npix = p.w * p.h;
    if ((int)tid >= npix) return;
    int x = (int)tid % p.w;
    int y = (int)tid / p.w;
    float dxo = (float)x - p.cx;
    float dyo = (float)y - p.cy;
    float k = fma(0.5f, p.amount, 0.0f);
    float gain = 1.0f - k * (dyo * dyo * p.inv_h2y2 + dxo * dxo * p.inv_h2x2);
    if (gain < 0.0f) gain = 0.0f;
    int i = y * p.stride + x * 3;
    px[i + 0] = fx_fromf((float)px[i + 0] * gain);
    px[i + 1] = fx_fromf((float)px[i + 1] * gain);
    px[i + 2] = fx_fromf((float)px[i + 2] * gain);
}
kernel void fx_crt_overscan(device uint8_t *px [[buffer(0)]],
                            constant OverP &p [[buffer(1)]],
                            uint tid [[thread_position_in_grid]]) {
    int npix = p.w * p.h;
    if ((int)tid >= npix) return;
    int x = (int)tid % p.w;
    int y = (int)tid / p.w;
    float ax = fabs((float)x - p.cx) - (p.hx - (float)p.radius);
    if (ax < 0.0f) ax = 0.0f;
    float ay = fabs((float)y - p.cy) - (p.hy - (float)p.radius);
    if (ay < 0.0f) ay = 0.0f;
    float d = crsqrt(fma(ax, ax, ay * ay)) - (float)p.radius;
    float gain = 1.0f - fx_div(d, 2.0f);
    if (gain >= 1.0f) return;
    if (gain <= 0.0f) gain = 0.0f;
    int i = y * p.stride + x * 3;
    px[i + 0] = fx_fromf((float)px[i + 0] * gain);
    px[i + 1] = fx_fromf((float)px[i + 1] * gain);
    px[i + 2] = fx_fromf((float)px[i + 2] * gain);
}
struct BarrelP { float cx; float cy; float inv_h2x2; float inv_h2y2; float z; float amount; int w; int h; int stride; };
kernel void fx_crt_barrel(device const uint8_t *src [[buffer(0)]],
                          device uint8_t *dst [[buffer(1)]],
                          constant BarrelP &p [[buffer(2)]],
                          uint tid [[thread_position_in_grid]]) {
    int npix = p.w * p.h;
    if ((int)tid >= npix) return;
    int x = (int)tid % p.w;
    int y = (int)tid / p.w;
    float dyo = (float)y - p.cy;
    float r2y = dyo * dyo * p.inv_h2y2;
    float dxo = (float)x - p.cx;
    float scale = p.z * fma(0.5f * p.amount, r2y + dxo * dxo * p.inv_h2x2, 1.0f);
    float sx = fma(dxo, scale, p.cx);
    float sy = fma(dyo, scale, p.cy);
    if (sx < 0.0f) sx = 0.0f;
    if (sx > (float)(p.w - 1)) sx = (float)(p.w - 1);
    if (sy < 0.0f) sy = 0.0f;
    if (sy > (float)(p.h - 1)) sy = (float)(p.h - 1);
    int x0 = (int)sx;
    float fx = sx - (float)x0;
    int x1 = x0 + 1;
    if (x1 >= p.w) { x1 = p.w - 1; fx = 0.0f; }
    int y0 = (int)sy;
    float fy = sy - (float)y0;
    int y1 = y0 + 1;
    if (y1 >= p.h) { y1 = p.h - 1; fy = 0.0f; }
    device const uint8_t *a = src + y0 * p.stride + x0 * 3;
    device const uint8_t *b = src + y0 * p.stride + x1 * 3;
    device const uint8_t *c = src + y1 * p.stride + x0 * 3;
    device const uint8_t *d = src + y1 * p.stride + x1 * 3;
    device uint8_t *px = dst + y * p.stride + x * 3;
    for (int ch = 0; ch < 3; ch++) {
        float top = fma(fx, (float)b[ch], (1.0f - fx) * (float)a[ch]);
        float bot = fma(fx, (float)d[ch], (1.0f - fx) * (float)c[ch]);
        px[ch] = fx_fromf(fma(fy, bot, (1.0f - fy) * top));
    }
}
struct BloomP { float amount; float cutoff; float inv_span; int radius; int w; int h; int stride; };
kernel void fx_crt_bloom_h(device const uint8_t *src [[buffer(0)]],
                           device uint8_t *horiz [[buffer(1)]],
                           constant BloomP &p [[buffer(2)]],
                           uint tid [[thread_position_in_grid]]) {
    int npix = p.w * p.h;
    if ((int)tid >= npix) return;
    int x = (int)tid % p.w;
    int y = (int)tid / p.w;
    int lo = x - p.radius; if (lo < 0) lo = 0;
    int hi = x + p.radius; if (hi >= p.w) hi = p.w - 1;
    int count = hi - lo + 1;
    device uint8_t *dp = horiz + y * p.stride + x * 3;
    for (int ch = 0; ch < 3; ch++) {
        float sum = 0.0f;
        for (int i = lo; i <= hi; i++) {
            device const uint8_t *q = src + y * p.stride + i * 3;
            float Y = fma(0.114f, (float)q[2], fma(0.299f, (float)q[0], 0.587f * (float)q[1]));
            float w = (Y - p.cutoff) * p.inv_span;
            if (w < 0.0f) w = 0.0f;
            else if (w > 1.0f) w = 1.0f;
            sum += (float)uint8_t(fma(w, (float)q[ch], 0.5f));
        }
        dp[ch] = uint8_t(fx_div(sum, (float)count) + 0.5f);
    }
}
kernel void fx_crt_bloom_v(device const uint8_t *src [[buffer(0)]],
                           device const uint8_t *horiz [[buffer(1)]],
                           device uint8_t *dst [[buffer(2)]],
                           constant BloomP &p [[buffer(3)]],
                           uint tid [[thread_position_in_grid]]) {
    int npix = p.w * p.h;
    if ((int)tid >= npix) return;
    int x = (int)tid % p.w;
    int y = (int)tid / p.w;
    int lo = y - p.radius; if (lo < 0) lo = 0;
    int hi = y + p.radius; if (hi >= p.h) hi = p.h - 1;
    int count = hi - lo + 1;
    device uint8_t *px = dst + y * p.stride + x * 3;
    for (int ch = 0; ch < 3; ch++) {
        float sum = 0.0f;
        for (int i = lo; i <= hi; i++)
            sum += (float)horiz[i * p.stride + x * 3 + ch];
        float bloom = fx_div(sum, (float)count);
        px[ch] = fx_fromf(fma(p.amount, bloom, (float)src[y * p.stride + x * 3 + ch]));
    }
}
