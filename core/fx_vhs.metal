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
    /* sin: range reduction to [-pi, pi] (as fx_sinf in core/metal_fx.m)
     * + Taylor polynomial in r^2 through r^17. The r^9 truncation in
     * metal_fx.m errs ~0.008 at |r|~pi, shifting wow by up to 0.13 px
     * at amplitude 16 and failing class B; extended here only. */
float fx_sinf(float x) {
    float k = rint(x * 0.1591549431f);
    float r = x - k * 6.2831853072f;
    float r2 = r * r;
    return r * (1.0f + r2 * (-0.1666666716f +
                            r2 * (0.0083333339f +
                            r2 * (-0.0001984127f +
                            r2 * (0.0000027557f +
                            r2 * (-0.0000000250521f +
                            r2 * (0.00000000016059f +
                            r2 * (-0.00000000000076472f +
                            r2 * (0.0000000000000028117f +
                            r2 * (-0.0000000000000000082206f +
                            r2 * 0.00000000000000000001957f))))))))));
}
/* cos: range reduction to [-pi, pi] (as fx_sinf) + Taylor
 * polynomial in r^2, as fx_cosf in core/fx_crt.m. */
float fx_cosf(float x) {
    float k = rint(x * 0.1591549431f);
    float r = x - k * 6.2831853072f;
    float r2 = r * r;
    return 1.0f + r2 * (-0.5f + r2 * (0.0416666667f + r2 * (-0.0013888889f + r2 * (0.0000248015873f + r2 * (-0.000000275573f + r2 * (0.0000000020876757f + r2 * (-0.00000000001147f + r2 * 0.00000000000004779f)))))));
}
/* Bilinear horizontal sample of one channel from a row snapshot,
 * clamped at row ends. Mirror of vhs_row_sample in core/vhs.c:
 * the (1-fx)*a + fx*b sum contracts to fma(fx, b, (1-fx)*a). */
float vhs_row_sample(device const uint8_t *row, int width, float xf, int ch) {
    if (xf < 0.0f) xf = 0.0f;
    if (xf > (float)(width - 1)) xf = (float)(width - 1);
    int x0 = (int)xf;
    float fx = xf - (float)x0;
    int x1 = x0 + 1;
    if (x1 >= width) { x1 = width - 1; fx = 0.0f; }
    return fma(fx, (float)row[x1 * 3 + ch], (1.0f - fx) * (float)row[x0 * 3 + ch]);
}
/* Row luma, fma chain as in fx_crt bloom (same expression in
 * core/vhs.c). */
float vhs_luma(device const uint8_t *row, int ix) {
    device const uint8_t *q = row + ix * 3;
    return fma(0.114f, (float)q[2], fma(0.299f, (float)q[0], 0.587f * (float)q[1]));
}
struct BleedP { float shift; int w; int h; int stride; };
kernel void fx_vhs_bleed(device const uint8_t *src [[buffer(0)]],
                         device uint8_t *dst [[buffer(1)]],
                         constant BleedP &p [[buffer(2)]],
                         uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.w * p.h) return;
    int x = (int)tid % p.w;
    int y = (int)tid / p.w;
    device const uint8_t *srow = src + y * p.stride;
    device uint8_t *drow = dst + y * p.stride;
    drow[x * 3 + 0] = fx_fromf(vhs_row_sample(srow, p.w, (float)x - p.shift, 0));
    drow[x * 3 + 1] = srow[x * 3 + 1];
    drow[x * 3 + 2] = fx_fromf(vhs_row_sample(srow, p.w, (float)x + p.shift, 2));
}
struct LumarP { float amount; float step; int w; int h; int stride; };
kernel void fx_vhs_luma_ring(device const uint8_t *src [[buffer(0)]],
                             device uint8_t *dst [[buffer(1)]],
                             constant LumarP &p [[buffer(2)]],
                             uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.w * p.h) return;
    int x = (int)tid % p.w;
    int y = (int)tid / p.w;
    device const uint8_t *srow = src + y * p.stride;
    device uint8_t *drow = dst + y * p.stride;
    int xm = x > 0 ? x - 1 : x;
    int xp = x < p.w - 1 ? x + 1 : x;
    float s = fx_div(vhs_luma(srow, xp) - vhs_luma(srow, xm), 255.0f);
    if (s > 1.0f) s = 1.0f;
    if (s < -1.0f) s = -1.0f;
    float dY = p.amount * 192.0f * s * fx_cosf(p.step * (float)x);
    drow[x * 3 + 0] = fx_fromf((float)srow[x * 3 + 0] + dY);
    drow[x * 3 + 1] = fx_fromf((float)srow[x * 3 + 1] + dY);
    drow[x * 3 + 2] = fx_fromf((float)srow[x * 3 + 2] + dY);
}
struct RainbowP { float amount; float row_ph; float time_ph; float frame_abs; int w; int h; int stride; };
kernel void fx_vhs_rainbow_phase(device const uint8_t *src [[buffer(0)]],
                                 device uint8_t *dst [[buffer(1)]],
                                 constant RainbowP &p [[buffer(2)]],
                                 uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.w * p.h) return;
    int x = (int)tid % p.w;
    int y = (int)tid / p.w;
    device const uint8_t *srow = src + y * p.stride;
    device uint8_t *drow = dst + y * p.stride;
    float cosph = fx_cosf(fma(p.time_ph, p.frame_abs, p.row_ph * (float)y));
    int xm = x > 0 ? x - 1 : x;
    int xp = x < p.w - 1 ? x + 1 : x;
    float s = fx_div(vhs_luma(srow, xp) - vhs_luma(srow, xm), 255.0f);
    if (s > 1.0f) s = 1.0f;
    if (s < -1.0f) s = -1.0f;
    float d = 8.0f * p.amount * s * cosph;
    drow[x * 3 + 0] = fx_fromf(vhs_row_sample(srow, p.w, (float)x - d, 0));
    drow[x * 3 + 1] = srow[x * 3 + 1];
    drow[x * 3 + 2] = fx_fromf(vhs_row_sample(srow, p.w, (float)x + d, 2));
}
struct WowP { float angle; int amplitude; int w; int h; int stride; };
kernel void fx_vhs_tape_wow(device const uint8_t *src [[buffer(0)]],
                            device uint8_t *dst [[buffer(1)]],
                            constant WowP &p [[buffer(2)]],
                            uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.w * p.h) return;
    int x = (int)tid % p.w;
    int y = (int)tid / p.w;
    float dy = (float)p.amplitude * fx_sinf(p.angle);
    float fy = (float)y - dy;
    int y0 = (int)fy;
    float fyf = fy - (float)y0;
    if (fyf < 0.0f) { y0--; fyf = 1.0f + fyf; }
    y0 %= p.h;
    if (y0 < 0) y0 += p.h;
    int y1 = (y0 + 1) % p.h;
    device const uint8_t *r0 = src + y0 * p.stride;
    device const uint8_t *r1 = src + y1 * p.stride;
    device uint8_t *drow = dst + y * p.stride;
    for (int ch = 0; ch < 3; ch++) {
        float v = fma(fyf, (float)r1[x * 3 + ch], (1.0f - fyf) * (float)r0[x * 3 + ch]);
        drow[x * 3 + ch] = fx_fromf(v);
    }
}
