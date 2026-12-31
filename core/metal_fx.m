/* metal_fx.m — Metal (GPU) implementations of the two dot effects.
 *
 * Bit-identical to the CPU core (core/dot.c) by construction:
 *   1. The MSL source below mirrors the CPU expression-for-expression
 *      (same float constants, same operation order — IEEE-754 strict,
 *      no fast-math on either side). Transcendentals go through
 *      the fx_sinf Taylor polynomial in the MSL source below
 *      (mirroring the CPU reference's core/fx_math.h).
 *   2. Emission is order-independent: each sprite contributes integer
 *      channel amounts (uint)(c*a + 0.5), atomic_add-ed into per-channel
 *      planes. Integer addition is commutative + associative, so no
 *      parallel ordering leaks into the bytes, and the final clamp is
 *      min(255, base + Σ) — the same as the CPU's sequential clamp.
 * §5 (closed form, scrub-safe) is unchanged: no integrated state.
 *
 * Objective-C is used only for the Metal plumbing; the exported API is
 * plain C (metal_fx.h) so the C adapter can call it.
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "metal_fx.h"
#include "look.h"
#include "matte.h"
#include "fx_common.h"
#include "bluenoise64.h"
#include "fx_hash.h" /* host-side vid.glitch state: same fx_rand01 as core/glitch.c */

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc23-extensions"
static const char kLookParamsH[] = {
#embed "look_params.h"
    , 0
};
#pragma clang diagnostic pop

static const char *kMSL =
"// MSL mirror of core/dot.c — keep in lockstep (constants & order).\n"
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"#include <metal_atomic>\n"
"\n"
"constant float FX_PI = 3.14159265f;\n"
"\n"
"uint fx_hash(uint seed, uint frame, uint x, uint y) {\n"
"    uint h = seed;\n"
"    h ^= x * 0x9E3779B9u;  h = (h << 13) | (h >> 19);  h *= 0x85EBCA6Bu;\n"
"    h ^= y * 0xC2B2AE35u;  h = (h << 17) | (h >> 15);  h *= 0x27D4EB2Fu;\n"
"    h ^= frame * 0x165667B1u;\n"
"    h ^= h >> 15;  h *= 0x2545F491u;  h ^= h >> 13;\n"
"    return h;\n"
"}\n"
"float fx_rand01(uint seed, uint frame, uint x, uint y) {\n"
"    return float(fx_hash(seed, frame, x, y) >> 8) * (1.0f / 16777216.0f);\n"
"}\n"
"float fx_sinf(float x) {\n"
"    float k = rint(x * 0.1591549431f);\n"
"    float r = x - k * 6.2831853072f;\n"
"    float r2 = r * r;\n"
"    return r * (1.0f + r2 * (-0.1666666716f + r2 * (0.0083333339f + r2 * (-0.0001984127f + r2 * 0.0000027557f))));\n"
"}\n"
"/* This GPU's '/' is not always correctly rounded (reciprocal-multiply),\n"
" * and MSL may contract an fma-based refinement differently per call\n"
" * site. Integer-exact correctly-rounded division instead: a 24-bit\n"
" * mantissa quotient with ties-to-even, using only exact integer ops,\n"
" * so the MSL compiler has no rounding freedom. Verified bit-exact vs\n"
" * CPU fdiv over a 200k-input sweep (verify_div2.c). Assumes normal\n"
" * finite x, y (true at all call sites; the '/' fallbacks are\n"
" * unreachable guards). */\n"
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
"/* This GPU's sqrt() is not always correctly rounded (probe5: 1 ulp off for\n"
" * some inputs; the CPU's fsqrt is). One Newton pass with an exact fma\n"
" * residual is bit-exact vs CPU (probe5: 0/100k sweep + the failing value).\n"
" * Use for every sqrt in this mirror. */\n"
"float crsqrt(float x) {\n"
"    if (x <= 0.0f) return 0.0f;\n"
"    float r = sqrt(x);\n"
"    return r + fx_div(fma(-r, r, x), 2.0f * r);\n"
"}\n"
"/* The CPU (cc -O2, arm64) contracts a*b + c*d + e*f dots and gx*gx + gy*gy\n"
" * into explicit FMA chains (verified by disassembly of _local_shade).\n"
" * MSL fusion is context-dependent, so the mirror writes the SAME fma\n"
" * chains explicitly — fma() is a primitive op the MSL compiler keeps. */\n"
"float luma_at(device const uint8_t *px, int stride, int w, int h, int x, int y) {\n"
"    if (x < 0) x = 0;\n"
"    if (x >= w) x = w - 1;\n"
"    if (y < 0) y = 0;\n"
"    if (y >= h) y = h - 1;\n"
"    int i = y * stride + x * 3;\n"
"    return fx_div(fma(0.114f, float(px[i + 2]), fma(0.299f, float(px[i]), 0.587f * float(px[i + 1]))), 255.0f);\n"
"}\n"
"float local_shade(device const uint8_t *px, int stride, int w, int h,\n"
"                  int sx, int sy, int step, float l0,\n"
"                  thread float &shx, thread float &shy, thread float &edge) {\n"
"    float le = luma_at(px, stride, w, h, sx + step, sy);\n"
"    float lw = luma_at(px, stride, w, h, sx - step, sy);\n"
"    float ls = luma_at(px, stride, w, h, sx, sy + step);\n"
"    float ln = luma_at(px, stride, w, h, sx, sy - step);\n"
"    float gx = le - lw;\n"
"    float gy = ls - ln;\n"
"    float gmag = crsqrt(fma(gx, gx, gy * gy));\n"
"    /* subject gate: wide probe too (mirror CPU local_shade) */\n"
"    float le2 = luma_at(px, stride, w, h, sx + 3 * step, sy);\n"
"    float lw2 = luma_at(px, stride, w, h, sx - 3 * step, sy);\n"
"    float ls2 = luma_at(px, stride, w, h, sx, sy + 3 * step);\n"
"    float ln2 = luma_at(px, stride, w, h, sx, sy - 3 * step);\n"
"    float gx2 = le2 - lw2;\n"
"    float gy2 = ls2 - ln2;\n"
"    float gmag2 = crsqrt(fma(gx2, gx2, gy2 * gy2));\n"
"    /* Pin the product as an opaque atom: MSL fuses (sum*0.2f)+0.004f into\n"
"     * fma(sum,0.2f,0.004f) (empirically: shade 1-2 ulp vs the CPU dylib's\n"
"     * separate round(sum*0.2f)+add(0.004f)). fma(t,c,0.0f) is bit-identical\n"
"     * to t*c and blocks the fusion (s5 barrier idiom). */\n"
"    float lm = fma((l0 + le + lw + ls + ln), 0.2f, 0.0f);\n"
"    float shade = fx_div(l0, lm + 0.004f);\n"
"    if (shade < 0.55f) shade = 0.55f;\n"
"    if (shade > 1.45f) shade = 1.45f;\n"
"    float k = min(gmag, 1.0f) * 0.5f;\n"
"    if (gmag > 0.001f) { shx = fx_div(gx, gmag) * k; shy = fx_div(gy, gmag) * k; }\n"
"    else { shx = 0.0f; shy = 0.0f; }\n"
"    edge = (gmag > gmag2) ? gmag : gmag2;\n"
"    return shade;\n"
"}\n"
"struct Sprite { float x, y, r; float cr, cg, cb; float env; float shx, shy; float valid; };\n"
"struct HoloP { int size; int speed; int gate; int split; int bright; int w; int h; int stride; int frame; };\n"
"struct PortP { int size; int fill; int gate; int halftone; int relief; int level; int color; int color2; int crisp; int glow; int split; int bright; int w; int h; int stride; int layout; int depth; int splitpx; };\n"
"struct GridP { int w; int h; int n; };\n"
"struct MarkP { int w; int h; int n; int shape; float asp01; };\n"
"struct CompP { int npix; };\n"
"\n"
"kernel void clear_acc(device uint *accR [[buffer(0)]],\n"
"                      device uint *accG [[buffer(1)]],\n"
"                      device uint *accB [[buffer(2)]],\n"
"                      constant GridP &p [[buffer(3)]],\n"
"                      uint tid [[thread_position_in_grid]])\n"
"{\n"
"    if (tid >= (uint)p.n) return;\n"
"    accR[tid] = 0u; accG[tid] = 0u; accB[tid] = 0u;\n"
"}\n"
"\n"
"kernel void gather_gate(device const uint8_t *px [[buffer(0)]],\n"
"                       device Sprite *spr [[buffer(1)]],\n"
"                       constant HoloP &p [[buffer(2)]],\n"
"                       uint tid [[thread_position_in_grid]])\n"
"{\n"
"    int step = max(p.size / 2, 2);\n"
"    int cols = (p.w + step - 1) / step;\n"
"    int rows = (p.h + step - 1) / step;\n"
"    if (tid >= (uint)(cols * rows)) return;\n"
"    int sy = step / 2 + (int)(tid % (uint)rows) * step;\n"
"    int sx = step / 2 + (int)(tid / (uint)rows) * step;\n"
"    if (sx >= p.w || sy >= p.h) {\n"
"        /* The CPU gather loop (sy < height) drops grid points outside the\n"
"         * frame; the tid grid's ceil(h/step) can include them when the last\n"
"         * row straddles the edge. Mark invalid (raster skips valid < 0.5)\n"
"         * instead of reading l0 out of bounds. Mirror the CPU, not the\n"
"         * sprdump tid loop. */\n"
"        Sprite z; z.x = 0.0f; z.y = 0.0f; z.r = 0.0f;\n"
"        z.cr = 0.0f; z.cg = 0.0f; z.cb = 0.0f;\n"
"        z.env = 0.0f; z.shx = 0.0f; z.shy = 0.0f; z.valid = 0.0f;\n"
"        spr[tid] = z; return;\n"
"    }\n"
"    int i3 = sy * p.stride + sx * 3;\n"
"    /* form B: matches the CPU codegen of the l0 site here (cc -O2: fmul(0.587*G)\n"
"     * then fmadd(0.299,R) then fmadd(0.114,B) — see _dotgate/_gate_cell\n"
"     * disassembly). luma_at uses the same form B. */\n"
"    float luma = fx_div(fma(0.114f, float(px[i3 + 2]), fma(0.299f, float(px[i3]), 0.587f * float(px[i3 + 1]))), 255.0f);\n"
"    uint id = (uint)sy * 8192u + (uint)sx;\n"
"    float shx, shy, edge;\n"
"    float shade = local_shade(px, p.stride, p.w, p.h, sx, sy, step, luma, shx, shy, edge);\n"
"    uint ts = (uint)p.frame / 4u;\n"
"    float env = shade; /* twinkle flattened to 1.0, envelope floor 1.0 */\n"
"    float wob = fma(0.2f, (float)p.speed, 1.0f);\n"
"    float dy = fma(fx_sinf(fma(2.0f * FX_PI, fx_rand01(0x5EED1234u, 0u, id, 100u),\n"
"                        fx_div(2.0f * FX_PI * (float)p.frame, 60.0f))), wob, 0.0f);\n"
"    /* MSL fuses a+b*c across named temporaries (s5, tid=11 y) — pin the\n"
"     * products below with fma(t,c,0.0f); the CPU dylib kept them unfused. */\n"
"    float dx = fma(fx_rand01(0x5EED1234u, ts, id, 102u) - 0.5f, wob, 0.0f);\n"
"    Sprite s;\n"
"    s.x = (float)sx + dx;\n"
"    s.y = (float)sy + dy;\n"
"    s.r = (float)step * 0.8f; /* covers cell corners (no black gaps) */\n"
"    /* gate_ramp codegen — binary gate (full at knee, absent below) AND\n"
"     * subject region (Otsu minority side, tested at the FINAL center,\n"
"     * same as gather_portal; OOB = not subject). */\n"
"    float knee = fma((float)p.gate, 0.01f, 0.0f);\n"
"    int fcx = (int)s.x;\n"
"    int fcy = (int)s.y;\n"
"    float T = fma((float)p.split, 1.0f / 256.0f, 0.0f);\n"
"    bool subject = (fcx >= 0 && fcy >= 0 && fcx < p.w && fcy < p.h);\n"
"    if (subject) {\n"
"        int ci3 = fcy * p.stride + fcx * 3;\n"
"        float lc = fx_div(fma(0.114f, float(px[ci3 + 2]), fma(0.299f, float(px[ci3]), 0.587f * float(px[ci3 + 1]))), 255.0f);\n"
"        subject = p.bright ? (lc > T) : (lc < T);\n"
"    }\n"
"    float pf = (edge >= knee && subject) ? 1.0f : 0.0f;\n"
"    float g  = fma(fma(382.5f, fma(0.65f, luma, 0.35f), 0.0f), pf, 0.0f);\n"
"    float pr = fma(g, fma(0.26f, luma, 0.50f), 0.0f);\n"
"    float pg = g;\n"
"    float pb = fma(g, fma(0.30f, luma, 0.50f), 0.0f);\n"
"    s.cr = min(255.0f, pr * shade);\n"
"    s.cg = min(255.0f, pg * shade);\n"
"    s.cb = min(255.0f, pb * shade);\n"
"    s.env = env;\n"
"    s.shx = shx;\n"
"    s.shy = shy;\n"
"    s.valid = 1.0f;\n"
"    spr[tid] = s;\n"
"}\n"
"\n"
"kernel void gather_portal(device const uint8_t *px [[buffer(0)]],\n"
"                          device Sprite *spr [[buffer(1)]],\n"
"                          constant PortP &p [[buffer(2)]],\n"
"                          device const ushort *bn [[buffer(3)]],\n"
"                          uint tid [[thread_position_in_grid]])\n"
"{\n"
"    int step = max(p.size / 2, 2);\n"
"    /* Depth layers (9): layer 1 occupies the old tid ranges (dot, then\n"
"     * glow aura); layer 2 uses extra ranges after them, at pitch*1.6.\n"
"     * n1/n2 are base (non-glow) counts, so total sprites are 2*(n1+n2). */\n"
"    int has2 = (p.depth > 0 || p.splitpx > 0);\n"
"    uint n1 = 0, n2 = 0;\n"
"    if (p.layout == 1) {\n"
"        int site = max(step / 2, 1);\n"
"        int cs1 = (site / 2 < p.w) ? (p.w - 1 - site / 2) / site + 1 : 0;\n"
"        int rs1 = (site / 2 < p.h) ? (p.h - 1 - site / 2) / site + 1 : 0;\n"
"        n1 = (uint)(cs1 * rs1);\n"
"        if (has2) {\n"
"            int size2 = p.size * 8 / 5;\n"
"            int step2 = size2 / 2;\n"
"            if (step2 < 2) step2 = 2;\n"
"            int site2 = max(step2 / 2, 1);\n"
"            int cs2 = (site2 / 2 < p.w) ? (p.w - 1 - site2 / 2) / site2 + 1 : 0;\n"
"            int rs2 = (site2 / 2 < p.h) ? (p.h - 1 - site2 / 2) / site2 + 1 : 0;\n"
"            n2 = (uint)(cs2 * rs2);\n"
"        }\n"
"    } else {\n"
"        n1 = (uint)(((p.w + step - 1) / step) * ((p.h + step - 1) / step));\n"
"        if (has2) {\n"
"            int size2 = p.size * 8 / 5;\n"
"            int step2 = size2 / 2;\n"
"            if (step2 < 2) step2 = 2;\n"
"            n2 = (uint)(((p.w + step2 - 1) / step2) * ((p.h + step2 - 1) / step2));\n"
"        }\n"
"    }\n"
"    int layer = 1;\n"
"    int glow = 0;\n"
"    uint cell = 0;\n"
"    if (tid < n1) { cell = tid; }\n"
"    else if (tid < 2u * n1) { cell = tid - n1; glow = 1; }\n"
"    else if (has2 && tid < 2u * n1 + n2) { layer = 2; cell = tid - 2u * n1; }\n"
"    else if (has2 && tid < 2u * n1 + 2u * n2) { layer = 2; cell = tid - 2u * n1 - n2; glow = 1; }\n"
"    else return;\n"
"    int step_eff = step;\n"
"    if (layer == 2) {\n"
"        int size2 = p.size * 8 / 5;\n"
"        int step2 = size2 / 2;\n"
"        if (step2 < 2) step2 = 2;\n"
"        step_eff = step2;\n"
"    }\n"
"    int sx, sy;\n"
"    if (p.layout == 1) {\n"
"    /* stipple (8b) - mirror of gather_portal_layer: jittered half-step\n"
"     * sites, kept by blue-noise rank vs tone. */\n"
"    int site = max(step_eff / 2, 1);\n"
"    int cols_s = (site / 2 < p.w) ? (p.w - 1 - site / 2) / site + 1 : 0;\n"
"    int rows_s = (site / 2 < p.h) ? (p.h - 1 - site / 2) / site + 1 : 0;\n"
"    uint ci = cell % (uint)cols_s, cj = cell / (uint)cols_s;\n"
"    int qx = site / 2 + (int)ci * site + (int)(fx_rand01(0xB1E5u, 0u, ci, cj) * (float)site) - site / 2;\n"
"    int qy = site / 2 + (int)cj * site + (int)(fx_rand01(0xB1E5u, 1u, ci, cj) * (float)site) - site / 2;\n"
"    qx = clamp(qx, 0, p.w - 1); qy = clamp(qy, 0, p.h - 1);\n"
"    int q3 = qy * p.stride + qx * 3;\n"
"    float ql = fx_div(fma(0.114f, float(px[q3 + 2]), fma(0.299f, float(px[q3]), 0.587f * float(px[q3 + 1]))), 255.0f);\n"
"    float qh = fma((float)p.halftone, 0.01f, 0.0f);\n"
"    float f = fma(qh, ql, 1.0f - qh);\n"
"    if (f < 0.05f) f = 0.05f;\n"
"    if (f > 1.0f) f = 1.0f;\n"
"    if (!((float)bn[(cj & 63u) * 64u + (ci & 63u)] < fma(1024.0f, f, 0.0f))) {\n"
"        Sprite z; z.x = 0.0f; z.y = 0.0f; z.r = 0.0f;\n"
"        z.cr = 0.0f; z.cg = 0.0f; z.cb = 0.0f;\n"
"        z.env = 0.0f; z.shx = 0.0f; z.shy = 0.0f; z.valid = 0.0f;\n"
"        spr[tid] = z; return;\n"
"    }\n"
"    sx = qx; sy = qy;\n"
"    } else {\n"
"    int cols = (p.w + step_eff - 1) / step_eff;\n"
"    int rows = (p.h + step_eff - 1) / step_eff;\n"
"    sy = step_eff / 2 + (int)(cell % (uint)rows) * step_eff;\n"
"    sx = step_eff / 2 + (int)(cell / (uint)rows) * step_eff;\n"
"    if (sx >= p.w || sy >= p.h) {\n"
"        /* Same edge guard as gather_gate: the CPU loop drops out-of-frame\n"
"         * grid points; mark invalid. */\n"
"        Sprite z; z.x = 0.0f; z.y = 0.0f; z.r = 0.0f;\n"
"        z.cr = 0.0f; z.cg = 0.0f; z.cb = 0.0f;\n"
"        z.env = 0.0f; z.shx = 0.0f; z.shy = 0.0f; z.valid = 0.0f;\n"
"        spr[tid] = z; return;\n"
"    }\n"
"    }\n"
"    int i3 = sy * p.stride + sx * 3;\n"
"    /* form B: matches the CPU codegen of the l0 site (see gather_gate). */\n"
"    float luma = fx_div(fma(0.114f, float(px[i3 + 2]), fma(0.299f, float(px[i3]), 0.587f * float(px[i3 + 1]))), 255.0f);\n"
"    float shx, shy, edge;\n"
"    float shade = local_shade(px, p.stride, p.w, p.h, sx, sy, step_eff, luma, shx, shy, edge);\n"
"    /* halftone: radius factor from the cell's own tone. */\n"
"    /* stipple: tone went into the site count — radius stays full. */\n"
"    float hs = fma((float)(p.layout == 1 ? 0 : p.halftone), 0.01f, 0.0f);\n"
"    float rf = fma(hs, luma, 1.0f - hs);\n"
"    if (rf < 0.05f) rf = 0.05f;\n"
"    if (rf > 1.0f) rf = 1.0f;\n"
"    if (p.crisp > 0) {\n"
"    /* crisp (2.3) — mirror of portal_cell: high local contrast shrinks\n"
"     * the dot; same edge normalization as the gate idiom. */\n"
"    float crisp01 = fma((float)p.crisp, 0.01f, 0.0f);\n"
"    float e01 = edge * 4.0f;\n"
"    if (e01 > 1.0f) e01 = 1.0f;\n"
"    float k = fma(crisp01, e01, 0.0f);\n"
"    rf = fma(k, -rf, rf);\n"
"    }\n"
"    /* separation: radius as a fraction of the grid step. */\n"
"    float fill01 = fma((float)p.fill, 0.01f, 0.0f);\n"
"    float rbase = fma(fill01, (float)step_eff, 0.0f);\n"
"    float r = fma(rbase, rf, 0.0f);\n"
"    if (r < 0.01f) r = 0.01f;\n"
"    /* relief: displace along the local luma gradient, in px. Layer 2: \n"
"     * relief negated and scaled by depth/100 (integer, as the CPU). */\n"
"    int relief_eff = (layer == 2) ? -(p.relief * p.depth) / 100 : p.relief;\n"
"    float rel01 = fma((float)relief_eff, 0.01f, 0.0f);\n"
"    float relf = fma(rel01, (float)step_eff, 0.0f);\n"
"    float knee = fma((float)p.gate, 0.01f, 0.0f);\n"
"    float lv = fma((float)p.level, 0.01f, 0.0f);\n"
"    Sprite s;\n"
"    s.x = fma(shx, relf, (float)sx);\n"
"    s.y = fma(shy, relf, (float)sy);\n"
"    s.r = r;\n"
"    /* portal_ramp codegen — binary gate (full at knee, absent below) AND\n"
"     * subject region (Otsu minority side, tested at the FINAL center:\n"
"     * relief can push it past the silhouette; OOB = not subject).\n"
"     * Hue weights from p.color at fixed sat 0.60 (360 = white sentinel). */\n"
"    int fcx = (int)s.x;\n"
"    int fcy = (int)s.y;\n"
"    float T = fma((float)p.split, 1.0f / 256.0f, 0.0f);\n"
"    bool subject = (fcx >= 0 && fcy >= 0 && fcx < p.w && fcy < p.h);\n"
"    if (subject) {\n"
"        int ci3 = fcy * p.stride + fcx * 3;\n"
"        float lc = fx_div(fma(0.114f, float(px[ci3 + 2]), fma(0.299f, float(px[ci3]), 0.587f * float(px[ci3 + 1]))), 255.0f);\n"
"        subject = p.bright ? (lc > T) : (lc < T);\n"
"    }\n"
"    if (p.splitpx > 0)\n"
"        s.x += (float)(layer == 1 ? p.splitpx : -p.splitpx); /* after the subject test */\n"
"    /* split > 0: each layer is flat in its own hue (no duotone blend). */\n"
"    int col1 = (p.splitpx > 0) ? (layer == 1 ? p.color : p.color2) : p.color;\n"
"    int col2 = (p.splitpx > 0) ? col1 : p.color2;\n"
"    float pf = (edge >= knee && subject) ? 1.0f : 0.0f;\n"
"    float g  = fma(fma(382.5f, fma(0.65f, luma, 0.35f), 0.0f), pf, 0.0f);\n"
"    float hr, hg, hb;\n"
"    if (col1 >= 360) { hr = 1.0f; hg = 1.0f; hb = 1.0f; }\n"
"    else {\n"
"    float hue = (float)col1;\n"
"    if (hue < 0.0f) hue = 0.0f;\n"
"    float h6 = fma(hue, 1.0f / 60.0f, 0.0f);\n"
"    int hi = (int)h6;\n"
"    if (hi > 5) hi = 5;\n"
"    float fr = fma(h6, 1.0f, -(float)hi);\n"
"    if (hi == 0)      { hr = 1.0f; hg = fr;   hb = 0.0f; }\n"
"    else if (hi == 1) { hr = 1.0f; hg = 1.0f; hb = fr; }\n"
"    else if (hi == 2) { hr = 0.0f; hg = 1.0f; hb = fr; }\n"
"    else if (hi == 3) { hr = 0.0f; hg = fr;   hb = 1.0f; }\n"
"    else if (hi == 4) { hr = fr;   hg = 0.0f; hb = 1.0f; }\n"
"    else              { hr = 1.0f; hg = 0.0f; hb = fr; }\n"
"    }\n"
"    float wr = fma(hr, 0.60f, 1.0f - 0.60f);\n"
"    float wg = fma(hg, 0.60f, 1.0f - 0.60f);\n"
"    float wb = fma(hb, 0.60f, 1.0f - 0.60f);\n"
"    if (col2 != col1) {\n"
"    /* duotone (2.1) — mirror of portal_ramp's blend: t from shade\n"
"     * (local_shade clamps 0.55..1.45): 0 at the shadow end, 1 at the\n"
"     * lit end; fma-pinned exactly as the CPU's fmaf form. */\n"
"    float hr2, hg2, hb2;\n"
"    if (col2 >= 360) { hr2 = 1.0f; hg2 = 1.0f; hb2 = 1.0f; }\n"
"    else {\n"
"    float hue2 = (float)col2;\n"
"    if (hue2 < 0.0f) hue2 = 0.0f;\n"
"    float h62 = fma(hue2, 1.0f / 60.0f, 0.0f);\n"
"    int hi2 = (int)h62;\n"
"    if (hi2 > 5) hi2 = 5;\n"
"    float fr2 = fma(h62, 1.0f, -(float)hi2);\n"
"    if (hi2 == 0)      { hr2 = 1.0f; hg2 = fr2;  hb2 = 0.0f; }\n"
"    else if (hi2 == 1) { hr2 = 1.0f; hg2 = 1.0f; hb2 = fr2; }\n"
"    else if (hi2 == 2) { hr2 = 0.0f; hg2 = 1.0f; hb2 = fr2; }\n"
"    else if (hi2 == 3) { hr2 = 0.0f; hg2 = fr2;  hb2 = 1.0f; }\n"
"    else if (hi2 == 4) { hr2 = fr2;  hg2 = 0.0f; hb2 = 1.0f; }\n"
"    else               { hr2 = 1.0f; hg2 = 0.0f; hb2 = fr2; }\n"
"    }\n"
"    float wr2 = fma(hr2, 0.60f, 1.0f - 0.60f);\n"
"    float wg2 = fma(hg2, 0.60f, 1.0f - 0.60f);\n"
"    float wb2 = fma(hb2, 0.60f, 1.0f - 0.60f);\n"
"    float inv = 1.0f / 0.9f;\n"
"    float t = fma(shade, inv, -0.55f * inv);\n"
"    if (t < 0.0f) t = 0.0f;\n"
"    if (t > 1.0f) t = 1.0f;\n"
"    wr = fma(t, wr2 - wr, wr);\n"
"    wg = fma(t, wg2 - wg, wg);\n"
"    wb = fma(t, wb2 - wb, wb);\n"
"    }\n"
"    float pr = fma(g, wr, 0.0f);\n"
"    float pg = fma(g, wg, 0.0f);\n"
"    float pb = fma(g, wb, 0.0f);\n"
"    float cr = fma(pr * shade, lv, 0.0f);\n"
"    float cg = fma(pg * shade, lv, 0.0f);\n"
"    float cb = fma(pb * shade, lv, 0.0f);\n"
"    /* Hue-preserving clamp (mirror of the CPU): scale so the brightest\n"
"     * channel reaches 255 — a per-channel min() washes the hue to white. */\n"
"    float m = max(cr, max(cg, cb));\n"
"    if (m > 255.0f) { float sc = fx_div(255.0f, m); cr *= sc; cg *= sc; cb *= sc; }\n"
"    if (layer == 2) { cr = fma(cr, 0.6f, 0.0f); cg = fma(cg, 0.6f, 0.0f); cb = fma(cb, 0.6f, 0.0f); }\n"
"    s.cr = cr;\n"
"    s.cg = cg;\n"
"    s.cb = cb;\n"
"    s.env = shade;\n"
"    s.shx = shx;\n"
"    s.shy = shy;\n"
"    s.valid = 1.0f;\n"
"    if (glow) {\n"
"        /* glow layer: scale the same cell's dot into its aura. */\n"
"        float gl01 = fma((float)p.glow, 0.01f, 0.0f);\n"
"        float rs = fma(gl01, 1.0f, 1.0f);\n"
"        float cs = fma(0.25f, gl01, 0.0f);\n"
"        s.r = fma(s.r, rs, 0.0f);\n"
"        s.cr = fma(s.cr, cs, 0.0f);\n"
"        s.cg = fma(s.cg, cs, 0.0f);\n"
"        s.cb = fma(s.cb, cs, 0.0f);\n"
"    }\n"
"    spr[tid] = s;\n"
"}\n"
"\n"
"kernel void raster(device const Sprite *spr [[buffer(0)]],\n"
"                   device atomic_uint *accR [[buffer(1)]],\n"
"                   device atomic_uint *accG [[buffer(2)]],\n"
"                   device atomic_uint *accB [[buffer(3)]],\n"
"                   constant GridP &p [[buffer(4)]],\n"
"                   uint tid [[thread_position_in_grid]])\n"
"{\n"
"    if (tid >= (uint)p.n) return;\n"
"    Sprite s = spr[tid];\n"
"    if (s.valid < 0.5f) return;\n"
"    int xa = (int)(s.x - s.r) - 1;\n"
"    int xb = (int)(s.x + s.r) + 1;\n"
"    int ya = (int)(s.y - s.r) - 1;\n"
"    int yb = (int)(s.y + s.r) + 1;\n"
"    if (xa < 0) xa = 0;\n"
"    if (ya < 0) ya = 0;\n"
"    if (xb >= p.w) xb = p.w - 1;\n"
"    if (yb >= p.h) yb = p.h - 1;\n"
"    if (xa > xb || ya > yb) return;\n"
"    for (int sy = ya; sy <= yb; sy++) {\n"
"        float ey = fx_div((float)sy + 0.5f - s.y, s.r);\n"
"        float ey2 = ey * ey;\n"
"        for (int sx = xa; sx <= xb; sx++) {\n"
"            float ex = fx_div((float)sx + 0.5f - s.x, s.r);\n"
"            /* Mirror the CPU codegen (otool _dotgate): d2 = fma(ex,ex,ey2);\n"
"            * a = env*((1-d2)*(1+shx*ex+shy*ey)), inner adds as fma; stamp\n"
"            * = fma(c,a,0.5) (cc -O2 contracts c*a+0.5f; one rounding). fma()\n"
"            * is a MSL primitive the compiler keeps; plain mul/add drifts 1 ulp. */\n"
"            float d2 = fma(ex, ex, ey2);\n"
"            if (d2 >= 1.0f) continue;\n"
"            /* pin the two muls as fma(..,0.0f): this MSL re-associates pure\n"
"             * mul chains (a 1-ulp off on `a`; ex/ey/d2/t/u were bit-exact). */\n"
"            float a = fma((1.0f - d2), fma(s.shy, ey, fma(s.shx, ex, 1.0f)), 0.0f);\n"
"            a = fma(s.env, a, 0.0f);\n"
"            if (a < 0.0f) a = 0.0f;\n"
"            uint i = (uint)sy * (uint)p.w + (uint)sx;\n"
"            float ar = fma(s.cr, a, 0.5f); atomic_fetch_add_explicit(accR + i, (uint)ar, memory_order_relaxed);\n"
"            float ag = fma(s.cg, a, 0.5f); atomic_fetch_add_explicit(accG + i, (uint)ag, memory_order_relaxed);\n"
"            float ab = fma(s.cb, a, 0.5f); atomic_fetch_add_explicit(accB + i, (uint)ab, memory_order_relaxed);\n"
"        }\n"
"    }\n"
"}\n"
"\n"
"kernel void raster_mark(device const Sprite *spr [[buffer(0)]],\n"
"                   device atomic_uint *accR [[buffer(1)]],\n"
"                   device atomic_uint *accG [[buffer(2)]],\n"
"                   device atomic_uint *accB [[buffer(3)]],\n"
"                   constant MarkP &p [[buffer(4)]],\n"
"                   device const float *cs [[buffer(5)]],\n"
"                   uint tid [[thread_position_in_grid]])\n"
"{\n"
"    if (tid >= (uint)p.n) return;\n"
"    Sprite s = spr[tid];\n"
"    if (s.valid < 0.5f) return;\n"
"    int ix = (int)s.x;\n"
"    int iy = (int)s.y;\n"
"    if (ix < 0) ix = 0;\n"
"    if (ix >= p.w) ix = p.w - 1;\n"
"    if (iy < 0) iy = 0;\n"
"    if (iy >= p.h) iy = p.h - 1;\n"
"    int ci = iy * p.w + ix;\n"
"    float ca = cs[2 * ci];\n"
"    float sa = cs[2 * ci + 1];\n"
"    float lx, ly;\n"
"    if (p.shape == 2) { lx = s.r; ly = s.r; }\n"
"    else { lx = fma(s.r, p.asp01, 0.0f); ly = fma(s.r, 0.5f, 0.0f); }\n"
"    float ext = max(lx, ly);\n"
"    int xa = (int)(s.x - ext) - 1;\n"
"    int xb = (int)(s.x + ext) + 1;\n"
"    int ya = (int)(s.y - ext) - 1;\n"
"    int yb = (int)(s.y + ext) + 1;\n"
"    if (xa < 0) xa = 0;\n"
"    if (ya < 0) ya = 0;\n"
"    if (xb >= p.w) xb = p.w - 1;\n"
"    if (yb >= p.h) yb = p.h - 1;\n"
"    if (xa > xb || ya > yb) return;\n"
"    for (int sy = ya; sy <= yb; sy++) {\n"
"        for (int sx = xa; sx <= xb; sx++) {\n"
"            float dx = ((float)sx + 0.5f) - s.x;\n"
"            float dy = ((float)sy + 0.5f) - s.y;\n"
"            float u = fma(dx, ca, fma(dy, sa, 0.0f));\n"
"            float v = fma(dy, ca, fma(-dx, sa, 0.0f));\n"
"            float m;\n"
"            float ex = 0.0f, ey = 0.0f;\n"
"            bool have_exey = false;\n"
"            if (p.shape == 2) {\n"
"                ex = fx_div(dx, s.r);\n"
"                ey = fx_div(dy, s.r);\n"
"                float d2 = fma(ex, ex, fma(ey, ey, 0.0f));\n"
"                if (d2 >= 1.0f || d2 <= 0.36f) continue;\n"
"                m = fma(fma(d2 - 0.36f, 1.0f - d2, 0.0f), 9.765625f, 0.0f);\n"
"                have_exey = true;\n"
"            } else if (p.shape == 1) {\n"
"                float eu = fx_div(u, lx);\n"
"                float ev = fx_div(v, ly);\n"
"                float d2 = fma(eu, eu, fma(ev, ev, 0.0f));\n"
"                if (d2 >= 1.0f) continue;\n"
"                m = 1.0f - d2;\n"
"            } else {\n"
"                float eu = fx_div(u, lx);\n"
"                float ev = fx_div(v, ly);\n"
"                float d2a = fma(eu, eu, fma(ev, ev, 0.0f));\n"
"                float mA = (d2a < 1.0f) ? 1.0f - d2a : 0.0f;\n"
"                float eu2 = fx_div(v, lx);\n"
"                float ev2 = fx_div(u, ly);\n"
"                float d2b = fma(eu2, eu2, fma(ev2, ev2, 0.0f));\n"
"                float mB = (d2b < 1.0f) ? 1.0f - d2b : 0.0f;\n"
"                m = max(mA, mB);\n"
"                if (m <= 0.0f) continue;\n"
"            }\n"
"            if (!have_exey) { ex = fx_div(dx, s.r); ey = fx_div(dy, s.r); }\n"
"            float a = fma(m, fma(s.shy, ey, fma(s.shx, ex, 1.0f)), 0.0f);\n"
"            a = fma(s.env, a, 0.0f);\n"
"            if (a < 0.0f) a = 0.0f;\n"
"            uint i = (uint)sy * (uint)p.w + (uint)sx;\n"
"            float ar = fma(s.cr, a, 0.5f); atomic_fetch_add_explicit(accR + i, (uint)ar, memory_order_relaxed);\n"
"            float ag = fma(s.cg, a, 0.5f); atomic_fetch_add_explicit(accG + i, (uint)ag, memory_order_relaxed);\n"
"            float ab = fma(s.cb, a, 0.5f); atomic_fetch_add_explicit(accB + i, (uint)ab, memory_order_relaxed);\n"
"        }\n"
"    }\n"
"}\n"
"\n"
"kernel void compose(device uint8_t *px [[buffer(0)]],\n"
"                    device uint *accR [[buffer(1)]],\n"
"                    device uint *accG [[buffer(2)]],\n"
"                    device uint *accB [[buffer(3)]],\n"
"                    constant CompP &p [[buffer(4)]],\n"
"                    uint tid [[thread_position_in_grid]])\n"
"{\n"
"    if (tid >= (uint)p.npix) return;\n"
"    /* base removed: out = dot accumulation, 255-clamped */\n"
"    int i3 = (int)tid * 3;\n"
"    px[i3]     = (uint8_t)min(255u, accR[tid]);\n"
"    px[i3 + 1] = (uint8_t)min(255u, accG[tid]);\n"
"    px[i3 + 2] = (uint8_t)min(255u, accB[tid]);\n"
"}\n"
"/* ---- vid.glitch: mirror of core/glitch.c's per-pixel composition. ---- */\n"
"/* The per-frame derived state (burst gate, band/block/scan geometry,\n"
" * tear strip, split magnitude) is computed host-side in\n"
" * metal_vid_glitch with the same expressions and fx_rand01 — this kernel\n"
" * is the per-pixel pass only, integer except the noise term. */\n"
"struct VGBand { int y0, hgt, dx; };\n"
"struct VGBlock { int x0, y0, w, h, mode, ox, oy, sr, sg, sb; };\n"
"struct VGScan { int row, mode, dx, fl; };\n"
"struct VGState {\n"
"    int w, h, stride;\n"
"    uint seed, t;\n"
"    float noise_m;\n"
"    int k, dir, levels;\n"
"    VGBand band[12];\n"
"    VGBlock block[8];\n"
"    VGScan scan[40];\n"
"    int tear_y0, tear_hgt, tear_dy;\n"
"    int fwdx, fwdy;\n"
"};\n"
"int vgposter(int v, int levels) {\n"
"    int idx = (v * levels + 127) / 255; /* 0..levels */\n"
"    return (idx * 255) / levels;\n"
"}\n"
"kernel void vidglitch(device const uint8_t *src [[buffer(0)]],\n"
"                      device uint8_t *dst [[buffer(1)]],\n"
"                      constant VGState &p [[buffer(2)]],\n"
"                      uint tid [[thread_position_in_grid]])\n"
"{\n"
"    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w);\n"
"    int y = (int)(tid / (uint)p.w);\n"
"\n"
"    int bxoff = 0;\n"
"    for (int b = 0; b < 12; b++)\n"
"        if (p.band[b].hgt > 0 && y >= p.band[b].y0 && y < p.band[b].y0 + p.band[b].hgt) { bxoff = p.band[b].dx; break; }\n"
"    int sdx = 0, sfl = 0;\n"
"    for (int i = 0; i < 40; i++)\n"
"        if (p.scan[i].row == y) { if (p.scan[i].mode == 0) sdx = p.scan[i].dx; else sfl = p.scan[i].fl; break; }\n"
"    int dy = (p.tear_hgt > 0 && y >= p.tear_y0 && y < p.tear_y0 + p.tear_hgt) ? p.tear_dy : 0;\n"
"\n"
"    int x0 = x + p.fwdx; if (x0 < 0) x0 = 0; if (x0 >= p.w) x0 = p.w - 1;\n"
"    int y0 = y + p.fwdy; if (y0 < 0) y0 = 0; if (y0 >= p.h) y0 = p.h - 1;\n"
"    int sy = y0 - dy; if (sy < 0) sy = 0; if (sy >= p.h) sy = p.h - 1;\n"
"    int sx = x0 + bxoff + sdx; if (sx < 0) sx = 0; if (sx >= p.w) sx = p.w - 1;\n"
"\n"
"    int mode = -1, ox = 0, oy = 0, sr = 0, sg = 0, sb = 0;\n"
"    for (int i = 0; i < 8; i++) {\n"
"        if (p.block[i].w > 0 && x >= p.block[i].x0 && x < p.block[i].x0 + p.block[i].w &&\n"
"            y >= p.block[i].y0 && y < p.block[i].y0 + p.block[i].h) {\n"
"            mode = p.block[i].mode; ox = p.block[i].ox; oy = p.block[i].oy;\n"
"            sr = p.block[i].sr; sg = p.block[i].sg; sb = p.block[i].sb;\n"
"            break;\n"
"        }\n"
"    }\n"
"    if (mode == 0) {\n"
"        sx = x0 + ox; if (sx < 0) sx = 0; if (sx >= p.w) sx = p.w - 1;\n"
"        sy = y0 + oy; if (sy < 0) sy = 0; if (sy >= p.h) sy = p.h - 1;\n"
"    }\n"
"    int rx = sx + p.dir * p.k; if (rx < 0) rx = 0; if (rx >= p.w) rx = p.w - 1;\n"
"    int bx = sx - p.dir * p.k; if (bx < 0) bx = 0; if (bx >= p.w) bx = p.w - 1;\n"
"\n"
"    int base = sy * p.stride;\n"
"    int cr = (int)src[base + rx * 3 + 0];\n"
"    int cg = (int)src[base + sx * 3 + 1];\n"
"    int cb = (int)src[base + bx * 3 + 2];\n"
"    if (sfl > 0) { cr = (cr * sfl) / 100; cg = (cg * sfl) / 100; cb = (cb * sfl) / 100; }\n"
"    if (mode == 1) { cr = 255 - cr; cg = 255 - cg; cb = 255 - cb; }\n"
"    if (mode == 2) { cr = sr; cg = sg; cb = sb; }\n"
"    if (p.levels > 1) { cr = vgposter(cr, p.levels); cg = vgposter(cg, p.levels); cb = vgposter(cb, p.levels); }\n"
"    int n = 0;\n"
"    if (p.noise_m > 0.0f) {\n"
"        uint pid = (uint)y * (uint)p.w + (uint)x;\n"
"        /* G_NOISE = 9. The CPU (cc -O2) does three separate roundings —\n"
"         * (r-0.5) then *2.0 then *noise_m — plus the fx_round idiom\n"
"         * (biased add + truncating cast, never a builtin round).\n"
"         * fma(x,y,0.0f) is the exact mul and blocks MSL fusing the chain\n"
"         * into one rounding (s5 barrier idiom). */\n"
"        float q = fx_rand01(p.seed, p.t, pid, 9u) - 0.5f;\n"
"        float q2 = fma(q, 2.0f, 0.0f);\n"
"        float q3 = fma(q2, p.noise_m, 0.0f);\n"
"        n = (int)(q3 + (q3 >= 0.0f ? 0.5f : -0.5f));\n"
"    }\n"
"    int dr = cr + n; if (dr < 0) dr = 0; if (dr > 255) dr = 255;\n"
"    int dg = cg + n; if (dg < 0) dg = 0; if (dg > 255) dg = 255;\n"
"    int db = cb + n; if (db < 0) db = 0; if (db > 255) db = 255;\n"
"    int di = y * p.stride + x * 3;\n"
"    dst[di]     = (uint8_t)dr;\n"
"    dst[di + 1] = (uint8_t)dg;\n"
"    dst[di + 2] = (uint8_t)db;\n"
"}\n"
"/* ---- dot.spacengrave: mirror of core/dot.c's dot_spacengrave(). ---- */\n"
"/* Per-row scalars (phase, d, tri) are derived host-side (same expressions,\n"
" * same compiler), and per-pixel reads/writes are independent, so one\n"
" * per-pixel kernel over (w, h) is the whole effect: dimmed pass-through,\n"
" * or dimmed base + additive ink. Reads the src snapshot, writes dst —\n"
" * never read-modify-write one buffer (self-feedback pitfall, dot.c §5.1). */\n"
"struct RowTri { int y; float tri; float tri2; };\n"
"struct SEState {\n"
"    int w, h, stride;\n"
"    int pitch, probe;\n"
"    float halfw, inv_pitch;\n"
"    float wr, wg, wb, lv, bias, grain01, half01, tex01;\n"
"    float keep, T, knee;\n"
"    int bright, gate_on;\n"
"    int pitch2;                       /* contour (2.4) */\n"
"    float c01, inv_pitch2, halfw2;\n"
"};\n"
"kernel void spacengrave(device const uint8_t *src [[buffer(0)]],\n"
"                        device uint8_t *dst [[buffer(1)]],\n"
"                        constant SEState &p [[buffer(2)]],\n"
"                        device const RowTri *rows [[buffer(3)]],\n"
"                        device const float *phase [[buffer(4)]],\n"
"                        uint tid [[thread_position_in_grid]])\n"
"{\n"
"    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w);\n"
"    int y = (int)(tid / (uint)p.w);\n"
"    int i3 = y * p.stride + x * 3;\n"
"    /* dimmed base — the CPU's global dim pass, one rounding per byte.\n"
"     * keep = 1.0 is exact, so this reduces to the untouched source */\n"
"    float br = (float)src[i3 + 0] * p.keep + 0.5f;\n"
"    float bg = (float)src[i3 + 1] * p.keep + 0.5f;\n"
"    float bb = (float)src[i3 + 2] * p.keep + 0.5f;\n"
"    /* luma + local gradient first: the contour path (2.4) needs shx/shy\n"
"     * to tilt the stroke axis, so both branches get them here. Pure reads,\n"
"     * independent of the table lookup below. */\n"
"    float l0 = luma_at(src, p.stride, p.w, p.h, x, y);\n"
"    float shx, shy, edge;\n"
"    local_shade(src, p.stride, p.w, p.h, x, y, p.probe, l0, shx, shy, edge);\n"
"    float tri, tri2;\n"
"    if (p.c01 == 0.0f) {\n"
"        tri = rows[y].tri;\n"
"        tri2 = rows[y].tri2;\n"
"    } else {\n"
"        /* contour (step 5) — mirror of core/dot.c: u blends the row toward\n"
"         * the host-computed level-set coordinate (phase plane, buffer 4)\n"
"         * with one frame-wide weight; phase = t - floor(t), fma-pinned. */\n"
"        float fy = (float)y;\n"
"        float u = fma(p.c01, phase[(uint)y * (uint)p.w + (uint)x] - fy, fy);\n"
"        float t = fma(u, p.inv_pitch, 0.0f);\n"
"        float ph = t - floor(t);\n"
"        float d = fabs(ph - 0.25f);\n"
"        tri = (d >= p.halfw) ? 0.0f : (1.0f - fx_div(d, p.halfw));\n"
"        tri2 = 0.0f;\n"
"        if (p.tex01 > 0.0f) {\n"
"            float t2 = fma(u, p.inv_pitch2, 0.0f);\n"
"            float phase2 = t2 - floor(t2);\n"
"            float d2 = fabs(phase2 - 0.25f);\n"
"            tri2 = (d2 >= p.halfw2) ? 0.0f : (1.0f - fx_div(d2, p.halfw2));\n"
"        }\n"
"    }\n"
"    int ar = 0, ag = 0, ab = 0;\n"
"    int br2 = 0, bg2 = 0, bb2 = 0;\n"
"    if (tri > 0.0f || tri2 > 0.0f) {\n"
"        float e = edge * 4.0f;\n"
"        if (e > 1.0f) e = 1.0f; /* 0..1 local contrast */\n"
"        int pass = 1;\n"
"        if (p.gate_on != 0) {\n"
"            /* subject gate: knee + subject side of the Otsu split */\n"
"            if (e < p.knee) pass = 0;\n"
"            else pass = p.bright != 0 ? (l0 > p.T) : (l0 < p.T);\n"
"        }\n"
"        if (pass != 0) {\n"
"            /* pinned to the CPU's fused order (clang fp-contract=on emits\n"
"             * fmadd here); fast-math MSL may otherwise reassociate and round\n"
"             * a knife-edge pixel the other way. */\n"
"            float cov = fma(p.half01, l0 - 0.5f, fma(-p.grain01, e - 0.5f, p.bias));\n"
"            if (cov < 0.0f) cov = 0.0f;\n"
"            if (cov > 1.0f) cov = 1.0f;\n"
"            /* ordered-look dither, deterministic in (x, y) */\n"
"            float t = fx_rand01(0u, 0u, (uint)x, (uint)y);\n"
"            if (cov >= t) {\n"
"                float ink = fma(fma(fma(255.0f, tri, 0.0f), p.lv, 0.0f), fma(l0, 0.85f, 0.15f), 0.0f);\n"
"                ar = (int)fma(ink, p.wr, fma(ink, p.wr, 0.0f) >= 0.0f ? 0.5f : -0.5f);\n"
"                ag = (int)fma(ink, p.wg, fma(ink, p.wg, 0.0f) >= 0.0f ? 0.5f : -0.5f);\n"
"                ab = (int)fma(ink, p.wb, fma(ink, p.wb, 0.0f) >= 0.0f ? 0.5f : -0.5f);\n"
"                if (ar < 0) ar = 0;\n"
"                if (ag < 0) ag = 0;\n"
"                if (ab < 0) ab = 0;\n"
"            }\n"
"            /* second layer (2.2) — mirror of dot.c: own dither seed,\n"
"             * own baseline coverage (`texture`%), same response model. */\n"
"            if (p.tex01 > 0.0f && tri2 > 0.0f) {\n"
"            float cov2 = fma(p.half01, l0 - 0.5f, fma(-p.grain01, e - 0.5f, p.tex01));\n"
"            if (cov2 < 0.0f) cov2 = 0.0f;\n"
"            if (cov2 > 1.0f) cov2 = 1.0f;\n"
"            float t2 = fx_rand01(1u, 0u, (uint)x, (uint)y);\n"
"            if (cov2 >= t2) {\n"
"                float ink2 = fma(fma(fma(255.0f, tri2, 0.0f), p.lv, 0.0f), fma(l0, 0.85f, 0.15f), 0.0f);\n"
"                br2 = (int)fma(ink2, p.wr, fma(ink2, p.wr, 0.0f) >= 0.0f ? 0.5f : -0.5f);\n"
"                bg2 = (int)fma(ink2, p.wg, fma(ink2, p.wg, 0.0f) >= 0.0f ? 0.5f : -0.5f);\n"
"                bb2 = (int)fma(ink2, p.wb, fma(ink2, p.wb, 0.0f) >= 0.0f ? 0.5f : -0.5f);\n"
"                if (br2 < 0) br2 = 0;\n"
"                if (bg2 < 0) bg2 = 0;\n"
"                if (bb2 < 0) bb2 = 0;\n"
"            }\n"
"            }\n"
"        }\n"
"    }\n"
"    if (ar <= 0 && ag <= 0 && ab <= 0 && br2 <= 0 && bg2 <= 0 && bb2 <= 0) { /* both layers dashed off / off-stroke */\n"
"        dst[i3]     = (uint8_t)br;\n"
"        dst[i3 + 1] = (uint8_t)bg;\n"
"        dst[i3 + 2] = (uint8_t)bb;\n"
"        return;\n"
"    }\n"
"    /* frame already globally dimmed (keep) — add the ink, clip at 255 */\n"
"    int v;\n"
"    v = (int)br + ar + br2; dst[i3]     = (uint8_t)(v > 255 ? 255 : v);\n"
"    v = (int)bg + ag + bg2; dst[i3 + 1] = (uint8_t)(v > 255 ? 255 : v);\n"
"    v = (int)bb + ab + bb2; dst[i3 + 2] = (uint8_t)(v > 255 ? 255 : v);\n"
"}\n"
/* ---- batch 5 helpers: portal histogram, flow field, phase plane ---- */
"struct HistP { int w; int h; int stride; };\n"
"struct FlowP { int w; int h; int stride; int radius; };\n"
"struct BlurP { int w; int h; int r; };\n"
"struct PhaseP { int w; int h; int density; };\n"
"int clamp_idx_m(int v, int max) { return (v < 0) ? 0 : ((v > max) ? max : v); }\n"
"kernel void hist_split(device const uint8_t *px [[buffer(0)]],\n"
"                       device atomic_uint *hist [[buffer(1)]],\n"
"                       constant HistP &p [[buffer(2)]],\n"
"                       uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w);\n"
"    int y = (int)(tid / (uint)p.w);\n"
"    int i = y * p.stride + x * 3;\n"
"    float luma = fx_div(fma(0.114f, float(px[i + 2]), fma(0.299f, float(px[i]), 0.587f * float(px[i + 1]))), 255.0f);\n"
"    int b = (int)(luma * 256.0f);\n"
"    if (b > 255) b = 255;\n"
"    atomic_fetch_add_explicit(hist + b, 1u, memory_order_relaxed);\n"
"}\n"
"kernel void luma_plane(device const uint8_t *px [[buffer(0)]],\n"
"                       device float *out [[buffer(1)]],\n"
"                       constant FlowP &p [[buffer(2)]],\n"
"                       uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w);\n"
"    int y = (int)(tid / (uint)p.w);\n"
"    int i = y * p.stride + x * 3;\n"
"    out[tid] = fx_div(fma(0.114f, float(px[i + 2]), fma(0.299f, float(px[i]), 0.587f * float(px[i + 1]))), 255.0f);\n"
"}\n"
"kernel void sobel(device const float *luma [[buffer(0)]],\n"
"                  device float *jxx [[buffer(1)]],\n"
"                  device float *jxy [[buffer(2)]],\n"
"                  device float *jyy [[buffer(3)]],\n"
"                  constant FlowP &p [[buffer(4)]],\n"
"                  uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w);\n"
"    int y = (int)(tid / (uint)p.w);\n"
"    int ym = (y > 0) ? y - 1 : 0;\n"
"    int yp = (y + 1 < p.h) ? y + 1 : p.h - 1;\n"
"    int xm = (x > 0) ? x - 1 : 0;\n"
"    int xp = (x + 1 < p.w) ? x + 1 : p.w - 1;\n"
"    float gx = ((luma[ym * p.w + xp] + fma(2.0f, luma[y * p.w + xp], 0.0f)) + luma[yp * p.w + xp])\n"
"             - ((luma[ym * p.w + xm] + fma(2.0f, luma[y * p.w + xm], 0.0f)) + luma[yp * p.w + xm]);\n"
"    float gy = ((luma[yp * p.w + xm] + fma(2.0f, luma[yp * p.w + x], 0.0f)) + luma[yp * p.w + xp])\n"
"             - ((luma[ym * p.w + xm] + fma(2.0f, luma[ym * p.w + x], 0.0f)) + luma[ym * p.w + xp]);\n"
"    jxx[tid] = fma(gx, gx, 0.0f);\n"
"    jxy[tid] = fma(gx, gy, 0.0f);\n"
"    jyy[tid] = fma(gy, gy, 0.0f);\n"
"}\n"
/* Direct-sum box blur (class D): float sum over the clamped window,
 * k ascending, same window as core/flow.c box_blur. */
"kernel void blur_h(device const float *src [[buffer(0)]],\n"
"                   device float *dst [[buffer(1)]],\n"
"                   constant BlurP &p [[buffer(2)]],\n"
"                   uint row [[thread_position_in_grid]]) {\n"
"    if ((int)row >= p.h) return;\n"
"    float denom = (float)(2 * p.r + 1);\n"
"    for (int x = 0; x < p.w; x++) {\n"
"        float sum = 0.0f;\n"
"        for (int k = -p.r; k <= p.r; k++)\n"
"            sum += src[row * p.w + clamp_idx_m(x + k, p.w - 1)];\n"
"        dst[row * p.w + x] = fx_div(sum, denom);\n"
"    }\n"
"}\n"
"kernel void blur_v(device const float *src [[buffer(0)]],\n"
"                   device float *dst [[buffer(1)]],\n"
"                   constant BlurP &p [[buffer(2)]],\n"
"                   uint col [[thread_position_in_grid]]) {\n"
"    if ((int)col >= p.w) return;\n"
"    float denom = (float)(2 * p.r + 1);\n"
"    for (int y = 0; y < p.h; y++) {\n"
"        float sum = 0.0f;\n"
"        for (int k = -p.r; k <= p.r; k++)\n"
"            sum += src[clamp_idx_m(y + k, p.h - 1) * p.w + col];\n"
"        dst[y * p.w + col] = fx_div(sum, denom);\n"
"    }\n"
"}\n"
"kernel void angle_coh(device const float *jxx [[buffer(0)]],\n"
"                      device const float *jxy [[buffer(1)]],\n"
"                      device const float *jyy [[buffer(2)]],\n"
"                      device float *angle [[buffer(3)]],\n"
"                      device float *coh [[buffer(4)]],\n"
"                      constant FlowP &p [[buffer(5)]],\n"
"                      uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;\n"
"    float trace = jxx[tid] + jyy[tid];\n"
"    if (trace < 1e-12f) { angle[tid] = 0.0f; coh[tid] = 0.0f; return; }\n"
"    float theta = 0.5f * atan2(fma(2.0f, jxy[tid], 0.0f), jxx[tid] - jyy[tid]);\n"
"    float a = theta + fma(3.14159265f, 0.5f, 0.0f);\n"
"    a = fmod(a, 3.14159265f);\n"
"    if (a < 0.0f) a += 3.14159265f;\n"
"    if (a >= 3.14159265f) a = 0.0f;\n"
"    angle[tid] = a;\n"
"    float diff = jxx[tid] - jyy[tid];\n"
"    float num = fma(diff, diff, 0.0f) + fma(fma(4.0f, jxy[tid], 0.0f), jxy[tid], 0.0f);\n"
"    float c = fx_div(crsqrt(num), trace);\n"
"    if (c < 0.0f) c = 0.0f;\n"
"    if (c > 1.0f) c = 1.0f;\n"
"    coh[tid] = c;\n"
"}\n"
"kernel void mark_cs(device const float *angle [[buffer(0)]],\n"
"                    device float *cs [[buffer(1)]],\n"
"                    constant FlowP &p [[buffer(2)]],\n"
"                    uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;\n"
"    cs[2 * tid] = cos(angle[tid]);\n"
"    cs[2 * tid + 1] = sin(angle[tid]);\n"
"}\n"
"kernel void phase_map(device float *plane [[buffer(0)]],\n"
"                      constant PhaseP &p [[buffer(1)]],\n"
"                      uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;\n"
"    float k = fma((float)p.density, 0.02f, 0.0f);\n"
"    float a = 1.0f + k;\n"
"    float hk = -0.5f * k;\n"
"    float scale = 0.25f * (float)p.h;\n"
"    float lb = plane[tid];\n"
"    float g = fma(fma(hk, lb, a), lb, 0.0f);\n"
"    plane[tid] = fma(scale, g, 0.0f);\n"
"}\n"
"/* ---- dotpipe --look (Metal only, v3 plan): float4 frame buffers ---- */\n"
"struct LookP { int w; int h; int stride; int stage; int frame; float p[LOOK_NPARAMS]; int i0; int i1; int i2; int i3; float fx; float fy; float fr; float ox; float oy; };\n"
"kernel void look_upload(device const uint8_t *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)(p.w * p.h)) return;\n"
"    int i = (int)(tid / (uint)p.w) * p.stride + (int)(tid % (uint)p.w) * 3;\n"
"    dst[tid] = float4(float(src[i]), float(src[i + 1]), float(src[i + 2]), 1.0f);\n"
"}\n"
"kernel void look_download(device const float4 *src [[buffer(0)]], device uint8_t *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)(p.w * p.h)) return;\n"
"    float4 c = src[tid];\n"
"    int i = (int)(tid / (uint)p.w) * p.stride + (int)(tid % (uint)p.w) * 3;\n"
"    dst[i]     = (uint8_t)min(255.0f, max(0.0f, c.x + 0.5f));\n"
"    dst[i + 1] = (uint8_t)min(255.0f, max(0.0f, c.y + 0.5f));\n"
"    dst[i + 2] = (uint8_t)min(255.0f, max(0.0f, c.z + 0.5f));\n"
"}\n"
"float4 look_sample(device const float4 *src, int w, int h, float sx, float sy);\n"
"float look_relief_brightness(device const float4 *src, int w, int h, float cx, float cy, float r) {\n"
"    /* Tent-weighted brightness over +-r (5x5 taps at -r, -r/2, 0, r/2, r):\n"
"     * a blurred, not sharp, driver, so a large relief amp does not tear\n"
"     * the face along hard edges. */\n"
"    float sum = 0.0f;\n"
"    for (int dy = -2; dy <= 2; dy++) for (int dx = -2; dx <= 2; dx++) {\n"
"        float4 n = look_sample(src, w, h, cx + dx * 0.5f * r, cy + dy * 0.5f * r);\n"
"        float lum = (0.299f * n.x + 0.587f * n.y + 0.114f * n.z) / 255.0f;\n"
"        sum += (3.0f - fabs((float)dx)) * (3.0f - fabs((float)dy)) * lum;\n"
"    }\n"
"    return sum / 81.0f;\n"
"}\n"
"float3 look_sway_rotate(float3 v, float cyaw, float syaw, float cpitch, float spitch) {\n"
"    /* Yaw about the vertical axis, then pitch about the horizontal axis.\n"
"     * v.z is depth toward the camera, so larger z swings further. */\n"
"    float x1 = v.x * cyaw + v.z * syaw;\n"
"    float z1 = -v.x * syaw + v.z * cyaw;\n"
"    float y1 = v.y * cpitch - z1 * spitch;\n"
"    float z2 = v.y * spitch + z1 * cpitch;\n"
"    return float3(x1, y1, z2);\n"
"}\n"
"float2 look_sway_preimage(float dx, float dy, float z, float zoom, float cyaw, float syaw, float cpitch, float spitch) {\n"
"    /* Inverse of the rotated projection for assumed depth z: guess the\n"
"     * rotated point (dx/s, dy/s, current rotated depth), un-rotate it\n"
"     * to the lattice point, and repeat until the scale settles. */\n"
"    float px = dx; float py = dy;\n"
"    for (int it = 0; it < 8; it++) {\n"
"        float3 r = look_sway_rotate(float3(px, py, z), cyaw, syaw, cpitch, spitch);\n"
"        float s = zoom / max(zoom - r.z, 1.0f);\n"
"        float ty = dy / s; float tz = r.z;\n"
"        float y1 = ty * cpitch + tz * spitch;\n"
"        float z1 = -ty * spitch + tz * cpitch;\n"
"        px = (dx / s) * cyaw - z1 * syaw;\n"
"        py = y1;\n"
"    }\n"
"    return float2(px, py);\n"
"}\n"
"float look_shimmer_factor(int ci, int cj, int frame, float lum, float a) {\n"
"    /* Shimmer (p19): deterministic hash of dot identity (ci,cj) and\n"
"     * frame bucket (frame/3: new value every 3 frames, held 3 frames).\n"
"     * No screen position, no per-render randomness; strength scales\n"
"     * with source brightness, so dark dots barely flicker. */\n"
"    uint h = (uint)ci * 374761393u ^ (uint)cj * 668265263u ^ (uint)(frame / 3) * 2246822519u;\n"
"    h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;\n"
"    float u = (float)(h & 0xFFFFu) / 65535.0f;\n"
"    return 1.0f + a * clamp(lum, 0.0f, 1.0f) * (2.0f * u - 1.0f);\n"
"}\n"
"float4 look_sample(device const float4 *src, int w, int h, float sx, float sy) {\n"
"    sx = clamp(sx, 0.0f, (float)(w - 1));\n"
"    sy = clamp(sy, 0.0f, (float)(h - 1));\n"
"    int x0 = (int)floor(sx); int y0 = (int)floor(sy);\n"
"    int x1 = min(x0 + 1, w - 1); int y1 = min(y0 + 1, h - 1);\n"
"    float fx = sx - (float)x0; float fy = sy - (float)y0;\n"
"    float4 a = src[y0 * w + x0], b = src[y0 * w + x1], c2 = src[y1 * w + x0], d = src[y1 * w + x1];\n"
"    return mix(mix(a, b, fx), mix(c2, d, fx), fy);\n"
"}\n"
"kernel void look_glow_down(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {\n"
"    /* 2x2 average of src (p.w x p.h) into dst (p.w/2 x p.h/2), with the\n"
"     * threshold applied first (p0 = threshold 0..1, in 0..255 domain). */\n"
"    int ow = p.w / 2; int oh = p.h / 2;\n"
"    if (tid >= (uint)(ow * oh)) return;\n"
"    int x = (int)(tid % (uint)ow); int y = (int)(tid / (uint)ow);\n"
"    /* Threshold once (i0 == 1, first level only): src = max(c - thr, 0) /\n"
"     * (1 - thr). Deeper levels are a plain 2x2 average -- re-applying the\n"
"     * threshold would subtract it again and kill mid-bright pixels. */\n"
"    float thr = p.p[GL_THRESHOLD] * 255.0f;\n"
"    float4 sum = float4(0.0f);\n"
"    for (int dy = 0; dy < 2; dy++) for (int dx = 0; dx < 2; dx++) {\n"
"        float4 c = src[(y * 2 + dy) * p.w + (x * 2 + dx)];\n"
"        if (p.i0 == 1) sum += float4(max(c.x - thr, 0.0f), max(c.y - thr, 0.0f), max(c.z - thr, 0.0f), 0.0f);\n"
"        else sum += c;\n"
"    }\n"
"    dst[tid] = (p.i0 == 1) ? sum * 0.25f / max(1.0f - p.p[GL_THRESHOLD], 0.001f) : sum * 0.25f;\n"
"}\n"
"kernel void look_box_h(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)(p.w * p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w); int y = (int)(tid / (uint)p.w);\n"
"    int r = p.i0;\n"
"    float4 sum = float4(0.0f);\n"
"    for (int k = -r; k <= r; k++) {\n"
"        int xx = min(max(x + k, 0), p.w - 1);\n"
"        sum += src[y * p.w + xx];\n"
"    }\n"
"    dst[tid] = sum / float(2 * r + 1);\n"
"}\n"
"kernel void look_box_v(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)(p.w * p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w); int y = (int)(tid / (uint)p.w);\n"
"    int r = p.i0;\n"
"    float4 sum = float4(0.0f);\n"
"    for (int k = -r; k <= r; k++) {\n"
"        int yy = min(max(y + k, 0), p.h - 1);\n"
"        sum += src[yy * p.w + x];\n"
"    }\n"
"    dst[tid] = sum / float(2 * r + 1);\n"
"}\n"
"kernel void look_glow_add(device const float4 *orig [[buffer(0)]], device const float4 *glow [[buffer(1)]], device float4 *dst [[buffer(2)]], constant LookP &p [[buffer(3)]], uint tid [[thread_position_in_grid]]) {\n"
"    /* orig: p.w x p.h; glow: p.i1 x p.i2 (downsampled). Bilinear upsample\n"
"     * + intensity-scaled add, clamped. p0 = intensity. */\n"
"    if (tid >= (uint)(p.w * p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w); int y = (int)(tid / (uint)p.w);\n"
"    float gx = (p.i1 > 1) ? (float)x * (float)(p.i1 - 1) / (float)(p.w - 1) : 0.0f;\n"
"    float gy = (p.i2 > 1) ? (float)y * (float)(p.i2 - 1) / (float)(p.h - 1) : 0.0f;\n"
"    int x0 = (int)floor(gx); int y0 = (int)floor(gy);\n"
"    int x1 = min(x0 + 1, p.i1 - 1); int y1 = min(y0 + 1, p.i2 - 1);\n"
"    float fx = gx - (float)x0; float fy = gy - (float)y0;\n"
"    float4 g = mix(mix(glow[y0 * p.i1 + x0], glow[y0 * p.i1 + x1], fx), mix(glow[y1 * p.i1 + x0], glow[y1 * p.i1 + x1], fx), fy);\n"
"    /* GL_COLOR_R..GL_COLOR_B = glow colour (0..255), GL_AMOUNT = amount: tint the glow wash */\n"
"    if (p.p[GL_AMOUNT] > 0.001f) { float l = max(g.x, max(g.y, g.z)); g = float4(mix(g.x, p.p[GL_COLOR_R] * (l / 255.0f), p.p[GL_AMOUNT]), mix(g.y, p.p[GL_COLOR_G] * (l / 255.0f), p.p[GL_AMOUNT]), mix(g.z, p.p[GL_COLOR_B] * (l / 255.0f), p.p[GL_AMOUNT]), 1.0f); }\n"
"    float4 o = orig[tid];\n"
"    dst[tid] = float4(min(255.0f, o.x + p.p[GL_INTENSITY] * g.x), min(255.0f, o.y + p.p[GL_INTENSITY] * g.y), min(255.0f, o.z + p.p[GL_INTENSITY] * g.z), 1.0f);\n"
"}\n"
"kernel void look_diffuse(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], device float4 *err [[buffer(2)]], constant LookP &p [[buffer(3)]]) {\n"
"    /* One thread per row (dispatched serially): carry error along x,\n"
"     * write the down-error for the next row into err[x]. Palette colours\n"
"     * are packed 0xRRGGBB in i0..i3, count in p1, error_across in p0. */\n"
"    int y = p.frame;\n"
"    float4 carry = float4(0.0f);\n"
"    for (int x = 0; x < p.w; x++) {\n"
"        float4 v = src[y * p.w + x] + carry;\n"
"        if (y > 0) v += err[x];\n"
"        float bestD = 1e18f; float4 best = float4(0.0f);\n"
"        int cnt = (int)(p.p[DF_COUNT] + 0.5f); if (cnt < 1) cnt = 1; if (cnt > 4) cnt = 4;\n"
"        for (int c = 0; c < cnt; c++) {\n"
"            int cv = (c == 0) ? p.i0 : ((c == 1) ? p.i1 : ((c == 2) ? p.i2 : p.i3));\n"
"            float4 col = float4((float)((cv >> 16) & 255), (float)((cv >> 8) & 255), (float)(cv & 255), 1.0f);\n"
"            float d = (v.x - col.x) * (v.x - col.x) + (v.y - col.y) * (v.y - col.y) + (v.z - col.z) * (v.z - col.z);\n"
"            if (d < bestD) { bestD = d; best = col; }\n"
"        }\n"
"        dst[y * p.w + x] = best;\n"
"        float4 e = v - best;\n"
"        carry = e * p.p[DF_ERROR_ACROSS];\n"
"        err[x] = e * (1.0f - p.p[DF_ERROR_ACROSS]);\n"
"    }\n"
"}\n"
"kernel void look_dashes(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {\n"
"    /* One thread per row of cells (tid = row). Carry brightness along\n"
"     * the row; a white dash when the total reaches 0.5. No carry between\n"
"     * rows, so dashes line up into vertical strings. */\n"
"    float scale = (float)p.w / 720.0f;\n"
"    int ch = (int)round(p.p[DA_CELL_H] * scale); if (ch < 1) ch = 1;\n"
"    int dh = (int)round(p.p[DA_DASH_H] * scale); if (dh < 1) dh = 1; if (dh > ch) dh = ch;\n"
"    if (tid >= (uint)((p.h + ch - 1) / ch)) return;\n"
"    int y0 = (int)tid * ch;\n"
"    int y1 = min(y0 + ch, p.h);\n"
"    float cw = max(1.0f, p.p[DA_CELL_W] * scale);\n"
"    float wamp = p.p[DA_WAVE_AMP] * scale;\n"
"    float wper = p.p[DA_WAVE_PERIOD] * scale; if (wper <= 0.0f) wper = 1.0f;\n"
"    float offset = wamp * sin(6.28318530718f * ((float)y0 / wper + p.p[DA_WAVE_SPEED] * (float)p.frame / 30.0f));\n"
"    for (int y = y0; y < y1; y++)\n"
"        for (int x = 0; x < p.w; x++)\n"
"            dst[y * p.w + x] = float4(0.0f, 0.0f, 0.0f, 1.0f);\n"
"    float carry = 0.0f;\n"
"    float sy = (float)y0 + (float)ch * 0.5f;\n"
"    int i0 = (int)floor((-offset - cw) / cw);\n"
"    for (int i = i0; (float)i * cw + offset < (float)p.w; i++) {\n"
"        float left = (float)i * cw + offset;\n"
"        float right = left + cw;\n"
"        float4 s = look_sample(src, p.w, p.h, left + cw * 0.5f, sy);\n"
"        float lum = (0.299f * s.x + 0.587f * s.y + 0.114f * s.z) / 255.0f;\n"
"        float total = lum + carry;\n"
"        bool dash = total >= 0.5f;\n"
"        carry = (total - (dash ? 1.0f : 0.0f)) * p.p[DA_CARRY];\n"
"        if (dash) {\n"
"            int x0 = max(0, min(p.w, (int)round(left)));\n"
"            int x1 = max(0, min(p.w, (int)round(right)));\n"
"            for (int y = y0; y < min(y0 + dh, p.h); y++)\n"
"                for (int x = x0; x < x1; x++)\n"
"                    dst[y * p.w + x] = float4(255.0f, 255.0f, 255.0f, 1.0f);\n"
"        }\n"
"    }\n"
"}\n"
"kernel void look_composite(device const uint8_t *orig [[buffer(0)]], device const float4 *cur [[buffer(1)]], device float4 *dst [[buffer(2)]], constant LookP &p [[buffer(3)]], uint tid [[thread_position_in_grid]]) {\n"
"    /* Blend cur (stage input) with the untouched 8-bit frame (orig).\n"
"     * p0 = opacity 0..1, p1 = mode (0 Normal, 1 Add). */\n"
"    if (tid >= (uint)(p.w * p.h)) return;\n"
"    float a = clamp(p.p[CO_OPACITY], 0.0f, 1.0f);\n"
"    float4 o = float4((float)orig[tid * 3], (float)orig[tid * 3 + 1], (float)orig[tid * 3 + 2], 1.0f);\n"
"    float4 c = cur[tid];\n"
"    if (p.p[CO_MODE] < 0.5f) {\n"
"        dst[tid] = mix(o, c, a);\n"
"    } else {\n"
"        dst[tid] = float4(min(255.0f, o.x + c.x * a), min(255.0f, o.y + c.y * a), min(255.0f, o.z + c.z * a), 1.0f);\n"
"    }\n"
"}\n"
"kernel void look_stage(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)(p.w * p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w);\n"
"    int y = (int)(tid / (uint)p.w);\n"
"    float cx = (float)(p.w - 1) * 0.5f;\n"
"    float cy = (float)(p.h - 1) * 0.5f;\n"
"    float4 c = src[tid];\n"
"    switch (p.stage) {\n"
"    case 1: { /* curves: 4 control points in CU_PT0X..CU_PT3Y, monotone cubic Hermite */\n"
"        float px[4], py[4];\n"
"        px[0] = p.p[CU_PT0X]; py[0] = p.p[CU_PT0Y]; px[1] = p.p[CU_PT1X]; py[1] = p.p[CU_PT1Y];\n"
"        px[2] = p.p[CU_PT2X]; py[2] = p.p[CU_PT2Y]; px[3] = p.p[CU_PT3X]; py[3] = p.p[CU_PT3Y];\n"
"        float t01 = c.x / 255.0f; /* red channel; other channels follow */\n"
"        int seg = 0;\n"
"        if (t01 > px[2]) seg = 2; else if (t01 > px[1]) seg = 1;\n"
"        float h0 = px[1] - px[0], h1 = px[2] - px[1], h2 = px[3] - px[2];\n"
"        float m0, m1, m2, m3;\n"
"        float s0 = (h0 > 0.0f) ? (py[1] - py[0]) / h0 : 0.0f;\n"
"        float s1 = (h1 > 0.0f) ? (py[2] - py[1]) / h1 : 0.0f;\n"
"        float s2 = (h2 > 0.0f) ? (py[3] - py[2]) / h2 : 0.0f;\n"
"        m0 = s0;\n"
"        m3 = s2;\n"
"        m1 = (s0 * s1 > 0.0f) ? 2.0f / (1.0f / s0 + 1.0f / s1) : 0.0f;\n"
"        m2 = (s1 * s2 > 0.0f) ? 2.0f / (1.0f / s1 + 1.0f / s2) : 0.0f;\n"
"        float out[3];\n"
"        for (int ch = 0; ch < 3; ch++) {\n"
"            float v = (ch == 0) ? c.x : ((ch == 1) ? c.y : c.z);\n"
"            float t = v / 255.0f;\n"
"            int sg = (t > px[2]) ? 2 : ((t > px[1]) ? 1 : 0);\n"
"            float h = px[sg + 1] - px[sg];\n"
"            float u = (h > 0.0f) ? (t - px[sg]) / h : 0.0f;\n"
"            float mm = (sg == 0) ? m0 : ((sg == 1) ? m1 : m2);\n"
"            float mn = (sg == 0) ? m1 : ((sg == 1) ? m2 : m3);\n"
"            float u2 = u*u, u3 = u2*u;\n"
"            float val = (2.0f*u3 - 3.0f*u2 + 1.0f) * py[sg] + (u3 - 2.0f*u2 + u) * h * mm\n"
"                      + (-2.0f*u3 + 3.0f*u2) * py[sg + 1] + (u3 - u2) * h * mn;\n"
"            if (ch == 2 && p.i0 != 0) val += (float)p.i0 * 0.01f * 4.0f * t * (1.0f - t);\n"
"            out[ch] = clamp(val, 0.0f, 1.0f) * 255.0f;\n"
"        }\n"
"        dst[tid] = float4(out[0], out[1], out[2], 1.0f);\n"
"        return; }\n"
"    case 2: { /* exposure: c' = (c * 2^exposure + offset)^(1/gamma), c in 0..1 */\n"
"        if (p.p[EX_GAMMA] == 0.0f) { dst[tid] = c; return; } \n"
"        float e = pow(2.0f, p.p[EX_EXPOSURE]);\n"
"        float inv = 1.0f / p.p[EX_GAMMA];\n"
"        dst[tid] = float4(clamp(pow(clamp(c.x / 255.0f * e + p.p[EX_OFFSET], 0.0f, 1e9), inv), 0.0f, 1.0f) * 255.0f,\n"
"                          clamp(pow(clamp(c.y / 255.0f * e + p.p[EX_OFFSET], 0.0f, 1e9), inv), 0.0f, 1.0f) * 255.0f,\n"
"                          clamp(pow(clamp(c.z / 255.0f * e + p.p[EX_OFFSET], 0.0f, 1e9), inv), 0.0f, 1.0f) * 255.0f, 1.0f);\n"
"        return; }\n"
"    case 3: { /* transform: scale about centre, bilinear */\n"
"        float sc = p.p[TF_SCALE] / 100.0f;\n"
"        if (sc == 0.0f) { dst[tid] = c; return; }\n"
"        float sx = cx + ((float)x - cx) / sc;\n"
"        float sy = cy + ((float)y - cy) / sc;\n"
"        dst[tid] = look_sample(src, p.w, p.h, sx, sy);\n"
"        return; }\n"
"    case 4: { /* ccball: balls on a pitch_px grid, colour from cell centre.\n"
"               * p0 pitch_px, p1 size %, p2 shading -100..0, p3 displace,\n"
"               * p4 property (0 bright,1 sat,2 R,3 G,4 B), p5 scatter px @1920,\n"
"               * p6 coloring (0 Crisp, 1 Medium), p12 key_lo, p13 key_hi (0,0 = off).\n"
"               * Nearest (largest z) wins.\n"
"               * Displacement is radial about the centre, so a ball covering\n"
"               * this pixel has its un-displaced centre on the c->p ray; walk\n"
"               * that segment (plus a 3x3 around the pixel's own cell). */\n"
"        float pitch = max(p.p[CC_PITCH_PX], 1.0f);\n"
"        /* rows (p18): row pitch = ratio x column pitch; 0 = off, square lattice. The bend comes from the depth projection below (displace / relief / sway), not from any screen-space warp. */\n"
"        float rowPitch = pitch * ((p.p[CC_ROWS] > 0.0f) ? p.p[CC_ROWS] : 1.0f);\n"
"        float rad = pitch * p.p[CC_SIZE] / 200.0f;\n"
"        if (rad <= 0.0f) { dst[tid] = float4(0.0f, 0.0f, 0.0f, 1.0f); return; }\n"
"        float shad = p.p[CC_SHADING] / 100.0f;\n"
"        float zoom = 2666.7f * (float)p.w / 1920.0f;\n"
"        float scatter = p.p[CC_SCATTER] * (float)p.w / 1920.0f;\n"
"        bool crisp = p.p[CC_COLORING] < 0.5f;\n"
"        bool keyOn = p.p[CC_KEY_HI] > p.p[CC_KEY_LO];\n"
"        float bestZ = -1e9f;\n"
"        float4 best = float4(0.0f, 0.0f, 0.0f, 1.0f);\n"
"        float dispA = fabs(p.p[CC_DISPLACE]);\n"
"        float tlo = zoom / (zoom + dispA);\n"
"        float thi = zoom / max(zoom - dispA, 1.0f);\n"
"        float q0x = cx + ((float)x - cx) * tlo;\n"
"        float q0y = cy + ((float)y - cy) * tlo;\n"
"        float q1x = cx + ((float)x - cx) * thi;\n"
"        float q1y = cy + ((float)y - cy) * thi;\n"
"        /* widen segment by rad + scatter along the ray */\n"
"        float dxr = (float)x - cx, dyr = (float)y - cy;\n"
"        float seg0 = sqrt(dxr * dxr + dyr * dyr);\n"
"        float ux = (seg0 > 1e-6f) ? dxr / seg0 : 1.0f;\n"
"        float uy = (seg0 > 1e-6f) ? dyr / seg0 : 0.0f;\n"
"        float widen = rad + scatter;\n"
"        q0x -= ux * widen; q0y -= uy * widen;\n"
"        q1x += ux * widen; q1y += uy * widen;\n"
"        float sxd = q1x - q0x, syd = q1y - q0y;\n"
"        float seg = sqrt(sxd * sxd + syd * syd);\n"
"        float step = max(min(pitch, rowPitch) * 0.5f, 1.0f);\n"
"        int nsteps = (int)ceil(seg / step) + 1;\n"
"        if (nsteps > 512) nsteps = 512;\n"
"        int lastCi = -1000000, lastCj = -1000000;\n"
"        for (int s = 0; s <= nsteps; s++) {\n"
"            float u = (nsteps > 0) ? (float)s / (float)nsteps : 0.0f;\n"
"            int ci = (int)floor((q0x + (q1x - q0x) * u) / pitch);\n"
"            int cj = (int)floor((q0y + (q1y - q0y) * u) / rowPitch);\n"
"            if (ci == lastCi && cj == lastCj) continue;\n"
"            lastCi = ci; lastCj = cj;\n"
"            if (ci < 0 || cj < 0) continue;\n"
"            float px = ((float)ci + 0.5f) * pitch;\n"
"            float py = ((float)cj + 0.5f) * rowPitch;\n"
"            int sx = clamp((int)floor(px + 0.5f), 0, p.w - 1);\n"
"            int sy = clamp((int)floor(py + 0.5f), 0, p.h - 1);\n"
"            float4 col = src[sy * p.w + sx];\n"
"            float mx = max(col.x, max(col.y, col.z));\n"
"            float mn = min(col.x, min(col.y, col.z));\n"
"            float prop = (p.p[CC_PROPERTY] < 0.5f) ? (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f\n"
"                     : (p.p[CC_PROPERTY] < 1.5f) ? ((mx > 0.0f) ? (mx - mn) / mx : 0.0f)\n"
"                     : (p.p[CC_PROPERTY] < 2.5f) ? col.x / 255.0f\n"
"                     : (p.p[CC_PROPERTY] < 3.5f) ? col.y / 255.0f : col.z / 255.0f;\n"
"            float z = p.p[CC_DISPLACE] * clamp(prop, 0.0f, 1.0f);\n"
"            float f = zoom / max(zoom - z, 1.0f);\n"
"                float qx = cx + (px - cx) * f;\n"
"                float qy = cy + (py - cy) * f;\n"
"            if (scatter != 0.0f) {\n"
"                uint h = (uint)ci * 374761393u + (uint)cj * 668265263u + 2246822519u;\n"
"                h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;\n"
"                qx += ((float)(h & 0xFFFFu) / 32767.0f - 1.0f) * scatter;\n"
"                qy += ((float)((h >> 16) & 0xFFFFu) / 32767.0f - 1.0f) * scatter;\n"
"            }\n"
"            float ddx = (float)x - qx, ddy = (float)y - qy;\n"
"            float r = sqrt(ddx * ddx + ddy * ddy) / rad;\n"
"            float alpha = crisp ? 1.0f : clamp((1.0f - r) / 0.35f, 0.0f, 1.0f);\n"
"            if (!crisp) alpha = alpha * alpha * (3.0f - 2.0f * alpha);\n"
"            if (r > 1.0f || alpha <= 0.0f) continue;\n"
"            float shade = 1.0f + shad * (1.0f - sqrt(max(1.0f - r * r, 0.0f)));\n"
"            /* key: brightness below p12 goes black, above p13 is kept,\n"
"             * smoothstep between; applied to the cell-centre colour\n"
"             * before the dot is written. */\n"
"            /* shimmer (p19): per-dot brightness flicker, hash of (ci, cj) +\n"
"             * frame/3 bucket, scaled by source brightness. 0 = off. */\n"
"            if (p.p[CC_SHIMMER] > 0.0f) {\n"
"                float slum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;\n"
"                col *= look_shimmer_factor(ci, cj, p.frame, slum, p.p[CC_SHIMMER]);\n"
"            }\n"
"            if (keyOn) {\n"
"                float lum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;\n"
"                float kt = clamp((lum - p.p[CC_KEY_LO]) / (p.p[CC_KEY_HI] - p.p[CC_KEY_LO]), 0.0f, 1.0f);\n"
"                col *= kt * kt * (3.0f - 2.0f * kt);\n"
"            }\n"
"            if (z > bestZ + 1e-6f) { bestZ = z; best = col * (shade * alpha); }\n"
"        }\n"
"        dst[tid] = best;\n"
"        return; }\n"
"    case 5: { /* tint: mix(black_to, white_to, luma), blended by amount */\n"
"        float lum = (0.299f * c.x + 0.587f * c.y + 0.114f * c.z) / 255.0f;\n"
"        float a = p.p[TI_AMOUNT];\n"
"        dst[tid] = float4(c.x * (1.0f - a) + (p.p[TI_BLACK_R] + (p.p[TI_WHITE_R] - p.p[TI_BLACK_R]) * lum) * a,\n"
"                          c.y * (1.0f - a) + (p.p[TI_BLACK_G] + (p.p[TI_WHITE_G] - p.p[TI_BLACK_G]) * lum) * a,\n"
"                          c.z * (1.0f - a) + (p.p[TI_BLACK_B] + (p.p[TI_WHITE_B] - p.p[TI_BLACK_B]) * lum) * a, 1.0f);\n"
"        return; }\n"
"    case 9: { /* edges: Sobel magnitude on luma, inverted (bright lines on black) */\n"
"        float amt = clamp(p.p[ED_AMOUNT], 0.0f, 1.0f);\n"
"        float gx = 0.0f, gy = 0.0f;\n"
"        for (int dy = -1; dy <= 1; dy++) for (int dx = -1; dx <= 1; dx++) {\n"
"            int xx = clamp(x + dx, 0, p.w - 1); int yy = clamp(y + dy, 0, p.h - 1);\n"
"            float4 n = src[yy * p.w + xx];\n"
"            float v = (0.299f * n.x + 0.587f * n.y + 0.114f * n.z) / 255.0f;\n"
"            float kx = (dx == -1) ? -1.0f : ((dx == 1) ? 1.0f : 0.0f);\n"
"            float ky = (dy == -1) ? -1.0f : ((dy == 1) ? 1.0f : 0.0f);\n"
"            float wgt = (dx != 0 && dy != 0) ? 1.4142f : 1.0f;\n"
"            gx += kx * wgt * v; gy += ky * wgt * v;\n"
"        }\n"
"        float e = clamp(sqrt(gx * gx + gy * gy) * 0.5f, 0.0f, 1.0f) * 255.0f;\n"
"        dst[tid] = float4(c.x * (1.0f - amt) + e * amt, c.y * (1.0f - amt) + e * amt, c.z * (1.0f - amt) + e * amt, 1.0f);\n"
"        return; }\n"
"    case 7: { /* qca: R at c+(p-c)/scale, B at c+(p-c)*scale, G untouched */\n"
"        float sc = p.p[QC_SCALE] / 100.0f;\n"
"        if (sc == 0.0f) { dst[tid] = c; return; }\n"
"        float4 rcol = look_sample(src, p.w, p.h, cx + ((float)x - cx) / sc, cy + ((float)y - cy) / sc);\n"
"        float4 bcol = look_sample(src, p.w, p.h, cx + ((float)x - cx) * sc, cy + ((float)y - cy) * sc);\n"
"        dst[tid] = float4(rcol.x, c.y, bcol.z, 1.0f);\n"
"        return; }\n"
"    case 10: { /* radialblur: Zoom, N taps along p -> centre. p0 amount, p1 taps */\n"
"        if (p.p[RB_AMOUNT] <= 0.0f) { dst[tid] = c; return; }\n"
"        int taps = (int)(p.p[RB_TAPS] + 0.5f); if (taps < 1) taps = 1; if (taps > 32) taps = 32;\n"
"        float length = p.p[RB_AMOUNT] * 2.0f * (float)p.w / 1920.0f;\n"
"        float dx = (float)x - cx, dy = (float)y - cy;\n"
"        float dist = sqrt(dx * dx + dy * dy);\n"
"        if (dist < 0.5f) { dst[tid] = c; return; }\n"
"        float4 sum = float4(0.0f);\n"
"        for (int i = 0; i < taps; i++) {\n"
"            float r = dist - (float)(i + 1) / (float)(taps + 1) * length;\n"
"            if (r < 0.0f) r = 0.0f;\n"
"            sum += look_sample(src, p.w, p.h, cx + dx / dist * r, cy + dy / dist * r);\n"
"        }\n"
"        dst[tid] = sum / (float)taps;\n"
"        return; }\n"
"    case 12: { /* hueshift: rotate hue by p0 degrees (HSV) */\n"
"        if (p.p[HU_ANGLE] == 0.0f) { dst[tid] = c; return; }\n"
"        float r = c.x / 255.0f, g = c.y / 255.0f, b = c.z / 255.0f;\n"
"        float mx = max(r, max(g, b)), mn = min(r, min(g, b)), d = mx - mn;\n"
"        if (d <= 0.0f) { dst[tid] = c; return; }\n"
"        float h;\n"
"        if (mx == r) h = fmod((g - b) / d, 6.0f);\n"
"        else if (mx == g) h = (b - r) / d + 2.0f;\n"
"        else h = (r - g) / d + 4.0f;\n"
"        h = fmod(h / 6.0f + p.p[HU_ANGLE] / 360.0f, 1.0f); if (h < 0.0f) h += 1.0f;\n"
"        h *= 6.0f;\n"
"        float x = mx * (1.0f - d * (1.0f - fabs(fmod(h, 2.0f) - 1.0f)));\n"
"        float3 rgb;\n"
"        if (h < 1.0f) rgb = float3(mx, x, mn);\n"
"        else if (h < 2.0f) rgb = float3(x, mx, mn);\n"
"        else if (h < 3.0f) rgb = float3(mn, mx, x);\n"
"        else if (h < 4.0f) rgb = float3(mn, x, mx);\n"
"        else if (h < 5.0f) rgb = float3(x, mn, mx);\n"
"        else rgb = float3(mx, mn, x);\n"
"        dst[tid] = float4(rgb.x * 255.0f, rgb.y * 255.0f, rgb.z * 255.0f, 1.0f);\n"
"        return; }\n"
"    case 13: { /* bands: bright horizontal bands. p0 period @1920, p1 width frac, p2 speed px/frame, p3 gain, p4 mode (0 add, 1 multiply), p5 slant (x shear) */\n"
"        float period = max(p.p[BA_PERIOD] * (float)p.w / 1920.0f, 1.0f);\n"
"        if (p.p[BA_GAIN] == 0.0f) { dst[tid] = c; return; }\n"
"        float phase = ((float)y - p.p[BA_SPEED] * (float)p.frame + p.p[BA_SLANT] * (float)x) / period;\n"
"        /* warp the phase with low-frequency noise so bands wobble */\n"
"        float wx = (float)x * 0.008f, wy = (float)y * 0.012f;\n"
"        float wix = floor(wx), wiy = floor(wy);\n"
"        float wfx = wx - wix, wfy = wy - wiy;\n"
"        float wsx = wfx * wfx * (3.0f - 2.0f * wfx), wsy = wfy * wfy * (3.0f - 2.0f * wfy);\n"
"        float wh00 = fract(sin(wix * 26.651f + wiy * 11.13f) * 24634.6345f);\n"
"        float wh10 = fract(sin((wix + 1.0f) * 26.651f + wiy * 11.13f) * 24634.6345f);\n"
"        float wh01 = fract(sin(wix * 26.651f + (wiy + 1.0f) * 11.13f) * 24634.6345f);\n"
"        float wh11 = fract(sin((wix + 1.0f) * 26.651f + (wiy + 1.0f) * 11.13f) * 24634.6345f);\n"
"        phase += (mix(mix(wh00, wh10, wsx), mix(wh01, wh11, wsx), wsy) - 0.5f) * 2.5f;\n"
"        /* second, finer warp octave to scramble the remaining regularity */\n"
"        float hx = (float)x * 0.04f, hy = (float)y * 0.06f;\n"
"        float hix = floor(hx), hiy = floor(hy);\n"
"        float hfx = hx - hix, hfy = hy - hiy;\n"
"        float hsx = hfx * hfx * (3.0f - 2.0f * hfx), hsy = hfy * hfy * (3.0f - 2.0f * hfy);\n"
"        float hh00 = fract(sin(hix * 17.317f + hiy * 29.77f) * 35178.123f);\n"
"        float hh10 = fract(sin((hix + 1.0f) * 17.317f + hiy * 29.77f) * 35178.123f);\n"
"        float hh01 = fract(sin(hix * 17.317f + (hiy + 1.0f) * 29.77f) * 35178.123f);\n"
"        float hh11 = fract(sin((hix + 1.0f) * 17.317f + (hiy + 1.0f) * 29.77f) * 35178.123f);\n"
"        phase += (mix(mix(hh00, hh10, hsx), mix(hh01, hh11, hsx), hsy) - 0.5f) * 0.6f;\n"
"        float frac = phase - floor(phase);\n"
"        float dd = min(frac, 1.0f - frac);\n"
"        float half_w = clamp(p.p[BA_WIDTH], 0.0f, 1.0f) * 0.5f;\n"
"        float band = clamp(1.0f - dd / max(half_w, 1e-6f), 0.0f, 1.0f);\n"
"        band = band * band * (3.0f - 2.0f * band);\n"
"        /* break the regular striping with smooth 2D value noise */\n"
"        float nx = (float)x * 0.02f, ny = (float)y * 0.03f;\n"
"        float ix = floor(nx), iy = floor(ny);\n"
"        float fx = nx - ix, fy = ny - iy;\n"
"        float sx = fx * fx * (3.0f - 2.0f * fx), sy = fy * fy * (3.0f - 2.0f * fy);\n"
"        float h00 = fract(sin(ix * 12.9898f + iy * 78.233f) * 43758.5453f);\n"
"        float h10 = fract(sin((ix + 1.0f) * 12.9898f + iy * 78.233f) * 43758.5453f);\n"
"        float h01 = fract(sin(ix * 12.9898f + (iy + 1.0f) * 78.233f) * 43758.5453f);\n"
"        float h11 = fract(sin((ix + 1.0f) * 12.9898f + (iy + 1.0f) * 78.233f) * 43758.5453f);\n"
"        float nz = mix(mix(h00, h10, sx), mix(h01, h11, sx), sy);\n"
"        band *= 0.35f + 0.65f * nz;\n"
"        if (p.p[BA_MODE] < 0.5f)\n"
"            dst[tid] = float4(min(255.0f, c.x + p.p[BA_GAIN] * band * 255.0f), min(255.0f, c.y + p.p[BA_GAIN] * band * 255.0f), min(255.0f, c.z + p.p[BA_GAIN] * band * 255.0f), 1.0f);\n"
"        else\n"
"            dst[tid] = c * (1.0f + p.p[BA_GAIN] * band);\n"
"        return; }\n"
"    case 14: { /* gradmap: 5 colour stops by luma, GM_STOPS..GM_STOPS + 14 RGB stops at 0,.25,.5,.75,1; GM_AMOUNT amount */\n"
"        float lum = (0.299f * c.x + 0.587f * c.y + 0.114f * c.z) / 255.0f;\n"
"        float stops[15];\n"
"        stops[0] = p.p[GM_STOPS + 0]; stops[1] = p.p[GM_STOPS + 1]; stops[2] = p.p[GM_STOPS + 2]; stops[3] = p.p[GM_STOPS + 3]; stops[4] = p.p[GM_STOPS + 4];\n"
"        stops[5] = p.p[GM_STOPS + 5]; stops[6] = p.p[GM_STOPS + 6]; stops[7] = p.p[GM_STOPS + 7]; stops[8] = p.p[GM_STOPS + 8]; stops[9] = p.p[GM_STOPS + 9];\n"
"        stops[10] = p.p[GM_STOPS + 10]; stops[11] = p.p[GM_STOPS + 11]; stops[12] = p.p[GM_STOPS + 12]; stops[13] = p.p[GM_STOPS + 13]; stops[14] = p.p[GM_STOPS + 14];\n"
"        int seg = (lum >= 0.75f) ? 3 : ((lum >= 0.5f) ? 2 : ((lum >= 0.25f) ? 1 : 0));\n"
"        float u = clamp((lum - 0.25f * (float)seg) / 0.25f, 0.0f, 1.0f);\n"
"        float a = clamp(p.p[GM_AMOUNT], 0.0f, 1.0f);\n"
"        dst[tid] = float4(c.x * (1.0f - a) + mix(stops[seg * 3], stops[seg * 3 + 3], u) * a,\n"
"                          c.y * (1.0f - a) + mix(stops[seg * 3 + 1], stops[seg * 3 + 4], u) * a,\n"
"                          c.z * (1.0f - a) + mix(stops[seg * 3 + 2], stops[seg * 3 + 5], u) * a, 1.0f);\n"
"        return; }\n"
"    case 15: { /* pulse: periodic/posterized exposure+glow lift. p0 period s, p1 depth, p2 posterize steps (0 smooth), p3 lift */\n"
"        if (p.p[PU_DEPTH] == 0.0f && p.p[PU_LIFT] == 0.0f) { dst[tid] = c; return; }\n"
"        float ph = ((float)p.frame / 30.0f) / max(p.p[PU_PERIOD], 0.05f);\n"
"        if (p.p[PU_POSTERIZE] > 0.5f) { int st = (int)(ph * p.p[PU_POSTERIZE]); ph = (float)st / p.p[PU_POSTERIZE] + 0.5f / p.p[PU_POSTERIZE]; }\n"
"        float wv = sin(6.2831853f * ph);\n"
"        float f = 1.0f + p.p[PU_DEPTH] * wv + p.p[PU_LIFT];\n"
"        dst[tid] = float4(min(255.0f, c.x * f), min(255.0f, c.y * f), min(255.0f, c.z * f), 1.0f);\n"
"        return; }\n"
"    case 16: { /* rowtear: horizontal row offsets in posterized bursts. p0 amount px @1920, p1 duty, p2 bursts/s, p3 band px @1920 */\n"
"        if (p.p[RT_AMOUNT] == 0.0f) { dst[tid] = c; return; }\n"
"        int blk = (int)floor((float)p.frame * max(p.p[RT_BURSTS], 0.1f) / 30.0f);\n"
"        uint bh = (uint)blk * 2654435761u + 2246822519u; bh ^= bh >> 13; bh *= 1274126177u; bh ^= bh >> 16;\n"
"        if ((float)(bh & 0xFFFFu) / 65535.0f > clamp(p.p[RT_DUTY], 0.0f, 1.0f)) { dst[tid] = c; return; }\n"
"        float band = max(p.p[RT_BAND] * (float)p.w / 1920.0f, 1.0f);\n"
"        int bi = (int)floor((float)y / band);\n"
"        uint h = (uint)bi * 374761393u + (uint)blk * 668265263u + 97u; h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;\n"
"        float off = ((float)(h & 0xFFFFu) / 32767.0f - 1.0f) * p.p[RT_AMOUNT] * (float)p.w / 1920.0f;\n"
"        dst[tid] = look_sample(src, p.w, p.h, (float)x - off, (float)y);\n"
"        return; }\n"
"    case 17: { /* rgbdots: per-channel split + random per-dot colour. p0 split px @1920, p1 pitch px, p2 strength 0..1 */\n"
"        if (p.p[RD_SPLIT] == 0.0f && p.p[RD_STRENGTH] == 0.0f) { dst[tid] = c; return; }\n"
"        float split = p.p[RD_SPLIT] * (float)p.w / 1920.0f;\n"
"        float4 rc = look_sample(src, p.w, p.h, (float)x - split, (float)y);\n"
"        float4 bc = look_sample(src, p.w, p.h, (float)x + split, (float)y);\n"
"        float pitch = max(p.p[RD_PITCH], 1.0f);\n"
"        uint h = (uint)floor((float)x / pitch) * 374761393u + (uint)floor((float)y / pitch) * 668265263u + 7919u;\n"
"        h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;\n"
"        float mr = 1.0f + (((float)(h & 0xFFu) / 127.5f - 1.0f)) * p.p[RD_STRENGTH];\n"
"        float mg = 1.0f + (((float)((h >> 8) & 0xFFu) / 127.5f - 1.0f)) * p.p[RD_STRENGTH];\n"
"        float mb = 1.0f + (((float)((h >> 16) & 0xFFu) / 127.5f - 1.0f)) * p.p[RD_STRENGTH];\n"
"        dst[tid] = float4(min(255.0f, rc.x * mr), min(255.0f, c.y * mg), min(255.0f, bc.z * mb), 1.0f);\n"
"        return; }\n"
"    case 18: { /* scan: sweeping line / depth slice. p0 speed cycles/s, p1 thickness px @1920, p2 intensity, p3 mode (0 horiz, 1 vert, 2 depth), p5 luma band half-width */\n"
"        if (p.p[SC_INTENSITY] == 0.0f) { dst[tid] = c; return; }\n"
"        float pos = fract((float)p.frame / 30.0f * max(p.p[SC_SPEED], 0.01f));\n"
"        float thick = max(p.p[SC_THICKNESS] * (float)p.w / 1920.0f, 1.0f);\n"
"        float d = 1e9f;\n"
"        if (p.p[SC_MODE] < 0.5f) d = fabs((float)y - pos * (float)(p.h - 1));\n"
"        else if (p.p[SC_MODE] < 1.5f) d = fabs((float)x - pos * (float)(p.w - 1));\n"
"        else { float lum = (0.299f * c.x + 0.587f * c.y + 0.114f * c.z) / 255.0f; d = fabs(lum - pos) / max(p.p[SC_WIDTH], 0.01f) * thick; }\n"
"        float w = clamp(1.0f - d / thick, 0.0f, 1.0f);\n"
"        dst[tid] = float4(min(255.0f, c.x + p.p[SC_INTENSITY] * w * 255.0f), min(255.0f, c.y + p.p[SC_INTENSITY] * w * 255.0f), min(255.0f, c.z + p.p[SC_INTENSITY] * w * 255.0f), 1.0f);\n"
"        return; }\n"
"    case 19: { /* sparkle: random per-dot flashes. p0 pitch px, p1 probability, p2 gain (multiply) */\n"
"        if (p.p[SP_PROB] <= 0.0f) { dst[tid] = c; return; }\n"
"        float pitch = max(p.p[SP_PITCH], 1.0f);\n"
"        uint h = (uint)floor((float)x / pitch) * 374761393u + (uint)floor((float)y / pitch) * 668265263u + (uint)(p.frame / 2) * 2654435761u + 13u;\n"
"        h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;\n"
"        float r = (float)(h & 0xFFFFu) / 65535.0f;\n"
"        if (r < clamp(p.p[SP_PROB], 0.0f, 1.0f)) { float f = 1.0f + p.p[SP_GAIN]; dst[tid] = float4(min(255.0f, c.x * f), min(255.0f, c.y * f), min(255.0f, c.z * f), 1.0f); }\n"
"        else dst[tid] = c;\n"
"        return; }\n"
"    default:\n"
"        dst[tid] = c;\n"
"        return;\n"
"    }\n"
"}\n"
"kernel void look_ccball_relief(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)(p.w * p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w);\n"
"    int y = (int)(tid / (uint)p.w);\n"
"    float cx = (float)(p.w - 1) * 0.5f;\n"
"    float cy = (float)(p.h - 1) * 0.5f;\n"
"    /* ccball relief: case 4 with depth from blurred brightness\n"
"     * (p14 relief_r px @720, p15 relief_amp) replacing displace.\n"
"     * Dispatched only when p14/p15 > 0, so case 4 stays pristine\n"
"     * and locked presets are byte-identical. If contour (p7) is\n"
"     * also set, relief wins the dispatch and contour is dropped. */\n"
"        float pitch = max(p.p[CC_PITCH_PX], 1.0f);\n"
"        /* rows (p18): row pitch = ratio x column pitch; 0 = off, square lattice. The bend comes from the depth projection below (displace / relief / sway), not from any screen-space warp. */\n"
"        float rowPitch = pitch * ((p.p[CC_ROWS] > 0.0f) ? p.p[CC_ROWS] : 1.0f);\n"
"        float rad = pitch * p.p[CC_SIZE] / 200.0f;\n"
"        if (rad <= 0.0f) { dst[tid] = float4(0.0f, 0.0f, 0.0f, 1.0f); return; }\n"
"        float shad = p.p[CC_SHADING] / 100.0f;\n"
"        float zoom = 2666.7f * (float)p.w / 1920.0f;\n"
"        float scatter = p.p[CC_SCATTER] * (float)p.w / 1920.0f;\n"
"        bool crisp = p.p[CC_COLORING] < 0.5f;\n"
"        bool keyOn = p.p[CC_KEY_HI] > p.p[CC_KEY_LO];\n"
"        float reliefR = p.p[CC_RELIEF_R] * (float)p.w / 720.0f;\n"
"        float bestZ = -1e9f;\n"
"        float4 best = float4(0.0f, 0.0f, 0.0f, 1.0f);\n"
"        float dispA = (p.p[CC_RELIEF_R] > 0.0f && p.p[CC_RELIEF_AMP] > 0.0f) ? fabs(p.p[CC_RELIEF_AMP]) : fabs(p.p[CC_DISPLACE]);\n"
"        float tlo = zoom / (zoom + dispA);\n"
"        float thi = zoom / max(zoom - dispA, 1.0f);\n"
"        float q0x = cx + ((float)x - cx) * tlo;\n"
"        float q0y = cy + ((float)y - cy) * tlo;\n"
"        float q1x = cx + ((float)x - cx) * thi;\n"
"        float q1y = cy + ((float)y - cy) * thi;\n"
"        /* widen segment by rad + scatter along the ray */\n"
"        float dxr = (float)x - cx, dyr = (float)y - cy;\n"
"        float seg0 = sqrt(dxr * dxr + dyr * dyr);\n"
"        float ux = (seg0 > 1e-6f) ? dxr / seg0 : 1.0f;\n"
"        float uy = (seg0 > 1e-6f) ? dyr / seg0 : 0.0f;\n"
"        float widen = rad + scatter;\n"
"        q0x -= ux * widen; q0y -= uy * widen;\n"
"        q1x += ux * widen; q1y += uy * widen;\n"
"        float sxd = q1x - q0x, syd = q1y - q0y;\n"
"        float seg = sqrt(sxd * sxd + syd * syd);\n"
"        float step = max(min(pitch, rowPitch) * 0.5f, 1.0f);\n"
"        int nsteps = (int)ceil(seg / step) + 1;\n"
"        if (nsteps > 512) nsteps = 512;\n"
"        int lastCi = -1000000, lastCj = -1000000;\n"
"        for (int s = 0; s <= nsteps; s++) {\n"
"            float u = (nsteps > 0) ? (float)s / (float)nsteps : 0.0f;\n"
"            int ci = (int)floor((q0x + (q1x - q0x) * u) / pitch);\n"
"            int cj = (int)floor((q0y + (q1y - q0y) * u) / rowPitch);\n"
"            if (ci == lastCi && cj == lastCj) continue;\n"
"            lastCi = ci; lastCj = cj;\n"
"            if (ci < 0 || cj < 0) continue;\n"
"            float px = ((float)ci + 0.5f) * pitch;\n"
"            float py = ((float)cj + 0.5f) * rowPitch;\n"
"            int sx = clamp((int)floor(px + 0.5f), 0, p.w - 1);\n"
"            int sy = clamp((int)floor(py + 0.5f), 0, p.h - 1);\n"
"            float4 col = src[sy * p.w + sx];\n"
"            float mx = max(col.x, max(col.y, col.z));\n"
"            float mn = min(col.x, min(col.y, col.z));\n"
"            float prop = (p.p[CC_PROPERTY] < 0.5f) ? (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f\n"
"                     : (p.p[CC_PROPERTY] < 1.5f) ? ((mx > 0.0f) ? (mx - mn) / mx : 0.0f)\n"
"                     : (p.p[CC_PROPERTY] < 2.5f) ? col.x / 255.0f\n"
"                     : (p.p[CC_PROPERTY] < 3.5f) ? col.y / 255.0f : col.z / 255.0f;\n"
"            float z = (p.p[CC_RELIEF_R] > 0.0f && p.p[CC_RELIEF_AMP] > 0.0f) ? p.p[CC_RELIEF_AMP] * clamp(look_relief_brightness(src, p.w, p.h, px, py, reliefR), 0.0f, 1.0f) : p.p[CC_DISPLACE] * clamp(prop, 0.0f, 1.0f);\n"
"            float f = zoom / max(zoom - z, 1.0f);\n"
"                float qx = cx + (px - cx) * f;\n"
"                float qy = cy + (py - cy) * f;\n"
"            if (scatter != 0.0f) {\n"
"                uint h = (uint)ci * 374761393u + (uint)cj * 668265263u + 2246822519u;\n"
"                h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;\n"
"                qx += ((float)(h & 0xFFFFu) / 32767.0f - 1.0f) * scatter;\n"
"                qy += ((float)((h >> 16) & 0xFFFFu) / 32767.0f - 1.0f) * scatter;\n"
"            }\n"
"            float ddx = (float)x - qx, ddy = (float)y - qy;\n"
"            float r = sqrt(ddx * ddx + ddy * ddy) / rad;\n"
"            float alpha = crisp ? 1.0f : clamp((1.0f - r) / 0.35f, 0.0f, 1.0f);\n"
"            if (!crisp) alpha = alpha * alpha * (3.0f - 2.0f * alpha);\n"
"            if (r > 1.0f || alpha <= 0.0f) continue;\n"
"            float shade = 1.0f + shad * (1.0f - sqrt(max(1.0f - r * r, 0.0f)));\n"
"            /* key: brightness below p12 goes black, above p13 is kept,\n"
"             * smoothstep between; applied to the cell-centre colour\n"
"             * before the dot is written. */\n"
"            /* shimmer (p19): per-dot brightness flicker, hash of (ci, cj) +\n"
"             * frame/3 bucket, scaled by source brightness. 0 = off. */\n"
"            if (p.p[CC_SHIMMER] > 0.0f) {\n"
"                float slum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;\n"
"                col *= look_shimmer_factor(ci, cj, p.frame, slum, p.p[CC_SHIMMER]);\n"
"            }\n"
"            if (keyOn) {\n"
"                float lum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;\n"
"                float kt = clamp((lum - p.p[CC_KEY_LO]) / (p.p[CC_KEY_HI] - p.p[CC_KEY_LO]), 0.0f, 1.0f);\n"
"                col *= kt * kt * (3.0f - 2.0f * kt);\n"
"            }\n"
"            if (z > bestZ + 1e-6f) { bestZ = z; best = col * (shade * alpha); }\n"
"        }\n"
"        dst[tid] = best;\n"
"        return;\n"
"}\n"
"kernel void look_ccball_sway(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)(p.w * p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w);\n"
"    int y = (int)(tid / (uint)p.w);\n"
"    float cx = (float)(p.w - 1) * 0.5f;\n"
"    float cy = (float)(p.h - 1) * 0.5f;\n"
"    /* ccball sway: case 4 / relief geometry with the camera yawed by\n"
"     * p16 deg and pitched by half that, angle = deg * cos(2*pi*t/period)\n"
"     * with t = frame/30 (as pulse/contour). Dispatched only when\n"
"     * p16/p17 > 0, so case 4, relief and contour stay pristine when\n"
"     * off. Depth is relief (p14/p15 blurred brightness) when set, else\n"
"     * the existing displace depth (p3 * property) -- sway alone still\n"
"     * moves bright dots more than dark ones. Rotation acts on (X, Y, z)\n"
"     * about the frame centre, so the swing scales with depth z. Sway\n"
"     * wins dispatch over relief/contour; relief depth and key honoured. */\n"
"        float pitch = max(p.p[CC_PITCH_PX], 1.0f);\n"
"        /* rows (p18): row pitch = ratio x column pitch; 0 = off, square lattice. The bend comes from the depth projection below (displace / relief / sway), not from any screen-space warp. */\n"
"        float rowPitch = pitch * ((p.p[CC_ROWS] > 0.0f) ? p.p[CC_ROWS] : 1.0f);\n"
"        float rad = pitch * p.p[CC_SIZE] / 200.0f;\n"
"        if (rad <= 0.0f) { dst[tid] = float4(0.0f, 0.0f, 0.0f, 1.0f); return; }\n"
"        float shad = p.p[CC_SHADING] / 100.0f;\n"
"        float zoom = 2666.7f * (float)p.w / 1920.0f;\n"
"        float scatter = p.p[CC_SCATTER] * (float)p.w / 1920.0f;\n"
"        bool crisp = p.p[CC_COLORING] < 0.5f;\n"
"        bool keyOn = p.p[CC_KEY_HI] > p.p[CC_KEY_LO];\n"
"        float reliefR = p.p[CC_RELIEF_R] * (float)p.w / 720.0f;\n"
"        float yaw = p.p[CC_SWAY_DEG] * cos(6.2831853f * ((float)p.frame / 30.0f) / max(p.p[CC_SWAY_PERIOD], 0.05f)) * 3.14159265f / 180.0f;\n"
"        float cyaw = cos(yaw), syaw = sin(yaw);\n"
"        float cpitch = cos(yaw * 0.5f), spitch = sin(yaw * 0.5f);\n"
"        bool reliefOn = (p.p[CC_RELIEF_R] > 0.0f && p.p[CC_RELIEF_AMP] > 0.0f);\n"
"        float zLo = reliefOn ? 0.0f : min(0.0f, p.p[CC_DISPLACE]);\n"
"        float zHi = reliefOn ? p.p[CC_RELIEF_AMP] : max(0.0f, p.p[CC_DISPLACE]);\n"
"        float2 q0r = look_sway_preimage((float)x - cx, (float)y - cy, zLo, zoom, cyaw, syaw, cpitch, spitch);\n"
"        float2 q1r = look_sway_preimage((float)x - cx, (float)y - cy, zHi, zoom, cyaw, syaw, cpitch, spitch);\n"
"        float q0x = cx + q0r.x, q0y = cy + q0r.y;\n"
"        float q1x = cx + q1r.x, q1y = cy + q1r.y;\n"
"        /* widen segment along itself by rad + scatter */\n"
"        float sxd = q1x - q0x, syd = q1y - q0y;\n"
"        float seg0 = sqrt(sxd * sxd + syd * syd);\n"
"        float ux = (seg0 > 1e-6f) ? sxd / seg0 : 1.0f;\n"
"        float uy = (seg0 > 1e-6f) ? syd / seg0 : 0.0f;\n"
"        float widen = rad + scatter;\n"
"        q0x -= ux * widen; q0y -= uy * widen;\n"
"        q1x += ux * widen; q1y += uy * widen;\n"
"        float seg = sqrt(sxd * sxd + syd * syd);\n"
"        float step = max(min(pitch, rowPitch) * 0.5f, 1.0f);\n"
"        int nsteps = (int)ceil(seg / step) + 1;\n"
"        if (nsteps > 512) nsteps = 512;\n"
"        int lastCi = -1000000, lastCj = -1000000;\n"
"        float bestZ = -1e9f;\n"
"        float4 best = float4(0.0f, 0.0f, 0.0f, 1.0f);\n"
"        for (int s = 0; s <= nsteps; s++) {\n"
"            float u = (nsteps > 0) ? (float)s / (float)nsteps : 0.0f;\n"
"            int ci = (int)floor((q0x + (q1x - q0x) * u) / pitch);\n"
"            int cj = (int)floor((q0y + (q1y - q0y) * u) / rowPitch);\n"
"            if (ci == lastCi && cj == lastCj) continue;\n"
"            lastCi = ci; lastCj = cj;\n"
"            if (ci < 0 || cj < 0) continue;\n"
"            float px = ((float)ci + 0.5f) * pitch;\n"
"            float py = ((float)cj + 0.5f) * rowPitch;\n"
"            int sx = clamp((int)floor(px + 0.5f), 0, p.w - 1);\n"
"            int sy = clamp((int)floor(py + 0.5f), 0, p.h - 1);\n"
"            float4 col = src[sy * p.w + sx];\n"
"            float mx = max(col.x, max(col.y, col.z));\n"
"            float mn = min(col.x, min(col.y, col.z));\n"
"            float prop = (p.p[CC_PROPERTY] < 0.5f) ? (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f\n"
"                     : (p.p[CC_PROPERTY] < 1.5f) ? ((mx > 0.0f) ? (mx - mn) / mx : 0.0f)\n"
"                     : (p.p[CC_PROPERTY] < 2.5f) ? col.x / 255.0f\n"
"                     : (p.p[CC_PROPERTY] < 3.5f) ? col.y / 255.0f : col.z / 255.0f;\n"
"            float z = reliefOn ? p.p[CC_RELIEF_AMP] * clamp(look_relief_brightness(src, p.w, p.h, px, py, reliefR), 0.0f, 1.0f) : p.p[CC_DISPLACE] * clamp(prop, 0.0f, 1.0f);\n"
"            float3 rot = look_sway_rotate(float3(px - cx, py - cy, z), cyaw, syaw, cpitch, spitch);\n"
"            float f = zoom / max(zoom - rot.z, 1.0f);\n"
"            float qx = cx + rot.x * f;\n"
"            float qy = cy + rot.y * f;\n"
"            if (scatter != 0.0f) {\n"
"                uint h = (uint)ci * 374761393u + (uint)cj * 668265263u + 2246822519u;\n"
"                h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;\n"
"                qx += ((float)(h & 0xFFFFu) / 32767.0f - 1.0f) * scatter;\n"
"                qy += ((float)((h >> 16) & 0xFFFFu) / 32767.0f - 1.0f) * scatter;\n"
"            }\n"
"            float ddx = (float)x - qx, ddy = (float)y - qy;\n"
"            float r = sqrt(ddx * ddx + ddy * ddy) / rad;\n"
"            float alpha = crisp ? 1.0f : clamp((1.0f - r) / 0.35f, 0.0f, 1.0f);\n"
"            if (!crisp) alpha = alpha * alpha * (3.0f - 2.0f * alpha);\n"
"            if (r > 1.0f || alpha <= 0.0f) continue;\n"
"            float shade = 1.0f + shad * (1.0f - sqrt(max(1.0f - r * r, 0.0f)));\n"
"            /* shimmer (p19): per-dot brightness flicker, hash of (ci, cj) +\n"
"             * frame/3 bucket, scaled by source brightness. 0 = off. */\n"
"            if (p.p[CC_SHIMMER] > 0.0f) {\n"
"                float slum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;\n"
"                col *= look_shimmer_factor(ci, cj, p.frame, slum, p.p[CC_SHIMMER]);\n"
"            }\n"
"            if (keyOn) {\n"
"                float lum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;\n"
"                float kt = clamp((lum - p.p[CC_KEY_LO]) / (p.p[CC_KEY_HI] - p.p[CC_KEY_LO]), 0.0f, 1.0f);\n"
"                col *= kt * kt * (3.0f - 2.0f * kt);\n"
"            }\n"
"            if (z > bestZ + 1e-6f) { bestZ = z; best = col * (shade * alpha); }\n"
"        }\n"
"        dst[tid] = best;\n"
"        return;\n"
"}\n"
"kernel void look_halftone_cells(device const float4 *src [[buffer(0)]], device float4 *cells [[buffer(1)]], constant LookP &p [[buffer(2)]], device const float *height [[buffer(3)]], uint tid [[thread_position_in_grid]]) {\n"
"    float pitch = max(p.p[CC_PITCH_PX], 1.0f);\n"
"    float rowPitch = pitch * ((p.p[CC_ROWS] > 0.0f) ? p.p[CC_ROWS] : 1.0f);\n"
"    int cw = (int)ceil((float)p.w / pitch) + 1;\n"
"    int ch = (int)ceil((float)p.h / rowPitch) + 1;\n"
"    if (tid >= (uint)(cw * ch)) return;\n"
"    int ci = (int)(tid % (uint)cw);\n"
"    int cj = (int)(tid / (uint)cw);\n"
"    float px = ((float)ci + 0.5f) * pitch + p.ox;\n"
"    float py = ((float)cj + 0.5f) * rowPitch + p.oy;\n"
"    int sx = clamp((int)floor(px + 0.5f), 0, p.w - 1);\n"
"    int sy = clamp((int)floor(py + 0.5f), 0, p.h - 1);\n"
"    float3 col = src[sy * p.w + sx].xyz;\n"
"    if (p.p[CC_CELL_AVG] > 0.5f) {\n"
"        col = float3(0.0f);\n"
"        for (int ty = -1; ty <= 1; ty++) for (int tx = -1; tx <= 1; tx++)\n"
"            col += look_sample(src, p.w, p.h, px + (float)tx * pitch / 3.0f, py + (float)ty * rowPitch / 3.0f).xyz;\n"
"        col /= 9.0f;\n"
"    }\n"
"    float relief = 0.0f;\n"
"    if (p.p[CC_RELIEF_R] > 0.0f && p.p[CC_RELIEF_AMP] > 0.0f) relief = clamp(look_relief_brightness(src, p.w, p.h, px, py, p.p[CC_RELIEF_R] * (float)p.w / 720.0f), 0.0f, 1.0f);\n"
"    if (p.p[CC_BODY] > 0.0f) {\n"
"        int hw = (p.w + 7) / 8, hh = (p.h + 7) / 8;\n"
"        float u = (px + 0.5f) / 8.0f - 0.5f, v = (py + 0.5f) / 8.0f - 0.5f;\n"
"        int x0 = clamp((int)floor(u), 0, hw - 1), x1 = clamp(x0 + 1, 0, hw - 1);\n"
"        int y0 = clamp((int)floor(v), 0, hh - 1), y1 = clamp(y0 + 1, 0, hh - 1);\n"
"        float fu = clamp(u - floor(u), 0.0f, 1.0f), fv = clamp(v - floor(v), 0.0f, 1.0f);\n"
"        float hv = mix(mix(height[y0 * hw + x0], height[y0 * hw + x1], fu), mix(height[y1 * hw + x0], height[y1 * hw + x1], fu), fv);\n"
"        relief = mix(relief, hv * (0.7f + 0.3f * relief), p.p[CC_BODY]);\n"
"    }\n"
"    cells[tid] = float4(col, relief);\n"
"}\n"
"kernel void look_ccball_halftone(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], device const float4 *cells [[buffer(3)]], device const float4 *cells2 [[buffer(4)]], uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)(p.w * p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w);\n"
"    int y = (int)(tid / (uint)p.w);\n"
"    float cx = (float)(p.w - 1) * 0.5f;\n"
"    float cy = (float)(p.h - 1) * 0.5f;\n"
"    /* ccball halftone: dot radius follows cell tone. Runs only when p21 > 0. */\n"
"        float pitch = max(p.p[CC_PITCH_PX], 1.0f);\n"
"        /* rows (p18): row pitch = ratio x column pitch; 0 = off, square lattice. The bend comes from the depth projection below (displace / relief / sway), not from any screen-space warp. */\n"
"        float rowPitch = pitch * ((p.p[CC_ROWS] > 0.0f) ? p.p[CC_ROWS] : 1.0f);\n"
"        int cw = (int)ceil((float)p.w / pitch) + 1;\n"
"        int ch = (int)ceil((float)p.h / rowPitch) + 1;\n"
"        int cw2 = (int)ceil((float)p.w / (pitch * 0.5f)) + 1;\n"
"        int ch2 = (int)ceil((float)p.h / (rowPitch * 0.5f)) + 1;\n"
"        float half_cell = 0.5f * min(pitch, rowPitch);\n"
"        float shad = p.p[CC_SHADING] / 100.0f;\n"
"        float zoom = 2666.7f * (float)p.w / 1920.0f;\n"
"        float scatter = p.p[CC_SCATTER] * (float)p.w / 1920.0f;\n"
"        bool keyOn = p.p[CC_KEY_HI] > p.p[CC_KEY_LO];\n"
"        float yaw = p.p[CC_SWAY_DEG] * cos(6.2831853f * ((float)p.frame / 30.0f) / max(p.p[CC_SWAY_PERIOD], 0.05f)) * 3.14159265f / 180.0f;\n"
"        float cyaw = cos(yaw), syaw = sin(yaw);\n"
"        float cpitch = cos(yaw * 0.5f), spitch = sin(yaw * 0.5f);\n"
"        bool reliefOn = (p.p[CC_RELIEF_R] > 0.0f && p.p[CC_RELIEF_AMP] > 0.0f);\n"
"        float zLo = reliefOn ? 0.0f : min(0.0f, p.p[CC_DISPLACE]);\n"
"        float zHi = reliefOn ? p.p[CC_RELIEF_AMP] : max(0.0f, p.p[CC_DISPLACE]);\n"
"        float2 q0r = look_sway_preimage((float)x - cx, (float)y - cy, zLo, zoom, cyaw, syaw, cpitch, spitch);\n"
"        float2 q1r = look_sway_preimage((float)x - cx, (float)y - cy, zHi, zoom, cyaw, syaw, cpitch, spitch);\n"
"        float q0x = cx + q0r.x, q0y = cy + q0r.y;\n"
"        float q1x = cx + q1r.x, q1y = cy + q1r.y;\n"
"        /* widen segment along itself by rad + scatter */\n"
"        float sxd = q1x - q0x, syd = q1y - q0y;\n"
"        float seg0 = sqrt(sxd * sxd + syd * syd);\n"
"        float ux = (seg0 > 1e-6f) ? sxd / seg0 : 1.0f;\n"
"        float uy = (seg0 > 1e-6f) ? syd / seg0 : 0.0f;\n"
"        float widen = half_cell * p.p[CC_SIZE_MAX] / 100.0f + 0.5f + scatter;\n"
"        q0x -= ux * widen; q0y -= uy * widen;\n"
"        q1x += ux * widen; q1y += uy * widen;\n"
"        float seg = sqrt(sxd * sxd + syd * syd);\n"
"        float step = max(min(pitch, rowPitch) * 0.25f, 1.0f);\n"
"        int nsteps = (int)ceil(seg / step) + 1;\n"
"        if (nsteps > 512) nsteps = 512;\n"
"        int lastCi = -1000000, lastCj = -1000000;\n"
"        float bestZ = -1e9f;\n"
"        float nextZ = -1e9f;\n"
"        float3 best = float3(0.0f), next = float3(0.0f);\n"
"        float bestA = 0.0f, nextA = 0.0f;\n"
"        for (int s = 0; s <= nsteps; s++) {\n"
"            float u = (nsteps > 0) ? (float)s / (float)nsteps : 0.0f;\n"
"            int ci = (int)floor(((q0x + (q1x - q0x) * u) - p.ox) / pitch);\n"
"            int cj = (int)floor(((q0y + (q1y - q0y) * u) - p.oy) / rowPitch);\n"
"            if (ci == lastCi && cj == lastCj) continue;\n"
"            lastCi = ci; lastCj = cj;\n"
"            if (ci < 0 || cj < 0 || ci >= cw || cj >= ch) continue;\n"
"            float px0 = ((float)ci + 0.5f) * pitch + p.ox;\n"
"            float py0 = ((float)cj + 0.5f) * rowPitch + p.oy;\n"
"            bool split = (p.fr > 0.0f && p.p[CC_DETAIL] > 0.0f && pitch >= 4.0f && sqrt((px0 - p.fx) * (px0 - p.fx) + (py0 - p.fy) * (py0 - p.fy)) <= p.fr);\n"
"            for (int sub = 0; sub < (split ? 4 : 1); sub++) {\n"
"            int ci_e = ci, cj_e = cj;\n"
"            float pitch_e = pitch, rowPitch_e = rowPitch, half_e = half_cell;\n"
"            device const float4 *cells_e = cells;\n"
"            int cw_e = cw;\n"
"            if (split) {\n"
"                ci_e = 2 * ci + (sub & 1); cj_e = 2 * cj + ((sub >> 1) & 1);\n"
"                pitch_e = pitch * 0.5f; rowPitch_e = rowPitch * 0.5f; half_e = half_cell * 0.5f;\n"
"                cells_e = cells2; cw_e = cw2;\n"
"                if (ci_e < 0 || cj_e < 0 || ci_e >= cw2 || cj_e >= ch2) continue;\n"
"            }\n"
"            float px = ((float)ci_e + 0.5f) * pitch_e + p.ox;\n"
"            float py = ((float)cj_e + 0.5f) * rowPitch_e + p.oy;\n"
"            float3 col = cells_e[cj_e * cw_e + ci_e].xyz;\n"
"            float mx = max(col.x, max(col.y, col.z));\n"
"            float mn = min(col.x, min(col.y, col.z));\n"
"            float prop = (p.p[CC_PROPERTY] < 0.5f) ? (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f\n"
"                     : (p.p[CC_PROPERTY] < 1.5f) ? ((mx > 0.0f) ? (mx - mn) / mx : 0.0f)\n"
"                     : (p.p[CC_PROPERTY] < 2.5f) ? col.x / 255.0f\n"
"                     : (p.p[CC_PROPERTY] < 3.5f) ? col.y / 255.0f : col.z / 255.0f;\n"
"            float z = reliefOn ? p.p[CC_RELIEF_AMP] * cells_e[cj_e * cw_e + ci_e].w : p.p[CC_DISPLACE] * clamp(prop, 0.0f, 1.0f);\n"
"            float3 rot = look_sway_rotate(float3(px - cx, py - cy, z), cyaw, syaw, cpitch, spitch);\n"
"            float f = zoom / max(zoom - rot.z, 1.0f);\n"
"            float qx = cx + rot.x * f;\n"
"            float qy = cy + rot.y * f;\n"
"            if (scatter != 0.0f) {\n"
"                uint h = (uint)ci_e * 374761393u + (uint)cj_e * 668265263u + 2246822519u;\n"
"                h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;\n"
"                qx += ((float)(h & 0xFFFFu) / 32767.0f - 1.0f) * scatter;\n"
"                qy += ((float)((h >> 16) & 0xFFFFu) / 32767.0f - 1.0f) * scatter;\n"
"            }\n"
"            float ddx = (float)x - qx, ddy = (float)y - qy;\n"
"            float lum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;\n"
"            float t = lum;\n"
"            if (keyOn) {\n"
"                float kt = clamp((lum - p.p[CC_KEY_LO]) / (p.p[CC_KEY_HI] - p.p[CC_KEY_LO]), 0.0f, 1.0f);\n"
"                t *= kt * kt * (3.0f - 2.0f * kt);\n"
"            }\n"
"            t = clamp(t, 0.0f, 1.0f);\n"
"            if (t <= 0.0f) continue;\n"
"            float rad = half_e * mix(p.p[CC_SIZE_MIN], p.p[CC_SIZE_MAX], pow(t, p.p[CC_SIZE_GAMMA])) / 100.0f;\n"
"            float dist = sqrt(ddx * ddx + ddy * ddy);\n"
"            float alpha = clamp(rad - dist + 0.5f, 0.0f, 1.0f) * clamp(t / 0.04f, 0.0f, 1.0f);\n"
"            if (alpha <= 0.0f) continue;\n"
"            float r = min(dist / max(rad, 1e-3f), 1.0f);\n"
"            float shade = 1.0f + shad * (1.0f - sqrt(max(1.0f - r * r, 0.0f)));\n"
"            float ink = mix(p.p[CC_INK_FLOOR], 1.0f, t) * shade;\n"
"            if (p.p[CC_SHIMMER] > 0.0f) ink *= look_shimmer_factor(ci_e, cj_e, p.frame, lum, p.p[CC_SHIMMER]);\n"
"            float3 dot_col = min(col * (ink / max(lum, 1e-3f)), 255.0f);\n"
"            if (z > bestZ + 1e-6f) {\n"
"                nextZ = bestZ; next = best; nextA = bestA;\n"
"                bestZ = z; best = dot_col; bestA = alpha;\n"
"            } else if (z > nextZ + 1e-6f) {\n"
"                nextZ = z; next = dot_col; nextA = alpha;\n"
"            }\n"
"            } /* sub */\n"
"        }\n"
"        dst[tid] = float4(best * bestA + next * nextA * (1.0f - bestA), 1.0f);\n"
"        return;\n"
"}\n"
"kernel void look_ccball_contour(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {\n"
"    if (tid >= (uint)(p.w * p.h)) return;\n"
"    int x = (int)(tid % (uint)p.w);\n"
"    int y = (int)(tid / (uint)p.w);\n"
"    float cx = (float)(p.w - 1) * 0.5f;\n"
"    float cy = (float)(p.h - 1) * 0.5f;\n"
"        float pitch = max(p.p[CC_PITCH_PX], 1.0f);\n"
"        float rad = pitch * p.p[CC_SIZE] / 200.0f;\n"
"        if (rad <= 0.0f) { dst[tid] = float4(0.0f, 0.0f, 0.0f, 1.0f); return; }\n"
"        float shad = p.p[CC_SHADING] / 100.0f;\n"
"        float zoom = 2666.7f * (float)p.w / 1920.0f;\n"
"        float scatter = p.p[CC_SCATTER] * (float)p.w / 1920.0f;\n"
"        /* contour: bend the lattice into wavy lines. p7 amp px @1920, p8 period px @1920, p9 speed cycles/s, p10 direction (0 both, 1 rows, 2 cols, 3 radial), p11 brightness weight. */\n"
"        float camp = p.p[CC_CONTOUR_AMP] * (float)p.w / 1920.0f;\n"
"        float cper = max(p.p[CC_CONTOUR_PERIOD] * (float)p.w / 1920.0f, pitch);\n"
"        float ct = (float)p.frame / 30.0f;\n"
"        bool crisp = p.p[CC_COLORING] < 0.5f;\n"
"        bool keyOn = p.p[CC_KEY_HI] > p.p[CC_KEY_LO];\n"
"        float bestZ = -1e9f;\n"
"        float4 best = float4(0.0f, 0.0f, 0.0f, 1.0f);\n"
"        float dispA = fabs(p.p[CC_DISPLACE]);\n"
"        float tlo = zoom / (zoom + dispA);\n"
"        float thi = zoom / max(zoom - dispA, 1.0f);\n"
"        float q0x = cx + ((float)x - cx) * tlo;\n"
"        float q0y = cy + ((float)y - cy) * tlo;\n"
"        float q1x = cx + ((float)x - cx) * thi;\n"
"        float q1y = cy + ((float)y - cy) * thi;\n"
"        /* widen segment by rad + scatter + camp along the ray */\n"
"        float dxr = (float)x - cx, dyr = (float)y - cy;\n"
"        float seg0 = sqrt(dxr * dxr + dyr * dyr);\n"
"        float ux = (seg0 > 1e-6f) ? dxr / seg0 : 1.0f;\n"
"        float uy = (seg0 > 1e-6f) ? dyr / seg0 : 0.0f;\n"
"        float widen = rad + scatter + camp;\n"
"        q0x -= ux * widen; q0y -= uy * widen;\n"
"        q1x += ux * widen; q1y += uy * widen;\n"
"        float sxd = q1x - q0x, syd = q1y - q0y;\n"
"        float seg = sqrt(sxd * sxd + syd * syd);\n"
"        float step = max(pitch * 0.5f, 1.0f);\n"
"        int nsteps = (int)ceil(seg / step) + 1;\n"
"        if (nsteps > 512) nsteps = 512;\n"
"        int lastCi = -1000000, lastCj = -1000000;\n"
"        for (int s = 0; s <= nsteps; s++) {\n"
"            float u = (nsteps > 0) ? (float)s / (float)nsteps : 0.0f;\n"
"            int ci = (int)floor((q0x + (q1x - q0x) * u) / pitch);\n"
"            int cj = (int)floor((q0y + (q1y - q0y) * u) / pitch);\n"
"            if (ci == lastCi && cj == lastCj) continue;\n"
"            lastCi = ci; lastCj = cj;\n"
"            for (int dcy = -1; dcy <= 1; dcy++) for (int dcx = -1; dcx <= 1; dcx++) {\n"
"                int eci = ci + dcx, ecj = cj + dcy;\n"
"                if (eci < 0 || ecj < 0) continue;\n"
"                float px = ((float)eci + 0.5f) * pitch;\n"
"                float py = ((float)ecj + 0.5f) * pitch;\n"
"            int sx = clamp((int)floor(px + 0.5f), 0, p.w - 1);\n"
"            int sy = clamp((int)floor(py + 0.5f), 0, p.h - 1);\n"
"            float4 col = src[sy * p.w + sx];\n"
"            float mx = max(col.x, max(col.y, col.z));\n"
"            float mn = min(col.x, min(col.y, col.z));\n"
"            float prop = (p.p[CC_PROPERTY] < 0.5f) ? (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f\n"
"                     : (p.p[CC_PROPERTY] < 1.5f) ? ((mx > 0.0f) ? (mx - mn) / mx : 0.0f)\n"
"                     : (p.p[CC_PROPERTY] < 2.5f) ? col.x / 255.0f\n"
"                     : (p.p[CC_PROPERTY] < 3.5f) ? col.y / 255.0f : col.z / 255.0f;\n"
"            float z = p.p[CC_DISPLACE] * clamp(prop, 0.0f, 1.0f);\n"
"            float f = zoom / max(zoom - z, 1.0f);\n"
"                float qx = cx + (px - cx) * f;\n"
"                float qy = cy + (py - cy) * f;\n"
"                if (camp > 0.0f) {\n"
"                    float4 n1 = look_sample(src, p.w, p.h, px + pitch * 0.5f, py);\n"
"                    float4 n2 = look_sample(src, p.w, p.h, px - pitch * 0.5f, py);\n"
"                    float4 n3 = look_sample(src, p.w, p.h, px, py + pitch * 0.5f);\n"
"                    float4 n4 = look_sample(src, p.w, p.h, px, py - pitch * 0.5f);\n"
"                    float blur = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) * 0.4f\n"
"                               + (0.299f * n1.x + 0.587f * n1.y + 0.114f * n1.z) * 0.15f\n"
"                               + (0.299f * n2.x + 0.587f * n2.y + 0.114f * n2.z) * 0.15f\n"
"                               + (0.299f * n3.x + 0.587f * n3.y + 0.114f * n3.z) * 0.15f\n"
"                               + (0.299f * n4.x + 0.587f * n4.y + 0.114f * n4.z) * 0.15f;\n"
"                    float bl = clamp(blur / 255.0f, 0.0f, 1.0f);\n"
"                    float ph = p.p[CC_CONTOUR_WEIGHT] * bl;\n"
"                    float wv = 6.2831853f * (p.p[CC_CONTOUR_SPEED] * ct);\n"
"                    float offx = 0.0f, offy = 0.0f;\n"
"                    if (p.p[CC_CONTOUR_DIR] < 0.5f) {\n"
"                        offx = camp * sin(6.2831853f * ((px * 0.6f + py * 0.8f) / cper + ph) - wv);\n"
"                        offy = camp * 0.7f * sin(6.2831853f * ((px * 0.8f - py * 0.6f) / cper + ph) - wv + 1.5707963f);\n"
"                    } else if (p.p[CC_CONTOUR_DIR] < 1.5f) {\n"
"                        offx = camp * sin(6.2831853f * (py / cper + ph) - wv);\n"
"                    } else if (p.p[CC_CONTOUR_DIR] < 2.5f) {\n"
"                        offy = camp * sin(6.2831853f * (px / cper + ph) - wv);\n"
"                    } else {\n"
"                        float rd = sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy));\n"
"                        float inv = (rd > 1e-6f) ? 1.0f / rd : 0.0f;\n"
"                        float s = camp * sin(6.2831853f * (rd / cper + ph) - wv);\n"
"                        offx = (px - cx) * inv * s; offy = (py - cy) * inv * s;\n"
"                    }\n"
"                    qx += offx; qy += offy;\n"
"                }\n"
"            if (scatter != 0.0f) {\n"
"                uint h = (uint)eci * 374761393u + (uint)ecj * 668265263u + 2246822519u;\n"
"                h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;\n"
"                qx += ((float)(h & 0xFFFFu) / 32767.0f - 1.0f) * scatter;\n"
"                qy += ((float)((h >> 16) & 0xFFFFu) / 32767.0f - 1.0f) * scatter;\n"
"            }\n"
"            float ddx = (float)x - qx, ddy = (float)y - qy;\n"
"            float r = sqrt(ddx * ddx + ddy * ddy) / rad;\n"
"            float alpha = crisp ? 1.0f : clamp((1.0f - r) / 0.35f, 0.0f, 1.0f);\n"
"            if (!crisp) alpha = alpha * alpha * (3.0f - 2.0f * alpha);\n"
"            if (r > 1.0f || alpha <= 0.0f) continue;\n"
"            float shade = 1.0f + shad * (1.0f - sqrt(max(1.0f - r * r, 0.0f)));\n"
"            /* key: as in case 4 above; before the dot is written. */\n"
"            /* shimmer (p19): per-dot brightness flicker, hash of (eci, ecj) +\n"
"             * frame/3 bucket, scaled by source brightness. 0 = off. */\n"
"            if (p.p[CC_SHIMMER] > 0.0f) {\n"
"                float slum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;\n"
"                col *= look_shimmer_factor(eci, ecj, p.frame, slum, p.p[CC_SHIMMER]);\n"
"            }\n"
"            if (keyOn) {\n"
"                float lum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;\n"
"                float kt = clamp((lum - p.p[CC_KEY_LO]) / (p.p[CC_KEY_HI] - p.p[CC_KEY_LO]), 0.0f, 1.0f);\n"
"                col *= kt * kt * (3.0f - 2.0f * kt);\n"
"            }\n"
"            if (z > bestZ + 1e-6f) { bestZ = z; best = col * (shade * alpha); }\n"
"            }\n"
"        }\n"
"        dst[tid] = best;\n"
"}"
;

typedef struct {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLComputePipelineState> pipe_clear;
    id<MTLComputePipelineState> pipe_gate;
    id<MTLComputePipelineState> pipe_portal;
    id<MTLComputePipelineState> pipe_raster;
    id<MTLComputePipelineState> pipe_raster_mark;
    id<MTLComputePipelineState> pipe_compose;
    id<MTLComputePipelineState> pipe_vid;
    id<MTLComputePipelineState> pipe_se;
    id<MTLComputePipelineState> pipe_look_upload;
    id<MTLComputePipelineState> pipe_look_download;
    id<MTLComputePipelineState> pipe_look_stage;
    id<MTLComputePipelineState> pipe_look_ccball_contour;
    id<MTLComputePipelineState> pipe_look_ccball_relief;
    id<MTLComputePipelineState> pipe_look_ccball_sway;
    id<MTLComputePipelineState> pipe_look_ccball_halftone;
    id<MTLComputePipelineState> pipe_look_halftone_cells;
    id<MTLComputePipelineState> pipe_look_dashes;
    id<MTLComputePipelineState> pipe_look_glow_down;
    id<MTLComputePipelineState> pipe_look_box_h;
    id<MTLComputePipelineState> pipe_look_box_v;
    id<MTLComputePipelineState> pipe_look_glow_add;
    id<MTLComputePipelineState> pipe_look_diffuse;
    id<MTLComputePipelineState> pipe_look_composite;
    id<MTLComputePipelineState> pipe_look_matte;
    id<MTLComputePipelineState> pipe_hist;
    id<MTLComputePipelineState> pipe_luma;
    id<MTLComputePipelineState> pipe_sobel;
    id<MTLComputePipelineState> pipe_blur_h;
    id<MTLComputePipelineState> pipe_blur_v;
    id<MTLComputePipelineState> pipe_angle_coh;
    id<MTLComputePipelineState> pipe_mark_cs;
    id<MTLComputePipelineState> pipe_phase_map;
    /* --look float frame buffers (ping-pong), keyed by (w, h). */
    int lw, lh;
    id<MTLBuffer> look_a, look_b, look_in;
    id<MTLBuffer> look_scratch, look_scratch2;
    id<MTLBuffer> matte_mask;
    id<MTLBuffer> look_cells;
    id<MTLBuffer> look_cells2;
    id<MTLBuffer> look_height;
    /* Buffer cache, keyed by (w, h, stride, nspr) — reused across frames. */
    int cw, ch, cstride, cnspr;
    id<MTLBuffer> in;
    id<MTLBuffer> spr;
    id<MTLBuffer> accR, accG, accB;
    /* vid.glitch buffers, own cache: src snapshot + dst only (no sprites). */
    int vw, vh, vstride;
    id<MTLBuffer> vid_in, vid_out;
    /* spacengrave row table, grown to frame height on demand. */
    id<MTLBuffer> se_rows;
    size_t se_rows_len;
    /* spacengrave contour phase plane (w*h floats), grown on demand. */
    id<MTLBuffer> se_phase;
    size_t se_phase_len;
    /* dot.portal mark direction plane (2*w*h floats), grown on demand. */
    id<MTLBuffer> mark_cs;
    size_t mark_cs_len;
    /* dot.portal stipple: the 64x64 blue-noise rank tile, uploaded once
     * (size-independent — not in release_ctx_buffers). */
    id<MTLBuffer> bn;
} metal_ctx_t;

static metal_ctx_t ctx = { 0 };
static int ctx_ready = 0;

/* Guards ctx (device, buffer cache, render) against concurrent callers —
 * FCPX may render in parallel. The shared recursive lock lives in
 * fx_common (fx_common_lock/fx_common_unlock); a render path that
 * cannot take it has never been initialised — returns -1. Recursive,
 * so a re-entrant init cannot deadlock. ctx.device / ctx.queue are
 * borrowed from fx_common and must not be released here. */

static void release_ctx_buffers(void)
{
    [ctx.in release];     ctx.in = nil;
    [ctx.spr release];    ctx.spr = nil;
    [ctx.accR release];   ctx.accR = nil;
    [ctx.accG release];   ctx.accG = nil;
    [ctx.accB release];   ctx.accB = nil;
    ctx.cw = ctx.ch = ctx.cstride = ctx.cnspr = 0;
    [ctx.vid_in release]; ctx.vid_in = nil;
    [ctx.vid_out release]; ctx.vid_out = nil;
    ctx.vw = ctx.vh = ctx.vstride = 0;
    [ctx.se_rows release]; ctx.se_rows = nil;
    ctx.se_rows_len = 0;
    [ctx.se_phase release]; ctx.se_phase = nil;
    ctx.se_phase_len = 0;
    [ctx.mark_cs release];   ctx.mark_cs = nil;
    ctx.mark_cs_len = 0;
    [ctx.look_a release];    ctx.look_a = nil;
    [ctx.look_b release];    ctx.look_b = nil;
    [ctx.look_in release];   ctx.look_in = nil;
    [ctx.look_scratch release];  ctx.look_scratch = nil;
    [ctx.look_scratch2 release]; ctx.look_scratch2 = nil;
    [ctx.matte_mask release];    ctx.matte_mask = nil;
    [ctx.look_cells release];    ctx.look_cells = nil;
    [ctx.look_cells2 release];   ctx.look_cells2 = nil;
    [ctx.look_height release];   ctx.look_height = nil;
    ctx.lw = ctx.lh = 0;
}

static void ensure_buffers(int w, int h, int stride, int nspr)
{
    if (ctx.cw == w && ctx.ch == h && ctx.cstride == stride && ctx.cnspr == nspr)
        return;
    release_ctx_buffers();
    size_t nb = (size_t)w * (size_t)h * 3;
    size_t na = (size_t)w * (size_t)h * 4;
    ctx.in = [ctx.device newBufferWithLength:nb options:MTLResourceStorageModeShared];
    ctx.spr = [ctx.device newBufferWithLength:(size_t)nspr * 44 options:MTLResourceStorageModeShared];
    ctx.accR = [ctx.device newBufferWithLength:na options:MTLResourceStorageModeShared];
    ctx.accG = [ctx.device newBufferWithLength:na options:MTLResourceStorageModeShared];
    ctx.accB = [ctx.device newBufferWithLength:na options:MTLResourceStorageModeShared];
    if (!ctx.in || !ctx.spr || !ctx.accR || !ctx.accG || !ctx.accB) {
        release_ctx_buffers();
        return;
    }
    ctx.cw = w; ctx.ch = h; ctx.cstride = stride; ctx.cnspr = nspr;
}

/* Structs must match the MSL definitions exactly. */
typedef struct { int size, speed, gate, split, bright, w, h, stride, frame; } HoloP;
typedef struct { int size, fill, gate, halftone, relief, level, color, color2, crisp, glow, split, bright, w, h, stride, layout, depth, splitpx; } PortP;
typedef struct { int w, h, n; } GridP;
typedef struct { int w, h, n, shape; float asp01; } MarkP;
typedef struct { int npix; } CompP;

static void ensure_mark_cs(size_t need)
{
    if (need < sizeof(float))
        need = sizeof(float);
    if (ctx.mark_cs != nil && ctx.mark_cs_len >= need)
        return;
    [ctx.mark_cs release];
    ctx.mark_cs = [ctx.device newBufferWithLength:need options:MTLResourceStorageModeShared];
    ctx.mark_cs_len = ctx.mark_cs != nil ? need : 0;
}

static int metal_render_locked(int w, int h, int stride,
                               id<MTLComputePipelineState> gather,
                               const void *params, size_t paramlen,
                               int nspr,
                               const uint8_t *src, uint8_t *dst,
                               const float *cs, size_t ncs, const void *mark)
{
    if (ctx.device == nil)
        return -1;
    ensure_buffers(w, h, stride, nspr);
    if (ctx.in == nil)
        return -1;
    if (cs != NULL) {
        ensure_mark_cs(ncs * sizeof(float));
        if (ctx.mark_cs == nil)
            return -1;
        memcpy([ctx.mark_cs contents], cs, ncs * sizeof(float));
    }
    if (ctx.bn == nil) {
        ctx.bn = [ctx.device newBufferWithBytes:bluenoise64
                                         length:sizeof bluenoise64
                                        options:MTLResourceStorageModeShared];
        if (ctx.bn == nil)
            return -1;
    }

    size_t nb = (size_t)w * (size_t)h * 3;
    int npix = w * h;
    int tg = 256;
    GridP gp;
    CompP cp;

    @autoreleasepool {
        memcpy([ctx.in contents], src, nb);
        /* Zero every sprite slot: gather leaves skipped samples unwritten
         * and shared storage is not guaranteed zero-initialized — stale
         * slots with valid >= 0.5 would rasterize phantom sprites. */
        memset([ctx.spr contents], 0, (size_t)nspr * 44);
        id<MTLCommandBuffer> cb = [ctx.queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        if (cb == nil || enc == nil)
            return -1;
        MTLSize grid = MTLSizeMake(tg, 1, 1);

        gp.w = w; gp.h = h; gp.n = npix;
        cp.npix = npix;

        /* 1) clear the accumulator planes */
        [enc setComputePipelineState:ctx.pipe_clear];
        [enc setBuffer:ctx.accR offset:0 atIndex:0];
        [enc setBuffer:ctx.accG offset:0 atIndex:1];
        [enc setBuffer:ctx.accB offset:0 atIndex:2];
        [enc setBytes:&gp length:sizeof(gp) atIndex:3];
        [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
            threadsPerThreadgroup:grid];

        /* 2) gather sprites from the ORIGINAL pixels */
        [enc setComputePipelineState:gather];
        [enc setBuffer:ctx.in offset:0 atIndex:0];
        [enc setBuffer:ctx.spr offset:0 atIndex:1];
        [enc setBytes:params length:paramlen atIndex:2];
        [enc setBuffer:ctx.bn offset:0 atIndex:3];
        [enc dispatchThreadgroups:MTLSizeMake((nspr + tg - 1) / tg, 1, 1)
            threadsPerThreadgroup:grid];

        /* 3) rasterize (order-independent integer accumulation) */
        gp.n = nspr;
        if (cs != NULL && mark != NULL) {
            MarkP mpk = *(const MarkP *)mark;
            mpk.n = nspr;
            [enc setComputePipelineState:ctx.pipe_raster_mark];
            [enc setBuffer:ctx.spr offset:0 atIndex:0];
            [enc setBuffer:ctx.accR offset:0 atIndex:1];
            [enc setBuffer:ctx.accG offset:0 atIndex:2];
            [enc setBuffer:ctx.accB offset:0 atIndex:3];
            [enc setBytes:&mpk length:sizeof(mpk) atIndex:4];
            [enc setBuffer:ctx.mark_cs offset:0 atIndex:5];
            [enc dispatchThreadgroups:MTLSizeMake((nspr + tg - 1) / tg, 1, 1)
                threadsPerThreadgroup:grid];
        } else {
            [enc setComputePipelineState:ctx.pipe_raster];
            [enc setBuffer:ctx.spr offset:0 atIndex:0];
            [enc setBuffer:ctx.accR offset:0 atIndex:1];
            [enc setBuffer:ctx.accG offset:0 atIndex:2];
            [enc setBuffer:ctx.accB offset:0 atIndex:3];
            [enc setBytes:&gp length:sizeof(gp) atIndex:4];
            [enc dispatchThreadgroups:MTLSizeMake((nspr + tg - 1) / tg, 1, 1)
                threadsPerThreadgroup:grid];
        }

        /* 4) compose: dim(base) + accumulation, 255-clamped, in place */
        [enc setComputePipelineState:ctx.pipe_compose];
        [enc setBuffer:ctx.in offset:0 atIndex:0];
        [enc setBuffer:ctx.accR offset:0 atIndex:1];
        [enc setBuffer:ctx.accG offset:0 atIndex:2];
        [enc setBuffer:ctx.accB offset:0 atIndex:3];
        [enc setBytes:&cp length:sizeof(cp) atIndex:4];
        [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
            threadsPerThreadgroup:grid];

        [enc endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.error != nil) {
            fprintf(stderr, "retrofx metal: %s\n",
                    [[cb.error localizedDescription] UTF8String]);
            return -1;
        }
        memcpy(dst, [ctx.in contents], nb);
    }
    return 0;
}

/* Lock wrapper — holds the fx_common lock for the whole render + copy-back. */
static int metal_render(int w, int h, int stride,
                        id<MTLComputePipelineState> gather,
                        const void *params, size_t paramlen,
                        int nspr,
                        const uint8_t *src, uint8_t *dst,
                        const float *cs, size_t ncs, const void *mark)
{
    if (fx_common_lock() != 0)
        return -1; /* metal_fx_init() has never been called */
    int rc = metal_render_locked(w, h, stride, gather, params, paramlen,
                                 nspr, src, dst, cs, ncs, mark);
    fx_common_unlock();
    return rc;
}

/* ---- vid.glitch: one-shot src→dst kernel, no sprite pipeline ---------- */

static void ensure_vid_buffers(int w, int h, int stride)
{
    if (ctx.vw == w && ctx.vh == h && ctx.vstride == stride)
        return;
    if (ctx.vid_in != nil) {
        [ctx.vid_in release];  ctx.vid_in = nil;
        [ctx.vid_out release]; ctx.vid_out = nil;
    }
    ctx.vw = ctx.vh = ctx.vstride = 0;
    size_t nb = (size_t)w * (size_t)h * 3;
    ctx.vid_in  = [ctx.device newBufferWithLength:nb options:MTLResourceStorageModeShared];
    ctx.vid_out = [ctx.device newBufferWithLength:nb options:MTLResourceStorageModeShared];
    if (ctx.vid_in == nil || ctx.vid_out == nil) {
        if (ctx.vid_in != nil)  [ctx.vid_in release];  ctx.vid_in = nil;
        if (ctx.vid_out != nil) [ctx.vid_out release]; ctx.vid_out = nil;
        return;
    }
    ctx.vw = w; ctx.vh = h; ctx.vstride = stride;
}

/* Host mirror of the MSL RowTri — same fields, same order. */
typedef struct { int y; float tri; float tri2; } se_row_t;

static void ensure_se_rows(int nrows)
{
    size_t need = (size_t)nrows * sizeof(se_row_t);
    if (ctx.se_rows != nil && ctx.se_rows_len >= need)
        return;
    if (ctx.se_rows != nil) {
        [ctx.se_rows release];
        ctx.se_rows = nil;
    }
    ctx.se_rows_len = 0;
    ctx.se_rows = [ctx.device newBufferWithLength:need options:MTLResourceStorageModeShared];
    if (ctx.se_rows == nil) {
        ctx.se_rows_len = 0;
        return;
    }
    ctx.se_rows_len = need;
}

static void ensure_se_phase(size_t need)
{
    if (need < sizeof(float))
        need = sizeof(float);
    if (ctx.se_phase != nil && ctx.se_phase_len >= need)
        return;
    [ctx.se_phase release];
    ctx.se_phase = [ctx.device newBufferWithLength:need options:MTLResourceStorageModeShared];
    ctx.se_phase_len = ctx.se_phase != nil ? need : 0;
}

static int metal_render_vid_locked(id<MTLComputePipelineState> pipe,
                                   int w, int h, int stride,
                                   uint8_t *rgb,
                                   const void *state, size_t statelen)
{
    if (ctx.device == nil)
        return -1;
    ensure_vid_buffers(w, h, stride);
    if (ctx.vid_in == nil)
        return -1;

    size_t nb = (size_t)w * (size_t)h * 3;
    int npix = w * h;
    int tg = 256;

    @autoreleasepool {
        memcpy([ctx.vid_in contents], rgb, nb);
        id<MTLCommandBuffer> cb = [ctx.queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        if (cb == nil || enc == nil)
            return -1;
        [enc setComputePipelineState:pipe];
        [enc setBuffer:ctx.vid_in offset:0 atIndex:0];
        [enc setBuffer:ctx.vid_out offset:0 atIndex:1];
        [enc setBytes:state length:statelen atIndex:2];
        [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
        [enc endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.error != nil) {
            fprintf(stderr, "retrofx metal: %s\n",
                    [[cb.error localizedDescription] UTF8String]);
            return -1;
        }
        memcpy(rgb, [ctx.vid_out contents], nb);
    }
    return 0;
}

/* Lock wrapper — holds the fx_common lock for the whole render + copy-back. */
static int metal_render_vid(id<MTLComputePipelineState> pipe, int w, int h, int stride,
                            uint8_t *rgb,
                            const void *state, size_t statelen)
{
    if (fx_common_lock() != 0)
        return -1; /* metal_fx_init() has never been called */
    int rc = metal_render_vid_locked(pipe, w, h, stride, rgb, state, statelen);
    fx_common_unlock();
    return rc;
}

static int metal_render_se_locked(id<MTLComputePipelineState> pipe,
                                  int w, int h, int stride,
                                  uint8_t *rgb,
                                  const void *state, size_t statelen,
                                  const se_row_t *rows, int nrows,
                                  const float *phase, size_t nphase)
{
    if (ctx.device == nil)
        return -1;
    ensure_vid_buffers(w, h, stride);
    if (ctx.vid_in == nil)
        return -1;
    ensure_se_rows(nrows);
    if (ctx.se_rows == nil)
        return -1;
    ensure_se_phase(nphase * sizeof(float));
    if (ctx.se_phase == nil)
        return -1;

    size_t nb = (size_t)w * (size_t)h * 3;
    int npix = w * h;
    int tg = 256;

    @autoreleasepool {
        memcpy([ctx.vid_in contents], rgb, nb);
        memcpy([ctx.se_rows contents], rows, (size_t)nrows * sizeof(se_row_t));
        if (phase != NULL)
            memcpy([ctx.se_phase contents], phase, nphase * sizeof(float));
        id<MTLCommandBuffer> cb = [ctx.queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
        if (cb == nil || enc == nil)
            return -1;
        [enc setComputePipelineState:pipe];
        [enc setBuffer:ctx.vid_in offset:0 atIndex:0];
        [enc setBuffer:ctx.vid_out offset:0 atIndex:1];
        [enc setBytes:state length:statelen atIndex:2];
        [enc setBuffer:ctx.se_rows offset:0 atIndex:3];
        [enc setBuffer:ctx.se_phase offset:0 atIndex:4];
        [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
        [enc endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.error != nil) {
            fprintf(stderr, "retrofx metal: %s\n",
                    [[cb.error localizedDescription] UTF8String]);
            return -1;
        }
        memcpy(rgb, [ctx.vid_out contents], nb);
    }
    return 0;
}

/* Lock wrapper — holds the fx_common lock for the whole render + copy-back. */
static int metal_render_se(id<MTLComputePipelineState> pipe, int w, int h, int stride,
                           uint8_t *rgb,
                           const void *state, size_t statelen,
                           const se_row_t *rows, int nrows,
                           const float *phase, size_t nphase)
{
    if (fx_common_lock() != 0)
        return -1; /* metal_fx_init() has never been called */
    int rc = metal_render_se_locked(pipe, w, h, stride, rgb, state, statelen,
                                    rows, nrows, phase, nphase);
    fx_common_unlock();
    return rc;
}

static int metal_fx_init_locked(void);

int metal_fx_init(void)
{
    if (fx_common_lock() != 0)
        return -1;
    int rc = metal_fx_init_locked();
    fx_common_unlock();
    return rc;
}

static int metal_fx_init_locked(void)
{
    if (ctx_ready)
        return ctx.device != nil ? 0 : -1;
    /* Device + queue come from fx_common (shared with fx_crt/vhs/stream);
     * ctx.device / ctx.queue are borrowed and not released here. */
    if (fx_common_init() != 0)
        return -1;
    ctx.device = (id<MTLDevice>)fx_common_device();
    if (ctx.device == nil)
        return -1;
    ctx_ready = 1;

    @autoreleasepool {
        void *lib = NULL;
        size_t hdr_len = strlen(kLookParamsH);
        size_t sep_len = strlen("\n#line 1\n");
        size_t msl_len = strlen(kMSL);
        char *msl_joined = (char *)malloc(hdr_len + sep_len + msl_len + 1);
        if (msl_joined == NULL) {
            ctx_ready = 0;
            fx_common_shutdown();
            ctx.device = nil;
            return -1;
        }
        memcpy(msl_joined, kLookParamsH, hdr_len);
        memcpy(msl_joined + hdr_len, "\n#line 1\n", sep_len);
        memcpy(msl_joined + hdr_len + sep_len, kMSL, msl_len + 1);
        if (fx_common_compile_library(msl_joined, "metal_fx", &lib) != 0) {
            free(msl_joined);
            ctx_ready = 0;
            fx_common_shutdown();
            ctx.device = nil;
            return -1;
        }
        free(msl_joined);
        int fail = 0;
#define GETPIPE(name, var) \
    do { \
        if (fx_common_make_pipeline(lib, #name, (void **)&ctx.var) != 0) \
            fail = 1; \
    } while (0)
        GETPIPE(clear_acc, pipe_clear);
        GETPIPE(gather_gate, pipe_gate);
        GETPIPE(gather_portal, pipe_portal);
        GETPIPE(raster, pipe_raster);
        GETPIPE(raster_mark, pipe_raster_mark);
        GETPIPE(compose, pipe_compose);
        GETPIPE(vidglitch, pipe_vid);
        GETPIPE(spacengrave, pipe_se);
        GETPIPE(look_upload, pipe_look_upload);
        GETPIPE(look_download, pipe_look_download);
        GETPIPE(look_stage, pipe_look_stage);
        GETPIPE(look_ccball_contour, pipe_look_ccball_contour);
        GETPIPE(look_ccball_relief, pipe_look_ccball_relief);
        GETPIPE(look_ccball_sway, pipe_look_ccball_sway);
        GETPIPE(look_ccball_halftone, pipe_look_ccball_halftone);
        GETPIPE(look_halftone_cells, pipe_look_halftone_cells);
        GETPIPE(look_dashes, pipe_look_dashes);
        GETPIPE(look_glow_down, pipe_look_glow_down);
        GETPIPE(look_box_h, pipe_look_box_h);
        GETPIPE(look_box_v, pipe_look_box_v);
        GETPIPE(look_glow_add, pipe_look_glow_add);
        GETPIPE(look_diffuse, pipe_look_diffuse);
        GETPIPE(look_composite, pipe_look_composite);
        GETPIPE(hist_split, pipe_hist);
        GETPIPE(luma_plane, pipe_luma);
        GETPIPE(sobel, pipe_sobel);
        GETPIPE(blur_h, pipe_blur_h);
        GETPIPE(blur_v, pipe_blur_v);
        GETPIPE(angle_coh, pipe_angle_coh);
        GETPIPE(mark_cs, pipe_mark_cs);
        GETPIPE(phase_map, pipe_phase_map);
#undef GETPIPE
        /* matte kernel: own MSL (core/matte.m), own library. */
        if (fx_common_compile_pipeline(matte_msl(), "look_matte", "matte",
                                       (void **)&ctx.pipe_look_matte) != 0)
            fail = 1;
        if (fail) {
            fx_common_release(lib);
            ctx_ready = 0;
            fx_common_shutdown();
            ctx.device = nil;
            ctx.queue = nil;
            return -1;
        }
        ctx.queue = (id<MTLCommandQueue>)fx_common_queue();
        fx_common_release(lib);
    }
    return 0;
}

void metal_fx_shutdown(void)
{
    if (fx_common_lock() != 0)
        return; /* never initialised */
    release_ctx_buffers();
    [ctx.bn release];            ctx.bn = nil;
    [ctx.pipe_clear release];    ctx.pipe_clear = nil;
    [ctx.pipe_gate release];     ctx.pipe_gate = nil;
    [ctx.pipe_portal release];   ctx.pipe_portal = nil;
    [ctx.pipe_raster release];   ctx.pipe_raster = nil;
    [ctx.pipe_raster_mark release]; ctx.pipe_raster_mark = nil;
    [ctx.pipe_compose release];  ctx.pipe_compose = nil;
    [ctx.pipe_vid release];      ctx.pipe_vid = nil;
    [ctx.pipe_se release];       ctx.pipe_se = nil;
    [ctx.pipe_look_upload release];   ctx.pipe_look_upload = nil;
    [ctx.pipe_look_download release]; ctx.pipe_look_download = nil;
    [ctx.pipe_look_stage release];    ctx.pipe_look_stage = nil;
    [ctx.pipe_look_ccball_contour release]; ctx.pipe_look_ccball_contour = nil;
    [ctx.pipe_look_ccball_relief release];    ctx.pipe_look_ccball_relief = nil;
    [ctx.pipe_look_ccball_sway release];    ctx.pipe_look_ccball_sway = nil;
    [ctx.pipe_look_ccball_halftone release];    ctx.pipe_look_ccball_halftone = nil;
    [ctx.pipe_look_halftone_cells release];    ctx.pipe_look_halftone_cells = nil;
    [ctx.pipe_look_dashes release];        ctx.pipe_look_dashes = nil;
    [ctx.pipe_look_glow_down release]; ctx.pipe_look_glow_down = nil;
    [ctx.pipe_look_box_h release];     ctx.pipe_look_box_h = nil;
    [ctx.pipe_look_box_v release];     ctx.pipe_look_box_v = nil;
    [ctx.pipe_look_glow_add release];  ctx.pipe_look_glow_add = nil;
    [ctx.pipe_look_diffuse release];   ctx.pipe_look_diffuse = nil;
    [ctx.pipe_look_composite release];  ctx.pipe_look_composite = nil;
    [ctx.pipe_look_matte release];    ctx.pipe_look_matte = nil;
    [ctx.pipe_hist release];          ctx.pipe_hist = nil;
    [ctx.pipe_luma release];          ctx.pipe_luma = nil;
    [ctx.pipe_sobel release];         ctx.pipe_sobel = nil;
    [ctx.pipe_blur_h release];        ctx.pipe_blur_h = nil;
    [ctx.pipe_blur_v release];        ctx.pipe_blur_v = nil;
    [ctx.pipe_angle_coh release];     ctx.pipe_angle_coh = nil;
    [ctx.pipe_mark_cs release];       ctx.pipe_mark_cs = nil;
    [ctx.pipe_phase_map release];     ctx.pipe_phase_map = nil;
    ctx.queue = nil; /* borrowed from fx_common, released below */
    ctx.device = nil;
    ctx_ready = 0;
    fx_common_shutdown();
    fx_common_unlock();
}

/* ---- public C API ------------------------------------------------------ */

static void ensure_look_buffers(int w, int h)
{
    if (ctx.lw == w && ctx.lh == h)
        return;
    [ctx.look_a release]; ctx.look_a = nil;
    [ctx.look_b release]; ctx.look_b = nil;
    size_t nb = (size_t)w * (size_t)h * 16;
    ctx.look_a = [ctx.device newBufferWithLength:nb options:MTLResourceStorageModeShared];
    ctx.look_b = [ctx.device newBufferWithLength:nb options:MTLResourceStorageModeShared];
    ctx.look_in = [ctx.device newBufferWithLength:(size_t)w * (size_t)h * 3
                                 options:MTLResourceStorageModeShared];
    ctx.look_scratch = [ctx.device newBufferWithLength:nb options:MTLResourceStorageModeShared];
    ctx.look_scratch2 = [ctx.device newBufferWithLength:nb options:MTLResourceStorageModeShared];
    ctx.matte_mask = [ctx.device newBufferWithLength:(size_t)w * (size_t)h * sizeof(float)
                                       options:MTLResourceStorageModeShared];
    ctx.look_cells = [ctx.device newBufferWithLength:(size_t)(w + 2) * (size_t)(h + 2) * 16
                                       options:MTLResourceStorageModeShared];
    ctx.look_cells2 = [ctx.device newBufferWithLength:(size_t)(w + 2) * (size_t)(h + 2) * 16
                                       options:MTLResourceStorageModeShared];
    ctx.look_height = [ctx.device newBufferWithLength:(size_t)((w + 7) / 8) * (size_t)((h + 7) / 8) * sizeof(float)
                                       options:MTLResourceStorageModeShared];
    ctx.lw = (ctx.look_a && ctx.look_b && ctx.look_in && ctx.look_scratch && ctx.look_scratch2 && ctx.matte_mask && ctx.look_cells && ctx.look_cells2 && ctx.look_height) ? w : 0;
    ctx.lh = (ctx.look_a && ctx.look_b && ctx.look_in && ctx.look_scratch && ctx.look_scratch2 && ctx.matte_mask && ctx.look_cells && ctx.look_cells2 && ctx.look_height) ? h : 0;
}

typedef struct { int w, h, stride, stage, frame; float p[LOOK_NPARAMS]; int i0, i1, i2, i3; float fx, fy, fr, ox, oy; } LookP;
typedef struct { int w; int h; float level; } MatteP; /* look_matte (core/matte.m) */

/* Last face/head for ccball.detail (p25), tracked across frames. */
static float head_cx, head_cy, head_size;
static int head_valid, head_held;
/* Follow point for ccball.follow (p26), separate from the face tracking. */
static float follow_cx, follow_cy;
static int follow_valid;
/* Previous height map for ccball.body (p27), temporally smoothed. */
static float *height_prev;
static int height_prev_w, height_prev_h;

int metal_look(uint8_t *rgb, int width, int height, int stride,
               const look_stage_t *stages, int nstages, int frame)
{
    if (rgb == NULL || width <= 0 || height <= 0 || stride < width * 3 ||
        nstages < 0 || (nstages > 0 && stages == NULL))
        return -1;
    for (int k = 0; k < nstages; k++)
        if (stages[k].stage < 0 || stages[k].stage >= LOOK_STAGE_COUNT)
            return -1;
    matte_begin_frame(frame);
    if (fx_common_lock() != 0)
        return -1; /* Metal only: never fall back to CPU */
    int rc = -1;
    float *matte_host = NULL; /* Vision mask, from the entry source frame */
    if (metal_fx_init_locked() == 0) {
        ensure_look_buffers(width, height);
        /* Matte: one mask per frame, from the actual source `rgb`
         * before any stage runs. Level 0 (or no matte stage) skips
         * Vision entirely. Failure is loud: no dispatch, rc stays -1. */
        int matte_on = 0, matte_failed = 0, body_on = 0;
        for (int k = 0; k < nstages; k++) {
            if (stages[k].stage == LOOK_STAGE_MATTE && stages[k].p[MA_LEVEL] > 0.0f)
                matte_on = 1;
            if (stages[k].stage == LOOK_STAGE_CCBALL && stages[k].p[CC_SIZE_MAX] > 0.0f &&
                stages[k].p[CC_BODY] > 0.0f)
                body_on = 1;
            if (stages[k].stage == LOOK_STAGE_CCBALL && stages[k].p[CC_SIZE_MAX] > 0.0f) {
                /* Both cell buffers hold (w + 2) * (h + 2) dots. */
                double pc = stages[k].p[CC_PITCH_PX] > 1.0f ? stages[k].p[CC_PITCH_PX] : 1.0;
                double rc_ = pc * (stages[k].p[CC_ROWS] > 0.0f ? stages[k].p[CC_ROWS] : 1.0);
                if (stages[k].p[CC_DETAIL] > 0.0f && pc >= 4.0) { pc *= 0.5; rc_ *= 0.5; }
                if ((ceil(width / pc) + 2.0) * (ceil(height / rc_) + 2.0) >
                    (double)(width + 2) * (double)(height + 2)) {
                    fprintf(stderr, "look: ccball dots too small (raise pitch_px or rows)\n");
                    matte_failed = 1;
                }
            }
        }
        if (!matte_failed && (matte_on || body_on) && matte_mask(rgb, width, height, stride, &matte_host) != 0) {
            fprintf(stderr, "matte: Vision mask failed, aborting frame\n");
            matte_failed = 1;
        }
        /* Detail: one head lookup per frame for a halftone ccball stage
         * with p25 > 0. Tracked: centre follows, size is smoothed,
         * a miss holds the last face for up to 10 frames. */
        float face_cx = 0.0f, face_cy = 0.0f, face_size = 0.0f;
        int face_valid = 0;
        int detail_on = 0, follow_on = 0;
        for (int k = 0; k < nstages; k++) {
            if (stages[k].stage == LOOK_STAGE_CCBALL && stages[k].p[CC_SIZE_MAX] > 0.0f &&
                stages[k].p[CC_DETAIL] > 0.0f)
                detail_on = 1;
            if (stages[k].stage == LOOK_STAGE_CCBALL && stages[k].p[CC_FOLLOW] > 0.0f &&
                matte_get_subject() == MATTE_PERSON)
                follow_on = 1;
        }
        if (frame == 0) { head_valid = 0; head_held = 0; follow_valid = 0; }
        if (!matte_failed && (detail_on || follow_on)) {
            float ncx = 0.0f, ncy = 0.0f, nsize = 0.0f;
            int frc = matte_head(rgb, width, height, stride, &ncx, &ncy, &nsize);
            if (frc < 0) {
                fprintf(stderr, "matte: Vision head failed, aborting frame\n");
                matte_failed = 1;
            } else if (frc == 1) {
                head_cx = ncx; head_cy = ncy;
                head_size = head_valid ? 0.7f * head_size + 0.3f * nsize : nsize;
                head_valid = 1; head_held = 0;
                if (matte_get_subject() == MATTE_PERSON) {
                if (!follow_valid) {
                    follow_cx = ncx; follow_cy = ncy; follow_valid = 1;
                } else {
                    float d = sqrtf((ncx - follow_cx) * (ncx - follow_cx) +
                                    (ncy - follow_cy) * (ncy - follow_cy));
                    float kk = d / 3.0f;
                    if (kk < 0.25f) kk = 0.25f;
                    if (kk > 1.0f) kk = 1.0f;
                    follow_cx += kk * (ncx - follow_cx);
                    follow_cy += kk * (ncy - follow_cy);
                }
                }
            } else if (head_valid) {
                if (++head_held > 10) { head_valid = 0; head_held = 0; }
            }
            face_valid = head_valid;
            face_cx = head_cx; face_cy = head_cy; face_size = head_size;
        }
        /* Any subject: track the cutout mask and add its movement to the
         * follow point (never replace it). Mask even when matte is off.
         * Heads are not used here. */
        int track_on = 0;
        for (int k = 0; k < nstages; k++)
            if (stages[k].stage == LOOK_STAGE_CCBALL && stages[k].p[CC_FOLLOW] > 0.0f &&
                matte_get_subject() == MATTE_ANY)
                track_on = 1;
        if (track_on && !matte_failed) {
            if (matte_host == NULL && matte_mask(rgb, width, height, stride, &matte_host) != 0) {
                fprintf(stderr, "matte: Vision mask failed, aborting frame\n");
                matte_failed = 1;
            } else if (matte_host != NULL) {
                if (!follow_valid) {
                    int minx = width, miny = height, maxx = -1, maxy = -1;
                    for (int y = 0; y < height; y++)
                        for (int x = 0; x < width; x++)
                            if (matte_host[(size_t)y * width + x] > 0.5f) {
                                if (x < minx) minx = x;
                                if (x > maxx) maxx = x;
                                if (y < miny) miny = y;
                                if (y > maxy) maxy = y;
                            }
                    if (maxx >= 0) {
                        follow_cx = (float)(minx + maxx + 1) / 2.0f;
                        follow_cy = (float)(miny + maxy + 1) / 2.0f;
                        follow_valid = 1;
                    }
                }
                float tdx = 0.0f, tdy = 0.0f;
                int trc = matte_track(rgb, width, height, stride, matte_host, &tdx, &tdy);
                if (trc < 0) {
                    fprintf(stderr, "matte: Vision track failed, aborting frame\n");
                    matte_failed = 1;
                } else if (trc == 1 && follow_valid) {
                    follow_cx += tdx; follow_cy += tdy;
                }
            }
        }
        /* Body: fill the height map, smoothed 0.5/0.5 with the previous
         * frame's map (fresh on frame 0 or a size change). */
        if (body_on && !matte_failed && matte_host != NULL && ctx.look_height) {
            int hw = (width + 7) / 8, hh = (height + 7) / 8;
            float *hnew = (float *)malloc((size_t)hw * (size_t)hh * sizeof(float));
            if (hnew == NULL || matte_height(matte_host, width, height, hnew) != 0) {
                fprintf(stderr, "matte: height map failed, aborting frame\n");
                free(hnew);
                matte_failed = 1;
            } else if (frame == 0 || height_prev == NULL ||
                       height_prev_w != width || height_prev_h != height) {
                memcpy([ctx.look_height contents], hnew,
                       (size_t)hw * (size_t)hh * sizeof(float));
                free(height_prev); height_prev = hnew;
                height_prev_w = width; height_prev_h = height;
            } else {
                for (size_t i = 0; i < (size_t)hw * (size_t)hh; i++)
                    height_prev[i] = 0.5f * height_prev[i] + 0.5f * hnew[i];
                memcpy([ctx.look_height contents], height_prev,
                       (size_t)hw * (size_t)hh * sizeof(float));
                free(hnew);
            }
        }
        if (!matte_failed && ctx.look_a && ctx.look_b && ctx.look_in && ctx.matte_mask && ctx.look_height &&
            ctx.pipe_look_upload && ctx.pipe_look_stage && ctx.pipe_look_download &&
            (!matte_on || matte_host != NULL)) {
            size_t nb = (size_t)width * (size_t)height * 3;
            int npix = width * height;
            int tg = 256;
            @autoreleasepool {
                memcpy([ctx.look_in contents], rgb, nb);
                id<MTLCommandBuffer> cb = [ctx.queue commandBuffer];
                id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
                if (enc) {
                    LookP lp;
                    memset(&lp, 0, sizeof lp);
                    lp.w = width; lp.h = height; lp.stride = stride; lp.frame = frame;
                    /* upload 8-bit -> float4 in look_a */
                    [enc setComputePipelineState:ctx.pipe_look_upload];
                    [enc setBuffer:ctx.look_in offset:0 atIndex:0];
                    [enc setBuffer:ctx.look_a offset:0 atIndex:1];
                    [enc setBytes:&lp length:sizeof(lp) atIndex:2];
                    [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                    /* stages, ping-ponging look_a <-> look_b */
                    id<MTLBuffer> cur = ctx.look_a, nxt = ctx.look_b;
                    for (int k = 0; k < nstages; k++) {
                        if (stages[k].stage == LOOK_STAGE_GLOW && stages[k].p[GL_THRESHOLD] < 100.0f) {
                            /* Pyramid glow: threshold+downsample chain,
                             * 3 box passes at the level, then add. */
                            float eff = stages[k].p[GL_RADIUS] * (float)width / 1920.0f;
                            int level = (eff <= 8.0f) ? 0 : ((eff <= 24.0f) ? 1 : ((eff <= 72.0f) ? 2 : 3));
                            int sw = width, sh = height;
                            id<MTLBuffer> srcb = cur, dstb = ctx.look_scratch;
                            LookP gp;
                            for (int lv = 0; lv < level; lv++) {
                                memset(&gp, 0, sizeof gp);
                                gp.w = sw; gp.h = sh; gp.p[GL_THRESHOLD] = stages[k].p[GL_THRESHOLD] / 100.0f; gp.i0 = (lv == 0) ? 1 : 0;
                                [enc setComputePipelineState:ctx.pipe_look_glow_down];
                                [enc setBuffer:srcb offset:0 atIndex:0];
                                [enc setBuffer:dstb offset:0 atIndex:1];
                                [enc setBytes:&gp length:sizeof(gp) atIndex:2];
                                [enc dispatchThreadgroups:MTLSizeMake(((sw / 2 * sh / 2) + tg - 1) / tg, 1, 1)
                                    threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                                sw /= 2; sh /= 2;
                                id<MTLBuffer> tmp = srcb; srcb = dstb; dstb = (dstb == ctx.look_scratch) ? ctx.look_scratch2 : ctx.look_scratch;
                                (void)tmp;
                            }
                            int br = (int)(eff * 0.5f / (float)(1 << level) + 0.5f);
                            if (br < 1) br = 1;
                            for (int pass = 0; pass < 3; pass++) {
                                memset(&gp, 0, sizeof gp);
                                gp.w = sw; gp.h = sh; gp.i0 = br;
                                [enc setComputePipelineState:(pass == 1) ? ctx.pipe_look_box_v : ctx.pipe_look_box_h];
                                [enc setBuffer:srcb offset:0 atIndex:0];
                                [enc setBuffer:dstb offset:0 atIndex:1];
                                [enc setBytes:&gp length:sizeof(gp) atIndex:2];
                                [enc dispatchThreadgroups:MTLSizeMake((sw * sh + tg - 1) / tg, 1, 1)
                                    threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                                id<MTLBuffer> tmp = srcb; srcb = dstb; dstb = (dstb == ctx.look_scratch) ? ctx.look_scratch2 : ctx.look_scratch;
                                (void)tmp;
                            }
                            memset(&gp, 0, sizeof gp);
                            gp.w = width; gp.h = height; gp.p[GL_INTENSITY] = stages[k].p[GL_INTENSITY];
                            gp.p[GL_COLOR_R] = stages[k].p[GL_COLOR_R]; gp.p[GL_COLOR_G] = stages[k].p[GL_COLOR_G]; gp.p[GL_COLOR_B] = stages[k].p[GL_COLOR_B]; gp.p[GL_AMOUNT] = stages[k].p[GL_AMOUNT];
                            gp.i1 = sw; gp.i2 = sh;
                            [enc setComputePipelineState:ctx.pipe_look_glow_add];
                            [enc setBuffer:cur offset:0 atIndex:0];
                            [enc setBuffer:srcb offset:0 atIndex:1];
                            [enc setBuffer:nxt offset:0 atIndex:2];
                            [enc setBytes:&gp length:sizeof(gp) atIndex:3];
                            [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                                threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                            id<MTLBuffer> tmp = cur; cur = nxt; nxt = tmp;
                            continue;
                        }
                        if (stages[k].stage == LOOK_STAGE_DIFFUSE) {
                            /* Error diffusion: one thread per row, dispatched
                             * serially on this encoder so the scratch row is
                             * a safe down-error handoff between rows. */
                            LookP dp;
                            memset(&dp, 0, sizeof dp);
                            dp.w = width; dp.h = height; dp.stride = stride;
                            memcpy(dp.p, stages[k].p, sizeof dp.p);
                            for (int q = 0; q < 4; q++) { int *dst = &dp.i0 + q; *dst = stages[k].i[q]; }
                            [enc setComputePipelineState:ctx.pipe_look_diffuse];
                            [enc setBuffer:cur offset:0 atIndex:0];
                            [enc setBuffer:nxt offset:0 atIndex:1];
                            [enc setBuffer:ctx.look_scratch offset:0 atIndex:2];
                            for (int y = 0; y < height; y++) {
                                dp.frame = y;
                                [enc setBytes:&dp length:sizeof(dp) atIndex:3];
                                [enc dispatchThreadgroups:MTLSizeMake(1, 1, 1)
                                    threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
                            }
                            id<MTLBuffer> tmp = cur; cur = nxt; nxt = tmp;
                            continue;
                        }
                        if (stages[k].stage == LOOK_STAGE_COMPOSITE) {
                            /* Blend cur with the untouched 8-bit input. */
                            LookP cp;
                            memset(&cp, 0, sizeof cp);
                            cp.w = width; cp.h = height; cp.stride = stride;
                            memcpy(cp.p, stages[k].p, sizeof cp.p);
                            for (int q = 0; q < 4; q++) { int *dst = &cp.i0 + q; *dst = stages[k].i[q]; }
                            [enc setComputePipelineState:ctx.pipe_look_composite];
                            [enc setBuffer:ctx.look_in offset:0 atIndex:0];
                            [enc setBuffer:cur offset:0 atIndex:1];
                            [enc setBuffer:nxt offset:0 atIndex:2];
                            [enc setBytes:&cp length:sizeof(cp) atIndex:3];
                            [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                                threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                            id<MTLBuffer> tmp = cur; cur = nxt; nxt = tmp;
                            continue;
                        }

                        if (stages[k].stage == LOOK_STAGE_MATTE) {
                            /* Own kernel (core/matte.m), mask from the
                             * entry source frame. Level 0 = off: skip
                             * without swapping, byte-identical. */
                            if (stages[k].p[MA_LEVEL] <= 0.0f || matte_host == NULL)
                                continue;
                            MatteP mp;
                            mp.w = width; mp.h = height; mp.level = stages[k].p[MA_LEVEL];
                            memcpy([ctx.matte_mask contents], matte_host,
                                   (size_t)npix * sizeof(float));
                            [enc setComputePipelineState:ctx.pipe_look_matte];
                            [enc setBuffer:cur offset:0 atIndex:0];
                            [enc setBuffer:nxt offset:0 atIndex:1];
                            [enc setBuffer:ctx.matte_mask offset:0 atIndex:2];
                            [enc setBytes:&mp length:sizeof(mp) atIndex:3];
                            [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                                threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                            id<MTLBuffer> tmp = cur; cur = nxt; nxt = tmp;
                            continue;
                        }

                        memset(&lp, 0, sizeof lp);
                        lp.w = width; lp.h = height; lp.stride = stride;
                        lp.stage = stages[k].stage; lp.frame = frame;
                        memcpy(lp.p, stages[k].p, sizeof lp.p);
                        for (int q = 0; q < 4; q++) {
                            int *dst = &lp.i0 + q;
                            *dst = stages[k].i[q];
                        }
                        if (stages[k].stage == LOOK_STAGE_CCBALL && lp.p[CC_SIZE_MAX] > 0.0f &&
                            lp.p[CC_DETAIL] > 0.0f) {
                            lp.fx = face_cx; lp.fy = face_cy;
                            lp.fr = face_valid ? 0.8f * face_size : 0.0f;
                        }
                        if (stages[k].stage == LOOK_STAGE_CCBALL && lp.p[CC_FOLLOW] > 0.0f &&
                            follow_valid) {
                            float pitch_o = lp.p[CC_PITCH_PX] > 1.0f ? lp.p[CC_PITCH_PX] : 1.0f;
                            float rowPitch_o = pitch_o * (lp.p[CC_ROWS] > 0.0f ? lp.p[CC_ROWS] : 1.0f);
                            lp.ox = follow_cx - ceilf(follow_cx / pitch_o) * pitch_o;
                            lp.oy = follow_cy - ceilf(follow_cy / rowPitch_o) * rowPitch_o;
                        }
                        if (stages[k].stage == LOOK_STAGE_CCBALL && lp.p[CC_SIZE_MAX] > 0.0f && ctx.pipe_look_halftone_cells && ctx.look_cells) {
                            float pitch_c = stages[k].p[CC_PITCH_PX] > 1.0f ? stages[k].p[CC_PITCH_PX] : 1.0f;
                            float rowPitch_c = pitch_c * (stages[k].p[CC_ROWS] > 0.0f ? stages[k].p[CC_ROWS] : 1.0f);
                            int cw_c = (int)ceil((float)width / pitch_c) + 1;
                            int ch_c = (int)ceil((float)height / rowPitch_c) + 1;
                            [enc setComputePipelineState:ctx.pipe_look_halftone_cells];
                            [enc setBuffer:cur offset:0 atIndex:0];
                            [enc setBuffer:ctx.look_cells offset:0 atIndex:1];
                            [enc setBuffer:ctx.look_height offset:0 atIndex:3];
                            [enc setBytes:&lp length:sizeof(lp) atIndex:2];
                            [enc dispatchThreadgroups:MTLSizeMake((cw_c * ch_c + tg - 1) / tg, 1, 1)
                                threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                            if (lp.p[CC_DETAIL] > 0.0f && lp.fr > 0.0f && pitch_c >= 4.0f && ctx.look_cells2) {
                                LookP lp2 = lp; lp2.p[CC_PITCH_PX] = lp.p[CC_PITCH_PX] * 0.5f;
                                int cw2_c = (int)ceil((float)width / (pitch_c * 0.5f)) + 1;
                                int ch2_c = (int)ceil((float)height / (rowPitch_c * 0.5f)) + 1;
                                [enc setComputePipelineState:ctx.pipe_look_halftone_cells];
                                [enc setBuffer:cur offset:0 atIndex:0];
                                [enc setBuffer:ctx.look_cells2 offset:0 atIndex:1];
                                [enc setBuffer:ctx.look_height offset:0 atIndex:3];
                                [enc setBytes:&lp2 length:sizeof(lp2) atIndex:2];
                                [enc dispatchThreadgroups:MTLSizeMake((cw2_c * ch2_c + tg - 1) / tg, 1, 1)
                                    threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                            }
                            /* After both cell passes: they bind look_height at 3. */
                            [enc setBuffer:ctx.look_cells offset:0 atIndex:3];
                        }
                        [enc setComputePipelineState:(stages[k].stage == LOOK_STAGE_CCBALL && stages[k].p[CC_SIZE_MAX] > 0.0f && ctx.pipe_look_ccball_halftone) ? ctx.pipe_look_ccball_halftone : (stages[k].stage == LOOK_STAGE_DASHES && ctx.pipe_look_dashes) ? ctx.pipe_look_dashes : (stages[k].stage == LOOK_STAGE_CCBALL && stages[k].p[CC_SWAY_DEG] > 0.0f && stages[k].p[CC_SWAY_PERIOD] > 0.0f && ctx.pipe_look_ccball_sway) ? ctx.pipe_look_ccball_sway : (stages[k].stage == LOOK_STAGE_CCBALL && stages[k].p[CC_RELIEF_R] > 0.0f && stages[k].p[CC_RELIEF_AMP] > 0.0f && ctx.pipe_look_ccball_relief) ? ctx.pipe_look_ccball_relief : (stages[k].stage == LOOK_STAGE_CCBALL && stages[k].p[CC_CONTOUR_AMP] > 0.0f && ctx.pipe_look_ccball_contour) ? ctx.pipe_look_ccball_contour : ctx.pipe_look_stage];
                        [enc setBuffer:cur offset:0 atIndex:0];
                        [enc setBuffer:nxt offset:0 atIndex:1];
                        if (stages[k].stage == LOOK_STAGE_CCBALL && stages[k].p[CC_SIZE_MAX] > 0.0f && ctx.pipe_look_ccball_halftone)
                            [enc setBuffer:ctx.look_cells2 ? ctx.look_cells2 : ctx.look_cells offset:0 atIndex:4];
                        [enc setBytes:&lp length:sizeof(lp) atIndex:2];
                        [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                            threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                        id<MTLBuffer> tmp = cur; cur = nxt; nxt = tmp;
                    }
                    /* download float4 -> 8-bit in look_in */
                    [enc setComputePipelineState:ctx.pipe_look_download];
                    [enc setBuffer:cur offset:0 atIndex:0];
                    [enc setBuffer:ctx.look_in offset:0 atIndex:1];
                    [enc setBytes:&lp length:sizeof(lp) atIndex:2];
                    [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                    [enc endEncoding];
                    [cb commit];
                    [cb waitUntilCompleted];
                    if (cb.error == nil) {
                        memcpy(rgb, [ctx.look_in contents], nb);
                        rc = 0;
                    } else {
                        fprintf(stderr, "retrofx metal: %s\n",
                                [[cb.error localizedDescription] UTF8String]);
                    }
                }
            }
        }
    }
    free(matte_host);
    fx_common_unlock();
    return rc;
}

/* ---- batch 5 helpers (Metal only). Host Otsu / hue only: per-frame arithmetic
 * and the 256-bin threshold pick, as PLAN hard rule 4 allows. ---- */
typedef struct { int w, h, stride; } HistP;
typedef struct { int w, h, stride, radius; } FlowP;
typedef struct { int w, h, r; } BlurP;
typedef struct { int w, h, density; } PhaseP;

static id<MTLBuffer> fx_new_buf(size_t len)
{
    if (ctx.device == nil || len == 0)
        return nil;
    return [ctx.device newBufferWithLength:len options:MTLResourceStorageModeShared];
}

/* Hue (0..360; 360 = white) to unit wheel colours. Small host helper:
 * mirrors portal_hue() in core/dot.c expression-for-expression. */
static void metal_portal_hue(float hue, float *r1, float *g1, float *b1)
{
    if (hue < 0.0f) hue = 0.0f;
    if (hue >= 360.0f) { *r1 = 1.0f; *g1 = 1.0f; *b1 = 1.0f; return; }
    float h6 = fmaf(hue, 1.0f / 60.0f, 0.0f);
    int i = (int)h6;
    if (i > 5) i = 5;
    float fr = fmaf(h6, 1.0f, -(float)i);
    if (i == 0)      { *r1 = 1.0f; *g1 = fr;        *b1 = 0.0f; }
    else if (i == 1) { *r1 = 1.0f; *g1 = 1.0f;      *b1 = fr; }
    else if (i == 2) { *r1 = 0.0f; *g1 = 1.0f;      *b1 = fr; }
    else if (i == 3) { *r1 = 0.0f; *g1 = fr;        *b1 = 1.0f; }
    else if (i == 4) { *r1 = fr;   *g1 = 0.0f;      *b1 = 1.0f; }
    else             { *r1 = 1.0f; *g1 = 0.0f;      *b1 = fr; }
}

/* Metal histogram (atomic counts); Otsu threshold pick stays on the
 * host, verbatim from portal_split() in core/dot.c. */
static int metal_portal_split(const uint8_t *rgb, int width, int height,
                              int stride, int *bright)
{
    if (rgb == NULL || width <= 0 || height <= 0 || stride < width * 3) {
        if (bright != NULL) *bright = 0;
        return 128;
    }
    if (fx_common_lock() != 0)
        return 128;
    int rc = 128;
    if (metal_fx_init_locked() == 0 && ctx.pipe_hist != nil) {
        id<MTLBuffer> in = nil, hist = nil;
        @autoreleasepool {
            in = fx_new_buf((size_t)width * (size_t)height * 3);
            hist = fx_new_buf(256 * sizeof(uint32_t));
            if (in != nil && hist != nil) {
                memset([in contents], 0, (size_t)width * (size_t)height * 3);
                memcpy([in contents], rgb, (size_t)width * (size_t)height * 3);
                memset([hist contents], 0, 256 * sizeof(uint32_t));
                HistP p; p.w = width; p.h = height; p.stride = stride;
                id<MTLCommandBuffer> cb = [ctx.queue commandBuffer];
                id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
                if (cb != nil && enc != nil) {
                    int npix = width * height, tg = 256;
                    [enc setComputePipelineState:ctx.pipe_hist];
                    [enc setBuffer:in offset:0 atIndex:0];
                    [enc setBuffer:hist offset:0 atIndex:1];
                    [enc setBytes:&p length:sizeof(p) atIndex:2];
                    [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                    [enc endEncoding];
                    [cb commit];
                    [cb waitUntilCompleted];
                    if (cb.error == nil) {
                        uint32_t h[256];
                        unsigned long histl[256];
                        memcpy(h, [hist contents], sizeof h);
                        for (int i = 0; i < 256; i++) histl[i] = (unsigned long)h[i];
                        unsigned long N = 0, tm = 0;
                        for (int i = 0; i < 256; i++) { N += histl[i]; tm += histl[i] * (unsigned long)i; }
                        unsigned long w0 = 0, m0 = 0, best = 0;
                        int best_i = 128;
                        for (int i = 0; i < 255; i++) {
                            w0 += histl[i]; m0 += histl[i] * (unsigned long)i;
                            unsigned long w1 = N - w0;
                            if (w0 == 0 || w1 == 0) continue;
                            float mu0 = (float)m0 / (float)w0;
                            float mu1 = (float)(tm - m0) / (float)w1;
                            float d = mu0 - mu1;
                            float v = (float)w0 * (float)w1 * d * d;
                            if (v > best) { best = v; best_i = i; }
                        }
                        if (bright != NULL) {
                            unsigned long dark = 0;
                            for (int i = 0; i < best_i; i++) dark += histl[i];
                            *bright = (dark * 2 > N) ? 1 : 0;
                        }
                        rc = best_i;
                    } else {
                        fprintf(stderr, "retrofx metal: %s\n", [[cb.error localizedDescription] UTF8String]);
                    }
                }
            }
        }
        [in release]; [hist release];
    }
    fx_common_unlock();
    return rc;
}

static void dispatch_blur(id<MTLComputeCommandEncoder> enc, id<MTLBuffer> src,
                          id<MTLBuffer> tmp, int w, int h, int r)
{
    BlurP bp; bp.w = w; bp.h = h; bp.r = r;
    [enc setComputePipelineState:ctx.pipe_blur_h];
    [enc setBuffer:src offset:0 atIndex:0];
    [enc setBuffer:tmp offset:0 atIndex:1];
    [enc setBytes:&bp length:sizeof(bp) atIndex:2];
    [enc dispatchThreadgroups:MTLSizeMake(h, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
    [enc setComputePipelineState:ctx.pipe_blur_v];
    [enc setBuffer:tmp offset:0 atIndex:0];
    [enc setBuffer:src offset:0 atIndex:1];
    [enc setBytes:&bp length:sizeof(bp) atIndex:2];
    [enc dispatchThreadgroups:MTLSizeMake(w, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
}

/* Metal dot_mark_dir: luma -> Sobel -> direct-sum blur (radius > 0) ->
 * angle/coh -> cos/sin. Mirrors dot_mark_dir()/flow_field() in dot.c/flow.c. */
static int metal_dot_mark_dir(const uint8_t *rgb, int width, int height,
                              int stride, int radius, float *out_cs)
{
    if (rgb == NULL || width <= 0 || height <= 0 || stride < width * 3 ||
        out_cs == NULL || radius < 0 || width < 3 || height < 3)
        return -1;
    if (fx_common_lock() != 0)
        return -1;
    int rc = -1;
    if (metal_fx_init_locked() == 0 && ctx.pipe_luma != nil && ctx.pipe_sobel != nil &&
        ctx.pipe_blur_h != nil && ctx.pipe_blur_v != nil &&
        ctx.pipe_angle_coh != nil && ctx.pipe_mark_cs != nil) {
        size_t n = (size_t)width * (size_t)height;
        id<MTLBuffer> in = nil, luma = nil, tmp = nil, jxx = nil, jxy = nil, jyy = nil;
        id<MTLBuffer> angle = nil, coh = nil, csb = nil;
        @autoreleasepool {
            in = fx_new_buf(n * 3);
            luma = fx_new_buf(n * sizeof(float));
            tmp = fx_new_buf(n * sizeof(float));
            jxx = fx_new_buf(n * sizeof(float));
            jxy = fx_new_buf(n * sizeof(float));
            jyy = fx_new_buf(n * sizeof(float));
            angle = fx_new_buf(n * sizeof(float));
            coh = fx_new_buf(n * sizeof(float));
            csb = fx_new_buf(2 * n * sizeof(float));
            if (in && luma && tmp && jxx && jxy && jyy && angle && coh && csb) {
                memcpy([in contents], rgb, n * 3);
                FlowP p; p.w = width; p.h = height; p.stride = stride; p.radius = radius;
                id<MTLCommandBuffer> cb = [ctx.queue commandBuffer];
                id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
                if (cb != nil && enc != nil) {
                    int npix = width * height, tg = 256;
                    [enc setComputePipelineState:ctx.pipe_luma];
                    [enc setBuffer:in offset:0 atIndex:0];
                    [enc setBuffer:luma offset:0 atIndex:1];
                    [enc setBytes:&p length:sizeof(p) atIndex:2];
                    [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                    [enc setComputePipelineState:ctx.pipe_sobel];
                    [enc setBuffer:luma offset:0 atIndex:0];
                    [enc setBuffer:jxx offset:0 atIndex:1];
                    [enc setBuffer:jxy offset:0 atIndex:2];
                    [enc setBuffer:jyy offset:0 atIndex:3];
                    [enc setBytes:&p length:sizeof(p) atIndex:4];
                    [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                    if (radius > 0) {
                        dispatch_blur(enc, jxx, tmp, width, height, radius);
                        dispatch_blur(enc, jxy, tmp, width, height, radius);
                        dispatch_blur(enc, jyy, tmp, width, height, radius);
                    }
                    [enc setComputePipelineState:ctx.pipe_angle_coh];
                    [enc setBuffer:jxx offset:0 atIndex:0];
                    [enc setBuffer:jxy offset:0 atIndex:1];
                    [enc setBuffer:jyy offset:0 atIndex:2];
                    [enc setBuffer:angle offset:0 atIndex:3];
                    [enc setBuffer:coh offset:0 atIndex:4];
                    [enc setBytes:&p length:sizeof(p) atIndex:5];
                    [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                    [enc setComputePipelineState:ctx.pipe_mark_cs];
                    [enc setBuffer:angle offset:0 atIndex:0];
                    [enc setBuffer:csb offset:0 atIndex:1];
                    [enc setBytes:&p length:sizeof(p) atIndex:2];
                    [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                    [enc endEncoding];
                    [cb commit];
                    [cb waitUntilCompleted];
                    if (cb.error == nil) {
                        memcpy(out_cs, [csb contents], 2 * n * sizeof(float));
                        rc = 0;
                    } else {
                        fprintf(stderr, "retrofx metal: %s\n", [[cb.error localizedDescription] UTF8String]);
                    }
                }
            }
        }
        [in release]; [luma release]; [tmp release]; [jxx release];
        [jxy release]; [jyy release]; [angle release]; [coh release]; [csb release];
    }
    fx_common_unlock();
    return rc;
}

/* Metal spacengrave_phase: luma -> direct-sum blur at 2*pitch -> G(L).
 * Mirrors spacengrave_phase() in core/dot.c. */
static int metal_spacengrave_phase(const uint8_t *rgb, int width, int height,
                                   int stride, int pitch, int density, float *out)
{
    if (rgb == NULL || width <= 0 || height <= 0 || stride < width * 3 ||
        out == NULL || pitch < 1 || density < 0)
        return -1;
    if (fx_common_lock() != 0)
        return -1;
    int rc = -1;
    if (metal_fx_init_locked() == 0 && ctx.pipe_luma != nil &&
        ctx.pipe_blur_h != nil && ctx.pipe_blur_v != nil && ctx.pipe_phase_map != nil) {
        size_t n = (size_t)width * (size_t)height;
        id<MTLBuffer> in = nil, luma = nil, tmp = nil;
        @autoreleasepool {
            in = fx_new_buf(n * 3);
            luma = fx_new_buf(n * sizeof(float));
            tmp = fx_new_buf(n * sizeof(float));
            if (in && luma && tmp) {
                memcpy([in contents], rgb, n * 3);
                FlowP p; p.w = width; p.h = height; p.stride = stride; p.radius = 0;
                PhaseP pp; pp.w = width; pp.h = height; pp.density = density;
                id<MTLCommandBuffer> cb = [ctx.queue commandBuffer];
                id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
                if (cb != nil && enc != nil) {
                    int npix = width * height, tg = 256;
                    [enc setComputePipelineState:ctx.pipe_luma];
                    [enc setBuffer:in offset:0 atIndex:0];
                    [enc setBuffer:luma offset:0 atIndex:1];
                    [enc setBytes:&p length:sizeof(p) atIndex:2];
                    [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                    dispatch_blur(enc, luma, tmp, width, height, 2 * pitch);
                    [enc setComputePipelineState:ctx.pipe_phase_map];
                    [enc setBuffer:luma offset:0 atIndex:0];
                    [enc setBytes:&pp length:sizeof(pp) atIndex:1];
                    [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                        threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                    [enc endEncoding];
                    [cb commit];
                    [cb waitUntilCompleted];
                    if (cb.error == nil) {
                        memcpy(out, [luma contents], n * sizeof(float));
                        rc = 0;
                    } else {
                        fprintf(stderr, "retrofx metal: %s\n", [[cb.error localizedDescription] UTF8String]);
                    }
                }
            }
        }
        [in release]; [luma release]; [tmp release];
    }
    fx_common_unlock();
    return rc;
}

int metal_dotgate(uint8_t *rgb, int width, int height, int stride,
                  const dotgate_params_t *p, int frame)
{
    if (rgb == NULL || width <= 0 || height <= 0 || stride < width * 3 ||
        p == NULL)
        return -1;
    /* identity guards — mirror dotgate() exactly */
    if (p->size < 1 || p->speed < 0 || p->gate < 1)
        return 0;
    if (frame < 0)
        frame = 0;

    int step = p->size / 2;
    if (step < 2) step = 2;
    int nspr = ((width + step - 1) / step) * ((height + step - 1) / step);

    HoloP mp;
    mp.size = p->size;
    mp.speed = p->speed;
    mp.gate = p->gate;
    /* Subject region — batch 5 Metal histogram, host Otsu. */
    int subj_bright = 0;
    mp.split = metal_portal_split(rgb, width, height, stride, &subj_bright);
    mp.bright = subj_bright;
    mp.w = width;
    mp.h = height;
    mp.stride = stride;
    mp.frame = frame;
    return metal_render(width, height, stride, ctx.pipe_gate,
                        &mp, sizeof(mp), nspr, rgb, rgb,
                        NULL, 0, NULL);
}

int metal_dotportal(uint8_t *rgb, int width, int height, int stride,
                    const dotportal_params_t *p, int frame)
{
    if (rgb == NULL || width <= 0 || height <= 0 || stride < width * 3 ||
        p == NULL)
        return -1;
    /* identity guards — mirror dotportal() exactly */
    if (p->size < 1 || p->fill < 0 || p->gate < 1 ||
        p->halftone < 0 || p->relief < 0 || p->level < 0 ||
        p->color < 0 || p->glow < 0 ||
        p->shape < 0 || p->shape > 3 || p->aspect < 0 ||
        p->layout < 0 || p->layout > 1 ||
        p->depth < 0 || p->depth > 100 || p->split < 0)
        return 0;
    (void)frame; /* reserved: the dot field is time-invariant */

    int step = p->size / 2;
    if (step < 2) step = 2;
    int nspr = ((width + step - 1) / step) * ((height + step - 1) / step);
    if (p->layout == 1) {
        int site = step / 2 > 1 ? step / 2 : 1;
        int cs_ = (site / 2 < width) ? (width - 1 - site / 2) / site + 1 : 0;
        int rs_ = (site / 2 < height) ? (height - 1 - site / 2) / site + 1 : 0;
        nspr = cs_ * rs_;
    }
    /* Layer 2 base count (depth > 0 or split > 0), at size*8/5 — mirror
     * of gather_portal's n2. nspr becomes the total base count. */
    if (p->depth > 0 || p->split > 0) {
        int size2 = p->size * 8 / 5;
        int step2 = size2 / 2;
        if (step2 < 2) step2 = 2;
        int n2;
        if (p->layout == 1) {
            int site2 = step2 / 2 > 1 ? step2 / 2 : 1;
            int cs2 = (site2 / 2 < width) ? (width - 1 - site2 / 2) / site2 + 1 : 0;
            int rs2 = (site2 / 2 < height) ? (height - 1 - site2 / 2) / site2 + 1 : 0;
            n2 = cs2 * rs2;
        } else {
            n2 = ((width + step2 - 1) / step2) * ((height + step2 - 1) / step2);
        }
        nspr += n2;
    }

    PortP mp;
    mp.size = p->size;
    mp.fill = p->fill;
    mp.gate = p->gate;
    mp.halftone = p->halftone;
    mp.relief = p->relief;
    mp.level = p->level;
    mp.color = p->color;
    mp.color2 = p->color2;
    mp.crisp = p->crisp;
    mp.glow = p->glow;
    /* Subject region — batch 5 Metal histogram, host Otsu. */
    int subj_bright = 0;
    mp.split = metal_portal_split(rgb, width, height, stride, &subj_bright);
    mp.bright = subj_bright;
    mp.w = width;
    mp.h = height;
    mp.stride = stride;
    mp.layout = p->layout;
    mp.depth = p->depth;
    mp.splitpx = p->split;
    if (p->shape > 0) {
        int asp = (p->aspect == 0 ? 300 : p->aspect);
        if (asp < 100) asp = 100;
        if (asp > 500) asp = 500;
        MarkP mk;
        mk.w = width;
        mk.h = height;
        mk.n = nspr * 2;
        mk.shape = p->shape;
        mk.asp01 = (float)asp * 0.01f;
        size_t ncs = 2 * (size_t)width * (size_t)height;
        float *cs = (float *)malloc(ncs * sizeof *cs);
        if (cs == NULL)
            return -1;
        if (metal_dot_mark_dir(rgb, width, height, stride, step, cs) != 0) {
            free(cs);
            return -1;
        }
        int rc = metal_render(width, height, stride, ctx.pipe_portal,
                              &mp, sizeof(mp), nspr * 2, rgb, rgb,
                              cs, ncs, &mk);
        free(cs);
        return rc;
    }
    return metal_render(width, height, stride, ctx.pipe_portal,
                        &mp, sizeof(mp), nspr * 2, rgb, rgb,
                        NULL, 0, NULL);
}

/* ---- vid.glitch -------------------------------------------------------- */

/* round-half-away-from-zero — mirrors glitch.c's fx_round. */
static int vg_round(float r)
{
    return (int)(r + (r >= 0.0f ? 0.5f : -0.5f));
}

static int vg_clampi(int v, int lo, int hi)
{
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

/* 1-D value noise — mirrors glitch.c's gl_vnoise (grain fixed at 5,
 * its only call site: the burst gate). */
static float vg_vnoise(uint32_t seed, int frame, uint32_t key)
{
    int i = frame / 5;
    float r = (float)(frame - i * 5) / 5.0f;
    float a = fx_rand01(seed, (uint32_t)i, 0u, key);
    float b = fx_rand01(seed, (uint32_t)i + 1u, 0u, key);
    float s = r * r * (3.0f - 2.0f * r); /* smoothstep */
    return a + (b - a) * s;
}

/* Host mirror of the MSL VGState — same fields, same order (all 4-byte,
 * so the layouts match). */
typedef struct { int y0, hgt, dx; } vg_band_t;
typedef struct { int x0, y0, w, h, mode, ox, oy, sr, sg, sb; } vg_block_t;
typedef struct { int row, mode, dx, fl; } vg_scan_t;
typedef struct {
    int w, h, stride;
    uint32_t seed, t;
    float noise_m;
    int k, dir, levels;
    vg_band_t band[12];
    vg_block_t block[8];
    vg_scan_t scan[40];
    int tear_y0, tear_hgt, tear_dy;
    int fwdx, fwdy;
} VGState;

int metal_vid_glitch(uint8_t *rgb, int width, int height, int stride,
                     const vid_glitch_params_t *p, int frame)
{
    if (rgb == NULL || width <= 0 || height <= 0 || stride < width * 3 ||
        p == NULL)
        return -1;

    /* Per-frame derived state: mirrors vid_glitch() (core/glitch.c)
     * expression-for-expression with the same fx_rand01 (fx_hash.h), same
     * compiler — host side, so the GPU has no float surface beyond the
     * kernel's noise term. Key ints are glitch.c's G_* enum (1..27). */
    int amount = vg_clampi(p->amount, 0, 100);
    if (amount == 0)
        return 0; /* identity: master off */

    int rgbv   = vg_clampi(p->rgb, 0, 100);
    int noise  = vg_clampi(p->noise, 0, 100);
    int bnd    = vg_clampi(p->bands, 0, 100);
    int blk    = vg_clampi(p->blocks, 0, 100);
    int scn    = vg_clampi(p->scan, 0, 100);
    int quant  = vg_clampi(p->quant, 0, 100);
    int vt     = vg_clampi(p->vtear, 0, 100);
    int seedv  = vg_clampi(p->seed, 0, 999);
    uint32_t seed = 0x746736u + (uint32_t)seedv; /* GL_SEED_BASE */

    if (frame < 0)
        frame = 0;
    uint32_t t = (uint32_t)frame;

    /* (1) burst envelope — the whole effect is intermittent. */
    float duty = (float)amount / 100.0f;
    if (!(vg_vnoise(seed, frame, 1u) < duty)) /* G_BURST = 1 */
        return 0; /* clean: outside a burst */

    VGState s;
    memset(&s, 0, sizeof s);
    s.w = width; s.h = height; s.stride = stride;
    s.seed = seed; s.t = t;
    s.noise_m = (float)(noise * 2); /* 50 -> ±100 (v2-max), 100 -> ±200 */

    /* rgb split, per frame. v4: 50 = v2-max (±32 px), 100 = 2×. */
    int k = 0, dir = 1;
    if (rgbv > 0) {
        int kmax = (rgbv * 64) / 100; /* 50 -> 32, 100 -> 64 */
        if (kmax < 1) kmax = 1;
        k = (int)(fx_rand01(seed, t, 0u, 7u) * (float)(kmax + 1)); /* G_RGBK */
        dir = (fx_rand01(seed, t, 0u, 8u) > 0.5f) ? 1 : -1;        /* G_RGBDIR */
    }
    s.k = k;
    s.dir = dir;

    /* horizontal slice tears: random-height slices, max |dx| = bnd px. */
    for (int b = 0; b < 12; b++) {
        s.band[b].y0 = 0; s.band[b].hgt = 0; s.band[b].dx = 0;
        if (bnd == 0 || fx_rand01(seed, t, (uint32_t)b, 2u) >= 0.55f) /* G_BANDON */
            continue;
        int hmax = height < 96 ? height : 96;
        if (hmax < 4) hmax = 4;
        s.band[b].hgt = 4 + (int)(fx_rand01(seed, t, (uint32_t)b, 11u)
                                  * (float)(hmax - 3)); /* G_BANDH, 4..hmax */
        int span = height - s.band[b].hgt;
        if (span < 0) span = 0;
        s.band[b].y0 = (int)(fx_rand01(seed, t, (uint32_t)b, 10u) /* G_BANDY */
                             * (float)(span + 1));
        int bmax = bnd * 2; /* 50 -> ±100 px (v2-max), 100 -> ±200 */
        if (bmax < 2) bmax = 2;
        s.band[b].dx = vg_round((fx_rand01(seed, t, (uint32_t)b, 3u) - 0.5f) /* G_BANDDX */
                                * 2.0f * (float)bmax);
    }

    /* block/tile corruption: tiles up to blk px, mode dup/invert/solid. */
    for (int i = 0; i < 8; i++) {
        s.block[i].w = 0;
        if (blk == 0 || fx_rand01(seed, t, (uint32_t)i, 12u) >= 0.70f) /* G_BLOKON */
            continue;
        int bmax = blk * 2; /* 50 -> 100 px (v2-max), 100 -> 200 */
        if (bmax < 2) bmax = 2;
        int smin = bmax / 2;
        if (smin < 2) smin = 2;
        if (smin > bmax) smin = bmax;
        int w = smin + (int)(fx_rand01(seed, t, (uint32_t)i, 15u) /* G_BLOKW */
                             * (float)(bmax - smin + 1));
        int h = smin + (int)(fx_rand01(seed, t, (uint32_t)i, 16u) /* G_BLOKH */
                             * (float)(bmax - smin + 1));
        if (w > width) w = width;
        if (h > height) h = height;
        s.block[i].x0 = (int)(fx_rand01(seed, t, (uint32_t)i, 13u) /* G_BLOKX */
                              * (float)(width - w + 1));
        s.block[i].y0 = (int)(fx_rand01(seed, t, (uint32_t)i, 14u) /* G_BLOKY */
                              * (float)(height - h + 1));
        s.block[i].w = w;
        s.block[i].h = h;
        s.block[i].mode = (int)(fx_rand01(seed, t, (uint32_t)i, 17u) * 3.0f); /* G_BLOKMD */
        int omax = (blk * 64) / 100; /* 50 -> ±16 (v2-max), 100 -> ±32 */
        if (omax < 2) omax = 2;
        s.block[i].ox = vg_round((fx_rand01(seed, t, (uint32_t)i, 18u) - 0.5f) * (float)omax); /* G_BLOKOX ±omax/2 */
        s.block[i].oy = vg_round((fx_rand01(seed, t, (uint32_t)i, 19u) - 0.5f) * (float)omax); /* G_BLOKOY ±omax/2 */
        s.block[i].sr = (int)(fx_rand01(seed, t, (uint32_t)i, 20u) * 255.0f); /* G_BLOKSR */
        s.block[i].sg = (int)(fx_rand01(seed, t, (uint32_t)i, 21u) * 255.0f); /* G_BLOKSG */
        s.block[i].sb = (int)(fx_rand01(seed, t, (uint32_t)i, 22u) * 255.0f); /* G_BLOKSB */
    }

    /* scanline jitter: thin rows that shift or flicker in brightness. */
    int nscan = scn > 0 ? 1 + (scn * 39) / 100 : 0;
    if (nscan > 40) nscan = 40;
    for (int i = 0; i < 40; i++) {
        s.scan[i].row = -1;
        if (i >= nscan || fx_rand01(seed, t, (uint32_t)i, 23u) >= 0.80f) /* G_SCANON */
            continue;
        s.scan[i].row = (int)(fx_rand01(seed, t, (uint32_t)i, 24u) /* G_SCANROW */
                              * (float)height);
        s.scan[i].mode = (fx_rand01(seed, t, (uint32_t)i, 25u) < 0.60f) ? 0 : 1; /* G_SCANMD */
        int smax = (scn * 48) / 100; /* 50 -> ±12 (v2-max), 100 -> ±24 */
        if (smax < 2) smax = 2;
        s.scan[i].dx = vg_round((fx_rand01(seed, t, (uint32_t)i, 26u) - 0.5f) * (float)smax); /* G_SCANDX ±smax/2 */
        s.scan[i].fl = 100 + vg_round((fx_rand01(seed, t, (uint32_t)i, 27u) - 0.5f) /* G_SCANFL */
                                      * 2.0f * (float)scn); /* 50 -> x0.5..x1.5, 100 -> x0..x2 */
    }

    /* color quantization: stronger quant = fewer output levels. */
    int levels = 0;
    if (quant > 0) {
        if (quant <= 50)
            levels = 31 - (quant - 1) * 24 / 49; /* 1 -> 31, 50 -> 7 (v2-max) */
        else
            levels = 3 + (100 - quant) * 4 / 50; /* 100 -> 3 */
        if (levels < 3) levels = 3;
        if (levels > 31) levels = 31;
    }
    s.levels = levels;

    /* vertical sync tear: one strip, per frame. */
    if (vt > 0 && fx_rand01(seed, t, 0u, 4u) < (float)vt * 0.007f) { /* G_TEARON */
        int tsh = (height * vt) / 300; /* 50 -> h/6 (v2-max), 100 -> h/3 */
        if (tsh < 2) tsh = 2;
        if (tsh > height) tsh = height;
        int span = height - tsh;
        if (span < 0) span = 0;
        s.tear_y0 = (int)(fx_rand01(seed, t, 0u, 5u) * (float)(span + 1)); /* G_TEARY */
        s.tear_hgt = tsh;
        s.tear_dy = vg_round((fx_rand01(seed, t, 0u, 6u) - 0.5f) /* G_TEARDY */
                             * (float)(vt * 4)); /* 50 -> ±100 (v2-max), 100 -> ±200 */
    }

    /* Whole-frame "signal loss" catastrophe — mirrors glitch.c: driven by
     * the strongest element's severity, so 50 = the v2-max look exactly. */
    int sev = rgbv > noise ? rgbv : noise;
    if (bnd > sev) sev = bnd;
    if (blk > sev) sev = blk;
    if (scn > sev) sev = scn;
    if (quant > sev) sev = quant;
    if (vt > sev) sev = vt;
    if (sev >= 80 &&
        fx_rand01(seed, t, 0u, 28u) < (float)(sev - 79) * 0.02f) { /* G_FWON */
        int hz = fx_rand01(seed, t, 0u, 29u) < 0.5f;                /* G_FWMD */
        int span = (sev - 79) * (hz ? width : height) / 100; /* 100 -> 21% */
        int off = vg_round((fx_rand01(seed, t, 0u, 30u) - 0.5f) /* G_FWDX */
                           * 2.0f * (float)span);
        if (hz) s.fwdx = off;
        else    s.fwdy = off;
    }

    return metal_render_vid(ctx.pipe_vid, width, height, stride, rgb, &s, sizeof s);
}

/* ---- dot.spacengrave ---------------------------------------------------- */

/* Structs must match the MSL definitions exactly (SEState/RowTri). */
typedef struct {
    int w, h, stride;
    int pitch, probe;
    float halfw, inv_pitch;
    float wr, wg, wb, lv, bias, grain01, half01, tex01;
    float keep, T, knee;
    int bright, gate_on;
    int pitch2;             /* contour (2.4) */
    float c01, inv_pitch2, halfw2;
} SEState;

int metal_spacengrave(uint8_t *rgb, int width, int height, int stride,
                      const dot_spacengrave_params_t *p, int frame)
{
    if (rgb == NULL || width <= 0 || height <= 0 || stride < width * 3 ||
        p == NULL)
        return -1;
    /* guards — same invalid/size checks as the original
     * dot_spacengrave() definition, so the guards must agree. */
    if (p->fill < 0 || p->halftone < 0 || p->line < 0 ||
        p->level < 0 || p->grain < 0 || p->color < 0 ||
        p->dim < 0 || p->gate < 0 || p->texture < 0 ||
        p->contour < 0 || p->density < 0)
        return 0; /* invalid params: leave the frame untouched */
    if (p->size < 2)
        return 0; /* 0 = off (identity); 1 = sub-pixel pitch, no sensible ink */
    (void)frame; /* reserved: the field is time-invariant */

    int pitch = p->size;
    int probe = pitch / 2;
    if (probe < 1) probe = 1;
    float half = (float)p->fill * 0.005f; /* stroke half-width, /period */
    float inv_pitch = 1.0f / (float)pitch;

    int gate_on = p->gate >= 1;
    int bright = 0;
    float T = 0.0f;
    float knee = 0.0f;
    if (gate_on) {
        int split = metal_portal_split(rgb, width, height, stride, &bright);
        T = (float)split / 256.0f;
        knee = (float)p->gate * 0.01f;
    }

    float r1, g1, b1;
    metal_portal_hue((float)p->color, &r1, &g1, &b1); /* batch 5 host helper */
    const float sat = 0.60f; /* same fixed saturation as portal_ramp */
    float wr = r1 * sat + (1.0f - sat);
    float wg = g1 * sat + (1.0f - sat);
    float wb = b1 * sat + (1.0f - sat);
    float lv = (float)p->level * 0.01f;    /* 0..2 */
    float bias = (float)p->line * 0.01f;   /* 0..1 */
    float grain01 = (float)p->grain * 0.01f; /* 0..1 */
    float half01 = (float)p->halftone * 0.01f; /* 0..1 */
    float keep = 1.0f - (float)p->dim * 0.01f; /* 1 = photo, 0 = black */

    /* second dash layer (2.2) — same per-row expressions as dot_spacengrave() */
    float tex01 = (float)p->texture * 0.01f;
    int pitch2 = pitch / 2;
    if (pitch2 < 2) pitch2 = 2;
    float half2 = half * 0.5f;
    float inv_pitch2 = 1.0f / (float)pitch2;

    SEState s;
    memset(&s, 0, sizeof s);
    s.w = width; s.h = height; s.stride = stride;
    s.pitch = pitch;
    s.probe = probe;
    s.halfw = half;
    s.inv_pitch = inv_pitch;
    s.wr = wr; s.wg = wg; s.wb = wb;
    s.lv = lv; s.bias = bias; s.grain01 = grain01; s.half01 = half01;
    s.tex01 = tex01;
    s.keep = keep; s.T = T; s.knee = knee;
    s.bright = bright;
    s.gate_on = gate_on;
    s.pitch2 = pitch2;
    s.c01 = (float)p->contour * 0.01f; /* 0 = off: kernel uses the table */
    s.inv_pitch2 = inv_pitch2;
    s.halfw2 = half2;

    /* per-row stroke envelope — read only by the contour-0 path (contour
     * > 0 computes per-pixel in the kernel). Mirrors dot_spacengrave()
     * expression-for-expression (same compiler, so the roundings agree). */
    se_row_t *rows = calloc((size_t)height, sizeof(se_row_t));
    if (rows == NULL)
        return -1;
    /* contour > 0: level-set coordinate plane from the batch 5 Metal
     * helper (luma -> direct-sum blur -> G(L)), class D target. */
    float *phase = NULL;
    size_t nphase = 0;
    if (p->contour > 0) {
        nphase = (size_t)width * (size_t)height;
        phase = malloc(nphase * sizeof(float));
        if (phase == NULL ||
            metal_spacengrave_phase(rgb, width, height, stride, pitch, p->density, phase) != 0) {
            free(phase);
            free(rows);
            return -1;
        }
    }
    if (p->contour <= 0) {
        for (int y = 0; y < height; y++) {
            float phase = (float)(y % pitch) * inv_pitch;
            float d = fabsf(phase - 0.25f);
            rows[y].y = y;
            rows[y].tri = (d >= half) ? 0.0f : (1.0f - d / half);
            rows[y].tri2 = 0.0f;
            if (tex01 > 0.0f) {
                float phase2 = (float)(y % pitch2) * inv_pitch2;
                float d2 = fabsf(phase2 - 0.25f);
                rows[y].tri2 = (d2 >= half2) ? 0.0f : (1.0f - d2 / half2);
            }
        }
    }

    int rc = metal_render_se(ctx.pipe_se, width, height, stride, rgb, &s, sizeof s,
                             rows, height, phase, nphase);
    free(phase);
    free(rows);
    return rc;
}
