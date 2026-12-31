// MSL mirror of core/dot.c — keep in lockstep (constants & order).
#include <metal_stdlib>
using namespace metal;
#include <metal_atomic>

constant float FX_PI = 3.14159265f;

uint fx_hash(uint seed, uint frame, uint x, uint y) {
    uint h = seed;
    h ^= x * 0x9E3779B9u;  h = (h << 13) | (h >> 19);  h *= 0x85EBCA6Bu;
    h ^= y * 0xC2B2AE35u;  h = (h << 17) | (h >> 15);  h *= 0x27D4EB2Fu;
    h ^= frame * 0x165667B1u;
    h ^= h >> 15;  h *= 0x2545F491u;  h ^= h >> 13;
    return h;
}
float fx_rand01(uint seed, uint frame, uint x, uint y) {
    return float(fx_hash(seed, frame, x, y) >> 8) * (1.0f / 16777216.0f);
}
float fx_sinf(float x) {
    float k = rint(x * 0.1591549431f);
    float r = x - k * 6.2831853072f;
    float r2 = r * r;
    return r * (1.0f + r2 * (-0.1666666716f + r2 * (0.0083333339f + r2 * (-0.0001984127f + r2 * 0.0000027557f))));
}
/* This GPU's '/' is not always correctly rounded (reciprocal-multiply),
 * and MSL may contract an fma-based refinement differently per call
 * site. Integer-exact correctly-rounded division instead: a 24-bit
 * mantissa quotient with ties-to-even, using only exact integer ops,
 * so the MSL compiler has no rounding freedom. Verified bit-exact vs
 * CPU fdiv over a 200k-input sweep (verify_div2.c). Assumes normal
 * finite x, y (true at all call sites; the '/' fallbacks are
 * unreachable guards). */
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
/* This GPU's sqrt() is not always correctly rounded (probe5: 1 ulp off for
 * some inputs; the CPU's fsqrt is). One Newton pass with an exact fma
 * residual is bit-exact vs CPU (probe5: 0/100k sweep + the failing value).
 * Use for every sqrt in this mirror. */
float crsqrt(float x) {
    if (x <= 0.0f) return 0.0f;
    float r = sqrt(x);
    return r + fx_div(fma(-r, r, x), 2.0f * r);
}
/* The CPU (cc -O2, arm64) contracts a*b + c*d + e*f dots and gx*gx + gy*gy
 * into explicit FMA chains (verified by disassembly of _local_shade).
 * MSL fusion is context-dependent, so the mirror writes the SAME fma
 * chains explicitly — fma() is a primitive op the MSL compiler keeps. */
float luma_at(device const uint8_t *px, int stride, int w, int h, int x, int y) {
    if (x < 0) x = 0;
    if (x >= w) x = w - 1;
    if (y < 0) y = 0;
    if (y >= h) y = h - 1;
    int i = y * stride + x * 3;
    return fx_div(fma(0.114f, float(px[i + 2]), fma(0.299f, float(px[i]), 0.587f * float(px[i + 1]))), 255.0f);
}
float local_shade(device const uint8_t *px, int stride, int w, int h,
                  int sx, int sy, int step, float l0,
                  thread float &shx, thread float &shy, thread float &edge) {
    float le = luma_at(px, stride, w, h, sx + step, sy);
    float lw = luma_at(px, stride, w, h, sx - step, sy);
    float ls = luma_at(px, stride, w, h, sx, sy + step);
    float ln = luma_at(px, stride, w, h, sx, sy - step);
    float gx = le - lw;
    float gy = ls - ln;
    float gmag = crsqrt(fma(gx, gx, gy * gy));
    /* subject gate: wide probe too (mirror CPU local_shade) */
    float le2 = luma_at(px, stride, w, h, sx + 3 * step, sy);
    float lw2 = luma_at(px, stride, w, h, sx - 3 * step, sy);
    float ls2 = luma_at(px, stride, w, h, sx, sy + 3 * step);
    float ln2 = luma_at(px, stride, w, h, sx, sy - 3 * step);
    float gx2 = le2 - lw2;
    float gy2 = ls2 - ln2;
    float gmag2 = crsqrt(fma(gx2, gx2, gy2 * gy2));
    /* Pin the product as an opaque atom: MSL fuses (sum*0.2f)+0.004f into
     * fma(sum,0.2f,0.004f) (empirically: shade 1-2 ulp vs the CPU dylib's
     * separate round(sum*0.2f)+add(0.004f)). fma(t,c,0.0f) is bit-identical
     * to t*c and blocks the fusion (s5 barrier idiom). */
    float lm = fma((l0 + le + lw + ls + ln), 0.2f, 0.0f);
    float shade = fx_div(l0, lm + 0.004f);
    if (shade < 0.55f) shade = 0.55f;
    if (shade > 1.45f) shade = 1.45f;
    float k = min(gmag, 1.0f) * 0.5f;
    if (gmag > 0.001f) { shx = fx_div(gx, gmag) * k; shy = fx_div(gy, gmag) * k; }
    else { shx = 0.0f; shy = 0.0f; }
    edge = (gmag > gmag2) ? gmag : gmag2;
    return shade;
}
struct Sprite { float x, y, r; float cr, cg, cb; float env; float shx, shy; float valid; };
struct HoloP { int size; int speed; int gate; int split; int bright; int w; int h; int stride; int frame; };
struct PortP { int size; int fill; int gate; int halftone; int relief; int level; int color; int color2; int crisp; int glow; int split; int bright; int w; int h; int stride; int layout; int depth; int splitpx; };
struct GridP { int w; int h; int n; };
struct MarkP { int w; int h; int n; int shape; float asp01; };
struct CompP { int npix; };

kernel void clear_acc(device uint *accR [[buffer(0)]],
                      device uint *accG [[buffer(1)]],
                      device uint *accB [[buffer(2)]],
                      constant GridP &p [[buffer(3)]],
                      uint tid [[thread_position_in_grid]])
{
    if (tid >= (uint)p.n) return;
    accR[tid] = 0u; accG[tid] = 0u; accB[tid] = 0u;
}

kernel void gather_gate(device const uint8_t *px [[buffer(0)]],
                       device Sprite *spr [[buffer(1)]],
                       constant HoloP &p [[buffer(2)]],
                       uint tid [[thread_position_in_grid]])
{
    int step = max(p.size / 2, 2);
    int cols = (p.w + step - 1) / step;
    int rows = (p.h + step - 1) / step;
    if (tid >= (uint)(cols * rows)) return;
    int sy = step / 2 + (int)(tid % (uint)rows) * step;
    int sx = step / 2 + (int)(tid / (uint)rows) * step;
    if (sx >= p.w || sy >= p.h) {
        /* The CPU gather loop (sy < height) drops grid points outside the
         * frame; the tid grid's ceil(h/step) can include them when the last
         * row straddles the edge. Mark invalid (raster skips valid < 0.5)
         * instead of reading l0 out of bounds. Mirror the CPU, not the
         * sprdump tid loop. */
        Sprite z; z.x = 0.0f; z.y = 0.0f; z.r = 0.0f;
        z.cr = 0.0f; z.cg = 0.0f; z.cb = 0.0f;
        z.env = 0.0f; z.shx = 0.0f; z.shy = 0.0f; z.valid = 0.0f;
        spr[tid] = z; return;
    }
    int i3 = sy * p.stride + sx * 3;
    /* form B: matches the CPU codegen of the l0 site here (cc -O2: fmul(0.587*G)
     * then fmadd(0.299,R) then fmadd(0.114,B) — see _dotgate/_gate_cell
     * disassembly). luma_at uses the same form B. */
    float luma = fx_div(fma(0.114f, float(px[i3 + 2]), fma(0.299f, float(px[i3]), 0.587f * float(px[i3 + 1]))), 255.0f);
    uint id = (uint)sy * 8192u + (uint)sx;
    float shx, shy, edge;
    float shade = local_shade(px, p.stride, p.w, p.h, sx, sy, step, luma, shx, shy, edge);
    uint ts = (uint)p.frame / 4u;
    float env = shade; /* twinkle flattened to 1.0, envelope floor 1.0 */
    float wob = fma(0.2f, (float)p.speed, 1.0f);
    float dy = fma(fx_sinf(fma(2.0f * FX_PI, fx_rand01(0x5EED1234u, 0u, id, 100u),
                        fx_div(2.0f * FX_PI * (float)p.frame, 60.0f))), wob, 0.0f);
    /* MSL fuses a+b*c across named temporaries (s5, tid=11 y) — pin the
     * products below with fma(t,c,0.0f); the CPU dylib kept them unfused. */
    float dx = fma(fx_rand01(0x5EED1234u, ts, id, 102u) - 0.5f, wob, 0.0f);
    Sprite s;
    s.x = (float)sx + dx;
    s.y = (float)sy + dy;
    s.r = (float)step * 0.8f; /* covers cell corners (no black gaps) */
    /* gate_ramp codegen — binary gate (full at knee, absent below) AND
     * subject region (Otsu minority side, tested at the FINAL center,
     * same as gather_portal; OOB = not subject). */
    float knee = fma((float)p.gate, 0.01f, 0.0f);
    int fcx = (int)s.x;
    int fcy = (int)s.y;
    float T = fma((float)p.split, 1.0f / 256.0f, 0.0f);
    bool subject = (fcx >= 0 && fcy >= 0 && fcx < p.w && fcy < p.h);
    if (subject) {
        int ci3 = fcy * p.stride + fcx * 3;
        float lc = fx_div(fma(0.114f, float(px[ci3 + 2]), fma(0.299f, float(px[ci3]), 0.587f * float(px[ci3 + 1]))), 255.0f);
        subject = p.bright ? (lc > T) : (lc < T);
    }
    float pf = (edge >= knee && subject) ? 1.0f : 0.0f;
    float g  = fma(fma(382.5f, fma(0.65f, luma, 0.35f), 0.0f), pf, 0.0f);
    float pr = fma(g, fma(0.26f, luma, 0.50f), 0.0f);
    float pg = g;
    float pb = fma(g, fma(0.30f, luma, 0.50f), 0.0f);
    s.cr = min(255.0f, pr * shade);
    s.cg = min(255.0f, pg * shade);
    s.cb = min(255.0f, pb * shade);
    s.env = env;
    s.shx = shx;
    s.shy = shy;
    s.valid = 1.0f;
    spr[tid] = s;
}

kernel void gather_portal(device const uint8_t *px [[buffer(0)]],
                          device Sprite *spr [[buffer(1)]],
                          constant PortP &p [[buffer(2)]],
                          device const ushort *bn [[buffer(3)]],
                          uint tid [[thread_position_in_grid]])
{
    int step = max(p.size / 2, 2);
    /* Depth layers (9): layer 1 occupies the old tid ranges (dot, then
     * glow aura); layer 2 uses extra ranges after them, at pitch*1.6.
     * n1/n2 are base (non-glow) counts, so total sprites are 2*(n1+n2). */
    int has2 = (p.depth > 0 || p.splitpx > 0);
    uint n1 = 0, n2 = 0;
    if (p.layout == 1) {
        int site = max(step / 2, 1);
        int cs1 = (site / 2 < p.w) ? (p.w - 1 - site / 2) / site + 1 : 0;
        int rs1 = (site / 2 < p.h) ? (p.h - 1 - site / 2) / site + 1 : 0;
        n1 = (uint)(cs1 * rs1);
        if (has2) {
            int size2 = p.size * 8 / 5;
            int step2 = size2 / 2;
            if (step2 < 2) step2 = 2;
            int site2 = max(step2 / 2, 1);
            int cs2 = (site2 / 2 < p.w) ? (p.w - 1 - site2 / 2) / site2 + 1 : 0;
            int rs2 = (site2 / 2 < p.h) ? (p.h - 1 - site2 / 2) / site2 + 1 : 0;
            n2 = (uint)(cs2 * rs2);
        }
    } else {
        n1 = (uint)(((p.w + step - 1) / step) * ((p.h + step - 1) / step));
        if (has2) {
            int size2 = p.size * 8 / 5;
            int step2 = size2 / 2;
            if (step2 < 2) step2 = 2;
            n2 = (uint)(((p.w + step2 - 1) / step2) * ((p.h + step2 - 1) / step2));
        }
    }
    int layer = 1;
    int glow = 0;
    uint cell = 0;
    if (tid < n1) { cell = tid; }
    else if (tid < 2u * n1) { cell = tid - n1; glow = 1; }
    else if (has2 && tid < 2u * n1 + n2) { layer = 2; cell = tid - 2u * n1; }
    else if (has2 && tid < 2u * n1 + 2u * n2) { layer = 2; cell = tid - 2u * n1 - n2; glow = 1; }
    else return;
    int step_eff = step;
    if (layer == 2) {
        int size2 = p.size * 8 / 5;
        int step2 = size2 / 2;
        if (step2 < 2) step2 = 2;
        step_eff = step2;
    }
    int sx, sy;
    if (p.layout == 1) {
    /* stipple (8b) - mirror of gather_portal_layer: jittered half-step
     * sites, kept by blue-noise rank vs tone. */
    int site = max(step_eff / 2, 1);
    int cols_s = (site / 2 < p.w) ? (p.w - 1 - site / 2) / site + 1 : 0;
    int rows_s = (site / 2 < p.h) ? (p.h - 1 - site / 2) / site + 1 : 0;
    uint ci = cell % (uint)cols_s, cj = cell / (uint)cols_s;
    int qx = site / 2 + (int)ci * site + (int)(fx_rand01(0xB1E5u, 0u, ci, cj) * (float)site) - site / 2;
    int qy = site / 2 + (int)cj * site + (int)(fx_rand01(0xB1E5u, 1u, ci, cj) * (float)site) - site / 2;
    qx = clamp(qx, 0, p.w - 1); qy = clamp(qy, 0, p.h - 1);
    int q3 = qy * p.stride + qx * 3;
    float ql = fx_div(fma(0.114f, float(px[q3 + 2]), fma(0.299f, float(px[q3]), 0.587f * float(px[q3 + 1]))), 255.0f);
    float qh = fma((float)p.halftone, 0.01f, 0.0f);
    float f = fma(qh, ql, 1.0f - qh);
    if (f < 0.05f) f = 0.05f;
    if (f > 1.0f) f = 1.0f;
    if (!((float)bn[(cj & 63u) * 64u + (ci & 63u)] < fma(1024.0f, f, 0.0f))) {
        Sprite z; z.x = 0.0f; z.y = 0.0f; z.r = 0.0f;
        z.cr = 0.0f; z.cg = 0.0f; z.cb = 0.0f;
        z.env = 0.0f; z.shx = 0.0f; z.shy = 0.0f; z.valid = 0.0f;
        spr[tid] = z; return;
    }
    sx = qx; sy = qy;
    } else {
    int cols = (p.w + step_eff - 1) / step_eff;
    int rows = (p.h + step_eff - 1) / step_eff;
    sy = step_eff / 2 + (int)(cell % (uint)rows) * step_eff;
    sx = step_eff / 2 + (int)(cell / (uint)rows) * step_eff;
    if (sx >= p.w || sy >= p.h) {
        /* Same edge guard as gather_gate: the CPU loop drops out-of-frame
         * grid points; mark invalid. */
        Sprite z; z.x = 0.0f; z.y = 0.0f; z.r = 0.0f;
        z.cr = 0.0f; z.cg = 0.0f; z.cb = 0.0f;
        z.env = 0.0f; z.shx = 0.0f; z.shy = 0.0f; z.valid = 0.0f;
        spr[tid] = z; return;
    }
    }
    int i3 = sy * p.stride + sx * 3;
    /* form B: matches the CPU codegen of the l0 site (see gather_gate). */
    float luma = fx_div(fma(0.114f, float(px[i3 + 2]), fma(0.299f, float(px[i3]), 0.587f * float(px[i3 + 1]))), 255.0f);
    float shx, shy, edge;
    float shade = local_shade(px, p.stride, p.w, p.h, sx, sy, step_eff, luma, shx, shy, edge);
    /* halftone: radius factor from the cell's own tone. */
    /* stipple: tone went into the site count — radius stays full. */
    float hs = fma((float)(p.layout == 1 ? 0 : p.halftone), 0.01f, 0.0f);
    float rf = fma(hs, luma, 1.0f - hs);
    if (rf < 0.05f) rf = 0.05f;
    if (rf > 1.0f) rf = 1.0f;
    if (p.crisp > 0) {
    /* crisp (2.3) — mirror of portal_cell: high local contrast shrinks
     * the dot; same edge normalization as the gate idiom. */
    float crisp01 = fma((float)p.crisp, 0.01f, 0.0f);
    float e01 = edge * 4.0f;
    if (e01 > 1.0f) e01 = 1.0f;
    float k = fma(crisp01, e01, 0.0f);
    rf = fma(k, -rf, rf);
    }
    /* separation: radius as a fraction of the grid step. */
    float fill01 = fma((float)p.fill, 0.01f, 0.0f);
    float rbase = fma(fill01, (float)step_eff, 0.0f);
    float r = fma(rbase, rf, 0.0f);
    if (r < 0.01f) r = 0.01f;
    /* relief: displace along the local luma gradient, in px. Layer 2: 
     * relief negated and scaled by depth/100 (integer, as the CPU). */
    int relief_eff = (layer == 2) ? -(p.relief * p.depth) / 100 : p.relief;
    float rel01 = fma((float)relief_eff, 0.01f, 0.0f);
    float relf = fma(rel01, (float)step_eff, 0.0f);
    float knee = fma((float)p.gate, 0.01f, 0.0f);
    float lv = fma((float)p.level, 0.01f, 0.0f);
    Sprite s;
    s.x = fma(shx, relf, (float)sx);
    s.y = fma(shy, relf, (float)sy);
    s.r = r;
    /* portal_ramp codegen — binary gate (full at knee, absent below) AND
     * subject region (Otsu minority side, tested at the FINAL center:
     * relief can push it past the silhouette; OOB = not subject).
     * Hue weights from p.color at fixed sat 0.60 (360 = white sentinel). */
    int fcx = (int)s.x;
    int fcy = (int)s.y;
    float T = fma((float)p.split, 1.0f / 256.0f, 0.0f);
    bool subject = (fcx >= 0 && fcy >= 0 && fcx < p.w && fcy < p.h);
    if (subject) {
        int ci3 = fcy * p.stride + fcx * 3;
        float lc = fx_div(fma(0.114f, float(px[ci3 + 2]), fma(0.299f, float(px[ci3]), 0.587f * float(px[ci3 + 1]))), 255.0f);
        subject = p.bright ? (lc > T) : (lc < T);
    }
    if (p.splitpx > 0)
        s.x += (float)(layer == 1 ? p.splitpx : -p.splitpx); /* after the subject test */
    /* split > 0: each layer is flat in its own hue (no duotone blend). */
    int col1 = (p.splitpx > 0) ? (layer == 1 ? p.color : p.color2) : p.color;
    int col2 = (p.splitpx > 0) ? col1 : p.color2;
    float pf = (edge >= knee && subject) ? 1.0f : 0.0f;
    float g  = fma(fma(382.5f, fma(0.65f, luma, 0.35f), 0.0f), pf, 0.0f);
    float hr, hg, hb;
    if (col1 >= 360) { hr = 1.0f; hg = 1.0f; hb = 1.0f; }
    else {
    float hue = (float)col1;
    if (hue < 0.0f) hue = 0.0f;
    float h6 = fma(hue, 1.0f / 60.0f, 0.0f);
    int hi = (int)h6;
    if (hi > 5) hi = 5;
    float fr = fma(h6, 1.0f, -(float)hi);
    if (hi == 0)      { hr = 1.0f; hg = fr;   hb = 0.0f; }
    else if (hi == 1) { hr = 1.0f; hg = 1.0f; hb = fr; }
    else if (hi == 2) { hr = 0.0f; hg = 1.0f; hb = fr; }
    else if (hi == 3) { hr = 0.0f; hg = fr;   hb = 1.0f; }
    else if (hi == 4) { hr = fr;   hg = 0.0f; hb = 1.0f; }
    else              { hr = 1.0f; hg = 0.0f; hb = fr; }
    }
    float wr = fma(hr, 0.60f, 1.0f - 0.60f);
    float wg = fma(hg, 0.60f, 1.0f - 0.60f);
    float wb = fma(hb, 0.60f, 1.0f - 0.60f);
    if (col2 != col1) {
    /* duotone (2.1) — mirror of portal_ramp's blend: t from shade
     * (local_shade clamps 0.55..1.45): 0 at the shadow end, 1 at the
     * lit end; fma-pinned exactly as the CPU's fmaf form. */
    float hr2, hg2, hb2;
    if (col2 >= 360) { hr2 = 1.0f; hg2 = 1.0f; hb2 = 1.0f; }
    else {
    float hue2 = (float)col2;
    if (hue2 < 0.0f) hue2 = 0.0f;
    float h62 = fma(hue2, 1.0f / 60.0f, 0.0f);
    int hi2 = (int)h62;
    if (hi2 > 5) hi2 = 5;
    float fr2 = fma(h62, 1.0f, -(float)hi2);
    if (hi2 == 0)      { hr2 = 1.0f; hg2 = fr2;  hb2 = 0.0f; }
    else if (hi2 == 1) { hr2 = 1.0f; hg2 = 1.0f; hb2 = fr2; }
    else if (hi2 == 2) { hr2 = 0.0f; hg2 = 1.0f; hb2 = fr2; }
    else if (hi2 == 3) { hr2 = 0.0f; hg2 = fr2;  hb2 = 1.0f; }
    else if (hi2 == 4) { hr2 = fr2;  hg2 = 0.0f; hb2 = 1.0f; }
    else               { hr2 = 1.0f; hg2 = 0.0f; hb2 = fr2; }
    }
    float wr2 = fma(hr2, 0.60f, 1.0f - 0.60f);
    float wg2 = fma(hg2, 0.60f, 1.0f - 0.60f);
    float wb2 = fma(hb2, 0.60f, 1.0f - 0.60f);
    float inv = 1.0f / 0.9f;
    float t = fma(shade, inv, -0.55f * inv);
    if (t < 0.0f) t = 0.0f;
    if (t > 1.0f) t = 1.0f;
    wr = fma(t, wr2 - wr, wr);
    wg = fma(t, wg2 - wg, wg);
    wb = fma(t, wb2 - wb, wb);
    }
    float pr = fma(g, wr, 0.0f);
    float pg = fma(g, wg, 0.0f);
    float pb = fma(g, wb, 0.0f);
    float cr = fma(pr * shade, lv, 0.0f);
    float cg = fma(pg * shade, lv, 0.0f);
    float cb = fma(pb * shade, lv, 0.0f);
    /* Hue-preserving clamp (mirror of the CPU): scale so the brightest
     * channel reaches 255 — a per-channel min() washes the hue to white. */
    float m = max(cr, max(cg, cb));
    if (m > 255.0f) { float sc = fx_div(255.0f, m); cr *= sc; cg *= sc; cb *= sc; }
    if (layer == 2) { cr = fma(cr, 0.6f, 0.0f); cg = fma(cg, 0.6f, 0.0f); cb = fma(cb, 0.6f, 0.0f); }
    s.cr = cr;
    s.cg = cg;
    s.cb = cb;
    s.env = shade;
    s.shx = shx;
    s.shy = shy;
    s.valid = 1.0f;
    if (glow) {
        /* glow layer: scale the same cell's dot into its aura. */
        float gl01 = fma((float)p.glow, 0.01f, 0.0f);
        float rs = fma(gl01, 1.0f, 1.0f);
        float cs = fma(0.25f, gl01, 0.0f);
        s.r = fma(s.r, rs, 0.0f);
        s.cr = fma(s.cr, cs, 0.0f);
        s.cg = fma(s.cg, cs, 0.0f);
        s.cb = fma(s.cb, cs, 0.0f);
    }
    spr[tid] = s;
}

kernel void raster(device const Sprite *spr [[buffer(0)]],
                   device atomic_uint *accR [[buffer(1)]],
                   device atomic_uint *accG [[buffer(2)]],
                   device atomic_uint *accB [[buffer(3)]],
                   constant GridP &p [[buffer(4)]],
                   uint tid [[thread_position_in_grid]])
{
    if (tid >= (uint)p.n) return;
    Sprite s = spr[tid];
    if (s.valid < 0.5f) return;
    int xa = (int)(s.x - s.r) - 1;
    int xb = (int)(s.x + s.r) + 1;
    int ya = (int)(s.y - s.r) - 1;
    int yb = (int)(s.y + s.r) + 1;
    if (xa < 0) xa = 0;
    if (ya < 0) ya = 0;
    if (xb >= p.w) xb = p.w - 1;
    if (yb >= p.h) yb = p.h - 1;
    if (xa > xb || ya > yb) return;
    for (int sy = ya; sy <= yb; sy++) {
        float ey = fx_div((float)sy + 0.5f - s.y, s.r);
        float ey2 = ey * ey;
        for (int sx = xa; sx <= xb; sx++) {
            float ex = fx_div((float)sx + 0.5f - s.x, s.r);
            /* Mirror the CPU codegen (otool _dotgate): d2 = fma(ex,ex,ey2);
            * a = env*((1-d2)*(1+shx*ex+shy*ey)), inner adds as fma; stamp
            * = fma(c,a,0.5) (cc -O2 contracts c*a+0.5f; one rounding). fma()
            * is a MSL primitive the compiler keeps; plain mul/add drifts 1 ulp. */
            float d2 = fma(ex, ex, ey2);
            if (d2 >= 1.0f) continue;
            /* pin the two muls as fma(..,0.0f): this MSL re-associates pure
             * mul chains (a 1-ulp off on `a`; ex/ey/d2/t/u were bit-exact). */
            float a = fma((1.0f - d2), fma(s.shy, ey, fma(s.shx, ex, 1.0f)), 0.0f);
            a = fma(s.env, a, 0.0f);
            if (a < 0.0f) a = 0.0f;
            uint i = (uint)sy * (uint)p.w + (uint)sx;
            float ar = fma(s.cr, a, 0.5f); atomic_fetch_add_explicit(accR + i, (uint)ar, memory_order_relaxed);
            float ag = fma(s.cg, a, 0.5f); atomic_fetch_add_explicit(accG + i, (uint)ag, memory_order_relaxed);
            float ab = fma(s.cb, a, 0.5f); atomic_fetch_add_explicit(accB + i, (uint)ab, memory_order_relaxed);
        }
    }
}

kernel void raster_mark(device const Sprite *spr [[buffer(0)]],
                   device atomic_uint *accR [[buffer(1)]],
                   device atomic_uint *accG [[buffer(2)]],
                   device atomic_uint *accB [[buffer(3)]],
                   constant MarkP &p [[buffer(4)]],
                   device const float *cs [[buffer(5)]],
                   uint tid [[thread_position_in_grid]])
{
    if (tid >= (uint)p.n) return;
    Sprite s = spr[tid];
    if (s.valid < 0.5f) return;
    int ix = (int)s.x;
    int iy = (int)s.y;
    if (ix < 0) ix = 0;
    if (ix >= p.w) ix = p.w - 1;
    if (iy < 0) iy = 0;
    if (iy >= p.h) iy = p.h - 1;
    int ci = iy * p.w + ix;
    float ca = cs[2 * ci];
    float sa = cs[2 * ci + 1];
    float lx, ly;
    if (p.shape == 2) { lx = s.r; ly = s.r; }
    else { lx = fma(s.r, p.asp01, 0.0f); ly = fma(s.r, 0.5f, 0.0f); }
    float ext = max(lx, ly);
    int xa = (int)(s.x - ext) - 1;
    int xb = (int)(s.x + ext) + 1;
    int ya = (int)(s.y - ext) - 1;
    int yb = (int)(s.y + ext) + 1;
    if (xa < 0) xa = 0;
    if (ya < 0) ya = 0;
    if (xb >= p.w) xb = p.w - 1;
    if (yb >= p.h) yb = p.h - 1;
    if (xa > xb || ya > yb) return;
    for (int sy = ya; sy <= yb; sy++) {
        for (int sx = xa; sx <= xb; sx++) {
            float dx = ((float)sx + 0.5f) - s.x;
            float dy = ((float)sy + 0.5f) - s.y;
            float u = fma(dx, ca, fma(dy, sa, 0.0f));
            float v = fma(dy, ca, fma(-dx, sa, 0.0f));
            float m;
            float ex = 0.0f, ey = 0.0f;
            bool have_exey = false;
            if (p.shape == 2) {
                ex = fx_div(dx, s.r);
                ey = fx_div(dy, s.r);
                float d2 = fma(ex, ex, fma(ey, ey, 0.0f));
                if (d2 >= 1.0f || d2 <= 0.36f) continue;
                m = fma(fma(d2 - 0.36f, 1.0f - d2, 0.0f), 9.765625f, 0.0f);
                have_exey = true;
            } else if (p.shape == 1) {
                float eu = fx_div(u, lx);
                float ev = fx_div(v, ly);
                float d2 = fma(eu, eu, fma(ev, ev, 0.0f));
                if (d2 >= 1.0f) continue;
                m = 1.0f - d2;
            } else {
                float eu = fx_div(u, lx);
                float ev = fx_div(v, ly);
                float d2a = fma(eu, eu, fma(ev, ev, 0.0f));
                float mA = (d2a < 1.0f) ? 1.0f - d2a : 0.0f;
                float eu2 = fx_div(v, lx);
                float ev2 = fx_div(u, ly);
                float d2b = fma(eu2, eu2, fma(ev2, ev2, 0.0f));
                float mB = (d2b < 1.0f) ? 1.0f - d2b : 0.0f;
                m = max(mA, mB);
                if (m <= 0.0f) continue;
            }
            if (!have_exey) { ex = fx_div(dx, s.r); ey = fx_div(dy, s.r); }
            float a = fma(m, fma(s.shy, ey, fma(s.shx, ex, 1.0f)), 0.0f);
            a = fma(s.env, a, 0.0f);
            if (a < 0.0f) a = 0.0f;
            uint i = (uint)sy * (uint)p.w + (uint)sx;
            float ar = fma(s.cr, a, 0.5f); atomic_fetch_add_explicit(accR + i, (uint)ar, memory_order_relaxed);
            float ag = fma(s.cg, a, 0.5f); atomic_fetch_add_explicit(accG + i, (uint)ag, memory_order_relaxed);
            float ab = fma(s.cb, a, 0.5f); atomic_fetch_add_explicit(accB + i, (uint)ab, memory_order_relaxed);
        }
    }
}

kernel void compose(device uint8_t *px [[buffer(0)]],
                    device uint *accR [[buffer(1)]],
                    device uint *accG [[buffer(2)]],
                    device uint *accB [[buffer(3)]],
                    constant CompP &p [[buffer(4)]],
                    uint tid [[thread_position_in_grid]])
{
    if (tid >= (uint)p.npix) return;
    /* base removed: out = dot accumulation, 255-clamped */
    int i3 = (int)tid * 3;
    px[i3]     = (uint8_t)min(255u, accR[tid]);
    px[i3 + 1] = (uint8_t)min(255u, accG[tid]);
    px[i3 + 2] = (uint8_t)min(255u, accB[tid]);
}
/* ---- vid.glitch: mirror of core/glitch.c's per-pixel composition. ---- */
/* The per-frame derived state (burst gate, band/block/scan geometry,
 * tear strip, split magnitude) is computed host-side in
 * metal_vid_glitch with the same expressions and fx_rand01 — this kernel
 * is the per-pixel pass only, integer except the noise term. */
struct VGBand { int y0, hgt, dx; };
struct VGBlock { int x0, y0, w, h, mode, ox, oy, sr, sg, sb; };
struct VGScan { int row, mode, dx, fl; };
struct VGState {
    int w, h, stride;
    uint seed, t;
    float noise_m;
    int k, dir, levels;
    VGBand band[12];
    VGBlock block[8];
    VGScan scan[40];
    int tear_y0, tear_hgt, tear_dy;
    int fwdx, fwdy;
};
int vgposter(int v, int levels) {
    int idx = (v * levels + 127) / 255; /* 0..levels */
    return (idx * 255) / levels;
}
kernel void vidglitch(device const uint8_t *src [[buffer(0)]],
                      device uint8_t *dst [[buffer(1)]],
                      constant VGState &p [[buffer(2)]],
                      uint tid [[thread_position_in_grid]])
{
    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;
    int x = (int)(tid % (uint)p.w);
    int y = (int)(tid / (uint)p.w);

    int bxoff = 0;
    for (int b = 0; b < 12; b++)
        if (p.band[b].hgt > 0 && y >= p.band[b].y0 && y < p.band[b].y0 + p.band[b].hgt) { bxoff = p.band[b].dx; break; }
    int sdx = 0, sfl = 0;
    for (int i = 0; i < 40; i++)
        if (p.scan[i].row == y) { if (p.scan[i].mode == 0) sdx = p.scan[i].dx; else sfl = p.scan[i].fl; break; }
    int dy = (p.tear_hgt > 0 && y >= p.tear_y0 && y < p.tear_y0 + p.tear_hgt) ? p.tear_dy : 0;

    int x0 = x + p.fwdx; if (x0 < 0) x0 = 0; if (x0 >= p.w) x0 = p.w - 1;
    int y0 = y + p.fwdy; if (y0 < 0) y0 = 0; if (y0 >= p.h) y0 = p.h - 1;
    int sy = y0 - dy; if (sy < 0) sy = 0; if (sy >= p.h) sy = p.h - 1;
    int sx = x0 + bxoff + sdx; if (sx < 0) sx = 0; if (sx >= p.w) sx = p.w - 1;

    int mode = -1, ox = 0, oy = 0, sr = 0, sg = 0, sb = 0;
    for (int i = 0; i < 8; i++) {
        if (p.block[i].w > 0 && x >= p.block[i].x0 && x < p.block[i].x0 + p.block[i].w &&
            y >= p.block[i].y0 && y < p.block[i].y0 + p.block[i].h) {
            mode = p.block[i].mode; ox = p.block[i].ox; oy = p.block[i].oy;
            sr = p.block[i].sr; sg = p.block[i].sg; sb = p.block[i].sb;
            break;
        }
    }
    if (mode == 0) {
        sx = x0 + ox; if (sx < 0) sx = 0; if (sx >= p.w) sx = p.w - 1;
        sy = y0 + oy; if (sy < 0) sy = 0; if (sy >= p.h) sy = p.h - 1;
    }
    int rx = sx + p.dir * p.k; if (rx < 0) rx = 0; if (rx >= p.w) rx = p.w - 1;
    int bx = sx - p.dir * p.k; if (bx < 0) bx = 0; if (bx >= p.w) bx = p.w - 1;

    int base = sy * p.stride;
    int cr = (int)src[base + rx * 3 + 0];
    int cg = (int)src[base + sx * 3 + 1];
    int cb = (int)src[base + bx * 3 + 2];
    if (sfl > 0) { cr = (cr * sfl) / 100; cg = (cg * sfl) / 100; cb = (cb * sfl) / 100; }
    if (mode == 1) { cr = 255 - cr; cg = 255 - cg; cb = 255 - cb; }
    if (mode == 2) { cr = sr; cg = sg; cb = sb; }
    if (p.levels > 1) { cr = vgposter(cr, p.levels); cg = vgposter(cg, p.levels); cb = vgposter(cb, p.levels); }
    int n = 0;
    if (p.noise_m > 0.0f) {
        uint pid = (uint)y * (uint)p.w + (uint)x;
        /* G_NOISE = 9. The CPU (cc -O2) does three separate roundings —
         * (r-0.5) then *2.0 then *noise_m — plus the fx_round idiom
         * (biased add + truncating cast, never a builtin round).
         * fma(x,y,0.0f) is the exact mul and blocks MSL fusing the chain
         * into one rounding (s5 barrier idiom). */
        float q = fx_rand01(p.seed, p.t, pid, 9u) - 0.5f;
        float q2 = fma(q, 2.0f, 0.0f);
        float q3 = fma(q2, p.noise_m, 0.0f);
        n = (int)(q3 + (q3 >= 0.0f ? 0.5f : -0.5f));
    }
    int dr = cr + n; if (dr < 0) dr = 0; if (dr > 255) dr = 255;
    int dg = cg + n; if (dg < 0) dg = 0; if (dg > 255) dg = 255;
    int db = cb + n; if (db < 0) db = 0; if (db > 255) db = 255;
    int di = y * p.stride + x * 3;
    dst[di]     = (uint8_t)dr;
    dst[di + 1] = (uint8_t)dg;
    dst[di + 2] = (uint8_t)db;
}
/* ---- dot.spacengrave: mirror of core/dot.c's dot_spacengrave(). ---- */
/* Per-row scalars (phase, d, tri) are derived host-side (same expressions,
 * same compiler), and per-pixel reads/writes are independent, so one
 * per-pixel kernel over (w, h) is the whole effect: dimmed pass-through,
 * or dimmed base + additive ink. Reads the src snapshot, writes dst —
 * never read-modify-write one buffer (self-feedback pitfall, dot.c §5.1). */
struct RowTri { int y; float tri; float tri2; };
struct SEState {
    int w, h, stride;
    int pitch, probe;
    float halfw, inv_pitch;
    float wr, wg, wb, lv, bias, grain01, half01, tex01;
    float keep, T, knee;
    int bright, gate_on;
    int pitch2;                       /* contour (2.4) */
    float c01, inv_pitch2, halfw2;
};
kernel void spacengrave(device const uint8_t *src [[buffer(0)]],
                        device uint8_t *dst [[buffer(1)]],
                        constant SEState &p [[buffer(2)]],
                        device const RowTri *rows [[buffer(3)]],
                        device const float *phase [[buffer(4)]],
                        uint tid [[thread_position_in_grid]])
{
    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;
    int x = (int)(tid % (uint)p.w);
    int y = (int)(tid / (uint)p.w);
    int i3 = y * p.stride + x * 3;
    /* dimmed base — the CPU's global dim pass, one rounding per byte.
     * keep = 1.0 is exact, so this reduces to the untouched source */
    float br = (float)src[i3 + 0] * p.keep + 0.5f;
    float bg = (float)src[i3 + 1] * p.keep + 0.5f;
    float bb = (float)src[i3 + 2] * p.keep + 0.5f;
    /* luma + local gradient first: the contour path (2.4) needs shx/shy
     * to tilt the stroke axis, so both branches get them here. Pure reads,
     * independent of the table lookup below. */
    float l0 = luma_at(src, p.stride, p.w, p.h, x, y);
    float shx, shy, edge;
    local_shade(src, p.stride, p.w, p.h, x, y, p.probe, l0, shx, shy, edge);
    float tri, tri2;
    if (p.c01 == 0.0f) {
        tri = rows[y].tri;
        tri2 = rows[y].tri2;
    } else {
        /* contour (step 5) — mirror of core/dot.c: u blends the row toward
         * the host-computed level-set coordinate (phase plane, buffer 4)
         * with one frame-wide weight; phase = t - floor(t), fma-pinned. */
        float fy = (float)y;
        float u = fma(p.c01, phase[(uint)y * (uint)p.w + (uint)x] - fy, fy);
        float t = fma(u, p.inv_pitch, 0.0f);
        float ph = t - floor(t);
        float d = fabs(ph - 0.25f);
        tri = (d >= p.halfw) ? 0.0f : (1.0f - fx_div(d, p.halfw));
        tri2 = 0.0f;
        if (p.tex01 > 0.0f) {
            float t2 = fma(u, p.inv_pitch2, 0.0f);
            float phase2 = t2 - floor(t2);
            float d2 = fabs(phase2 - 0.25f);
            tri2 = (d2 >= p.halfw2) ? 0.0f : (1.0f - fx_div(d2, p.halfw2));
        }
    }
    int ar = 0, ag = 0, ab = 0;
    int br2 = 0, bg2 = 0, bb2 = 0;
    if (tri > 0.0f || tri2 > 0.0f) {
        float e = edge * 4.0f;
        if (e > 1.0f) e = 1.0f; /* 0..1 local contrast */
        int pass = 1;
        if (p.gate_on != 0) {
            /* subject gate: knee + subject side of the Otsu split */
            if (e < p.knee) pass = 0;
            else pass = p.bright != 0 ? (l0 > p.T) : (l0 < p.T);
        }
        if (pass != 0) {
            /* pinned to the CPU's fused order (clang fp-contract=on emits
             * fmadd here); fast-math MSL may otherwise reassociate and round
             * a knife-edge pixel the other way. */
            float cov = fma(p.half01, l0 - 0.5f, fma(-p.grain01, e - 0.5f, p.bias));
            if (cov < 0.0f) cov = 0.0f;
            if (cov > 1.0f) cov = 1.0f;
            /* ordered-look dither, deterministic in (x, y) */
            float t = fx_rand01(0u, 0u, (uint)x, (uint)y);
            if (cov >= t) {
                float ink = fma(fma(fma(255.0f, tri, 0.0f), p.lv, 0.0f), fma(l0, 0.85f, 0.15f), 0.0f);
                ar = (int)fma(ink, p.wr, fma(ink, p.wr, 0.0f) >= 0.0f ? 0.5f : -0.5f);
                ag = (int)fma(ink, p.wg, fma(ink, p.wg, 0.0f) >= 0.0f ? 0.5f : -0.5f);
                ab = (int)fma(ink, p.wb, fma(ink, p.wb, 0.0f) >= 0.0f ? 0.5f : -0.5f);
                if (ar < 0) ar = 0;
                if (ag < 0) ag = 0;
                if (ab < 0) ab = 0;
            }
            /* second layer (2.2) — mirror of dot.c: own dither seed,
             * own baseline coverage (`texture`%), same response model. */
            if (p.tex01 > 0.0f && tri2 > 0.0f) {
            float cov2 = fma(p.half01, l0 - 0.5f, fma(-p.grain01, e - 0.5f, p.tex01));
            if (cov2 < 0.0f) cov2 = 0.0f;
            if (cov2 > 1.0f) cov2 = 1.0f;
            float t2 = fx_rand01(1u, 0u, (uint)x, (uint)y);
            if (cov2 >= t2) {
                float ink2 = fma(fma(fma(255.0f, tri2, 0.0f), p.lv, 0.0f), fma(l0, 0.85f, 0.15f), 0.0f);
                br2 = (int)fma(ink2, p.wr, fma(ink2, p.wr, 0.0f) >= 0.0f ? 0.5f : -0.5f);
                bg2 = (int)fma(ink2, p.wg, fma(ink2, p.wg, 0.0f) >= 0.0f ? 0.5f : -0.5f);
                bb2 = (int)fma(ink2, p.wb, fma(ink2, p.wb, 0.0f) >= 0.0f ? 0.5f : -0.5f);
                if (br2 < 0) br2 = 0;
                if (bg2 < 0) bg2 = 0;
                if (bb2 < 0) bb2 = 0;
            }
            }
        }
    }
    if (ar <= 0 && ag <= 0 && ab <= 0 && br2 <= 0 && bg2 <= 0 && bb2 <= 0) { /* both layers dashed off / off-stroke */
        dst[i3]     = (uint8_t)br;
        dst[i3 + 1] = (uint8_t)bg;
        dst[i3 + 2] = (uint8_t)bb;
        return;
    }
    /* frame already globally dimmed (keep) — add the ink, clip at 255 */
    int v;
    v = (int)br + ar + br2; dst[i3]     = (uint8_t)(v > 255 ? 255 : v);
    v = (int)bg + ag + bg2; dst[i3 + 1] = (uint8_t)(v > 255 ? 255 : v);
    v = (int)bb + ab + bb2; dst[i3 + 2] = (uint8_t)(v > 255 ? 255 : v);
}
/* ---- batch 5 helpers: portal histogram, flow field, phase plane ---- */
struct HistP { int w; int h; int stride; };
struct FlowP { int w; int h; int stride; int radius; };
struct BlurP { int w; int h; int r; };
struct PhaseP { int w; int h; int density; };
int clamp_idx_m(int v, int max) { return (v < 0) ? 0 : ((v > max) ? max : v); }
kernel void hist_split(device const uint8_t *px [[buffer(0)]],
                       device atomic_uint *hist [[buffer(1)]],
                       constant HistP &p [[buffer(2)]],
                       uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;
    int x = (int)(tid % (uint)p.w);
    int y = (int)(tid / (uint)p.w);
    int i = y * p.stride + x * 3;
    float luma = fx_div(fma(0.114f, float(px[i + 2]), fma(0.299f, float(px[i]), 0.587f * float(px[i + 1]))), 255.0f);
    int b = (int)(luma * 256.0f);
    if (b > 255) b = 255;
    atomic_fetch_add_explicit(hist + b, 1u, memory_order_relaxed);
}
kernel void luma_plane(device const uint8_t *px [[buffer(0)]],
                       device float *out [[buffer(1)]],
                       constant FlowP &p [[buffer(2)]],
                       uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;
    int x = (int)(tid % (uint)p.w);
    int y = (int)(tid / (uint)p.w);
    int i = y * p.stride + x * 3;
    out[tid] = fx_div(fma(0.114f, float(px[i + 2]), fma(0.299f, float(px[i]), 0.587f * float(px[i + 1]))), 255.0f);
}
kernel void sobel(device const float *luma [[buffer(0)]],
                  device float *jxx [[buffer(1)]],
                  device float *jxy [[buffer(2)]],
                  device float *jyy [[buffer(3)]],
                  constant FlowP &p [[buffer(4)]],
                  uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;
    int x = (int)(tid % (uint)p.w);
    int y = (int)(tid / (uint)p.w);
    int ym = (y > 0) ? y - 1 : 0;
    int yp = (y + 1 < p.h) ? y + 1 : p.h - 1;
    int xm = (x > 0) ? x - 1 : 0;
    int xp = (x + 1 < p.w) ? x + 1 : p.w - 1;
    float gx = ((luma[ym * p.w + xp] + fma(2.0f, luma[y * p.w + xp], 0.0f)) + luma[yp * p.w + xp])
             - ((luma[ym * p.w + xm] + fma(2.0f, luma[y * p.w + xm], 0.0f)) + luma[yp * p.w + xm]);
    float gy = ((luma[yp * p.w + xm] + fma(2.0f, luma[yp * p.w + x], 0.0f)) + luma[yp * p.w + xp])
             - ((luma[ym * p.w + xm] + fma(2.0f, luma[ym * p.w + x], 0.0f)) + luma[ym * p.w + xp]);
    jxx[tid] = fma(gx, gx, 0.0f);
    jxy[tid] = fma(gx, gy, 0.0f);
    jyy[tid] = fma(gy, gy, 0.0f);
}
/* Direct-sum box blur (class D): float sum over the clamped window,
 * k ascending, same window as core/flow.c box_blur. */
kernel void blur_h(device const float *src [[buffer(0)]],
                   device float *dst [[buffer(1)]],
                   constant BlurP &p [[buffer(2)]],
                   uint row [[thread_position_in_grid]]) {
    if ((int)row >= p.h) return;
    float denom = (float)(2 * p.r + 1);
    for (int x = 0; x < p.w; x++) {
        float sum = 0.0f;
        for (int k = -p.r; k <= p.r; k++)
            sum += src[row * p.w + clamp_idx_m(x + k, p.w - 1)];
        dst[row * p.w + x] = fx_div(sum, denom);
    }
}
kernel void blur_v(device const float *src [[buffer(0)]],
                   device float *dst [[buffer(1)]],
                   constant BlurP &p [[buffer(2)]],
                   uint col [[thread_position_in_grid]]) {
    if ((int)col >= p.w) return;
    float denom = (float)(2 * p.r + 1);
    for (int y = 0; y < p.h; y++) {
        float sum = 0.0f;
        for (int k = -p.r; k <= p.r; k++)
            sum += src[clamp_idx_m(y + k, p.h - 1) * p.w + col];
        dst[y * p.w + col] = fx_div(sum, denom);
    }
}
kernel void angle_coh(device const float *jxx [[buffer(0)]],
                      device const float *jxy [[buffer(1)]],
                      device const float *jyy [[buffer(2)]],
                      device float *angle [[buffer(3)]],
                      device float *coh [[buffer(4)]],
                      constant FlowP &p [[buffer(5)]],
                      uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;
    float trace = jxx[tid] + jyy[tid];
    if (trace < 1e-12f) { angle[tid] = 0.0f; coh[tid] = 0.0f; return; }
    float theta = 0.5f * atan2(fma(2.0f, jxy[tid], 0.0f), jxx[tid] - jyy[tid]);
    float a = theta + fma(3.14159265f, 0.5f, 0.0f);
    a = fmod(a, 3.14159265f);
    if (a < 0.0f) a += 3.14159265f;
    if (a >= 3.14159265f) a = 0.0f;
    angle[tid] = a;
    float diff = jxx[tid] - jyy[tid];
    float num = fma(diff, diff, 0.0f) + fma(fma(4.0f, jxy[tid], 0.0f), jxy[tid], 0.0f);
    float c = fx_div(crsqrt(num), trace);
    if (c < 0.0f) c = 0.0f;
    if (c > 1.0f) c = 1.0f;
    coh[tid] = c;
}
kernel void mark_cs(device const float *angle [[buffer(0)]],
                    device float *cs [[buffer(1)]],
                    constant FlowP &p [[buffer(2)]],
                    uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;
    cs[2 * tid] = cos(angle[tid]);
    cs[2 * tid + 1] = sin(angle[tid]);
}
kernel void phase_map(device float *plane [[buffer(0)]],
                      constant PhaseP &p [[buffer(1)]],
                      uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)((uint)p.w * (uint)p.h)) return;
    float k = fma((float)p.density, 0.02f, 0.0f);
    float a = 1.0f + k;
    float hk = -0.5f * k;
    float scale = 0.25f * (float)p.h;
    float lb = plane[tid];
    float g = fma(fma(hk, lb, a), lb, 0.0f);
    plane[tid] = fma(scale, g, 0.0f);
}
/* ---- dotpipe --look (Metal only, v3 plan): float4 frame buffers ---- */
struct LookP { int w; int h; int stride; int stage; int frame; float p[LOOK_NPARAMS]; int i0; int i1; int i2; int i3; float fx; float fy; float fr; float ox; float oy; };
kernel void look_upload(device const uint8_t *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)(p.w * p.h)) return;
    int i = (int)(tid / (uint)p.w) * p.stride + (int)(tid % (uint)p.w) * 3;
    dst[tid] = float4(float(src[i]), float(src[i + 1]), float(src[i + 2]), 1.0f);
}
kernel void look_download(device const float4 *src [[buffer(0)]], device uint8_t *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)(p.w * p.h)) return;
    float4 c = src[tid];
    int i = (int)(tid / (uint)p.w) * p.stride + (int)(tid % (uint)p.w) * 3;
    dst[i]     = (uint8_t)min(255.0f, max(0.0f, c.x + 0.5f));
    dst[i + 1] = (uint8_t)min(255.0f, max(0.0f, c.y + 0.5f));
    dst[i + 2] = (uint8_t)min(255.0f, max(0.0f, c.z + 0.5f));
}
float4 look_sample(device const float4 *src, int w, int h, float sx, float sy);
float look_relief_brightness(device const float4 *src, int w, int h, float cx, float cy, float r) {
    /* Tent-weighted brightness over +-r (5x5 taps at -r, -r/2, 0, r/2, r):
     * a blurred, not sharp, driver, so a large relief amp does not tear
     * the face along hard edges. */
    float sum = 0.0f;
    for (int dy = -2; dy <= 2; dy++) for (int dx = -2; dx <= 2; dx++) {
        float4 n = look_sample(src, w, h, cx + dx * 0.5f * r, cy + dy * 0.5f * r);
        float lum = (0.299f * n.x + 0.587f * n.y + 0.114f * n.z) / 255.0f;
        sum += (3.0f - fabs((float)dx)) * (3.0f - fabs((float)dy)) * lum;
    }
    return sum / 81.0f;
}
float3 look_sway_rotate(float3 v, float cyaw, float syaw, float cpitch, float spitch) {
    /* Yaw about the vertical axis, then pitch about the horizontal axis.
     * v.z is depth toward the camera, so larger z swings further. */
    float x1 = v.x * cyaw + v.z * syaw;
    float z1 = -v.x * syaw + v.z * cyaw;
    float y1 = v.y * cpitch - z1 * spitch;
    float z2 = v.y * spitch + z1 * cpitch;
    return float3(x1, y1, z2);
}
float2 look_sway_preimage(float dx, float dy, float z, float zoom, float cyaw, float syaw, float cpitch, float spitch) {
    /* Inverse of the rotated projection for assumed depth z: guess the
     * rotated point (dx/s, dy/s, current rotated depth), un-rotate it
     * to the lattice point, and repeat until the scale settles. */
    float px = dx; float py = dy;
    for (int it = 0; it < 8; it++) {
        float3 r = look_sway_rotate(float3(px, py, z), cyaw, syaw, cpitch, spitch);
        float s = zoom / max(zoom - r.z, 1.0f);
        float ty = dy / s; float tz = r.z;
        float y1 = ty * cpitch + tz * spitch;
        float z1 = -ty * spitch + tz * cpitch;
        px = (dx / s) * cyaw - z1 * syaw;
        py = y1;
    }
    return float2(px, py);
}
float look_shimmer_factor(int ci, int cj, int frame, float lum, float a) {
    /* Shimmer (ccball.shimmer): deterministic hash of dot identity (ci,cj) and
     * frame bucket (frame/3: new value every 3 frames, held 3 frames).
     * No screen position, no per-render randomness; strength scales
     * with source brightness, so dark dots barely flicker. */
    uint h = (uint)ci * 374761393u ^ (uint)cj * 668265263u ^ (uint)(frame / 3) * 2246822519u;
    h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;
    float u = (float)(h & 0xFFFFu) / 65535.0f;
    return 1.0f + a * clamp(lum, 0.0f, 1.0f) * (2.0f * u - 1.0f);
}
float4 look_sample(device const float4 *src, int w, int h, float sx, float sy) {
    sx = clamp(sx, 0.0f, (float)(w - 1));
    sy = clamp(sy, 0.0f, (float)(h - 1));
    int x0 = (int)floor(sx); int y0 = (int)floor(sy);
    int x1 = min(x0 + 1, w - 1); int y1 = min(y0 + 1, h - 1);
    float fx = sx - (float)x0; float fy = sy - (float)y0;
    float4 a = src[y0 * w + x0], b = src[y0 * w + x1], c2 = src[y1 * w + x0], d = src[y1 * w + x1];
    return mix(mix(a, b, fx), mix(c2, d, fx), fy);
}
kernel void look_glow_down(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {
    /* 2x2 average of src (p.w x p.h) into dst (p.w/2 x p.h/2), with the
     * threshold applied first (threshold 0..1, in 0..255 domain). */
    int ow = p.w / 2; int oh = p.h / 2;
    if (tid >= (uint)(ow * oh)) return;
    int x = (int)(tid % (uint)ow); int y = (int)(tid / (uint)ow);
    /* Threshold once (i0 == 1, first level only): src = max(c - thr, 0) /
     * (1 - thr). Deeper levels are a plain 2x2 average -- re-applying the
     * threshold would subtract it again and kill mid-bright pixels. */
    float thr = p.p[GL_THRESHOLD] * 255.0f;
    float4 sum = float4(0.0f);
    for (int dy = 0; dy < 2; dy++) for (int dx = 0; dx < 2; dx++) {
        float4 c = src[(y * 2 + dy) * p.w + (x * 2 + dx)];
        if (p.i0 == 1) sum += float4(max(c.x - thr, 0.0f), max(c.y - thr, 0.0f), max(c.z - thr, 0.0f), 0.0f);
        else sum += c;
    }
    dst[tid] = (p.i0 == 1) ? sum * 0.25f / max(1.0f - p.p[GL_THRESHOLD], 0.001f) : sum * 0.25f;
}
kernel void look_box_h(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)(p.w * p.h)) return;
    int x = (int)(tid % (uint)p.w); int y = (int)(tid / (uint)p.w);
    int r = p.i0;
    float4 sum = float4(0.0f);
    for (int k = -r; k <= r; k++) {
        int xx = min(max(x + k, 0), p.w - 1);
        sum += src[y * p.w + xx];
    }
    dst[tid] = sum / float(2 * r + 1);
}
kernel void look_box_v(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)(p.w * p.h)) return;
    int x = (int)(tid % (uint)p.w); int y = (int)(tid / (uint)p.w);
    int r = p.i0;
    float4 sum = float4(0.0f);
    for (int k = -r; k <= r; k++) {
        int yy = min(max(y + k, 0), p.h - 1);
        sum += src[yy * p.w + x];
    }
    dst[tid] = sum / float(2 * r + 1);
}
kernel void look_behind_mask(device const float *mask [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {
    /* behind.mask_lo / behind.mask_hi: cutout mask, before the box blur. */
    if (tid >= (uint)(p.w * p.h)) return;
    float m = clamp((mask[tid] - p.p[BH_MASK_LO]) / (p.p[BH_MASK_HI] - p.p[BH_MASK_LO]), 0.0f, 1.0f);
    dst[tid] = float4(m, m, m, 1.0f);
}
kernel void look_behind_prep(device const float4 *cur [[buffer(0)]], device float4 *nxt [[buffer(1)]], device const float4 *mask [[buffer(2)]], device float4 *glow [[buffer(3)]], constant LookP &p [[buffer(4)]], uint tid [[thread_position_in_grid]]) {
    /* behind.gain: d = min(person * gain, 255); nxt holds d and the blurred
     * mask m; glow holds d * m for the halo blur. */
    if (tid >= (uint)(p.w * p.h)) return;
    float m = mask[tid].x;
    float3 d = min(cur[tid].xyz * p.p[BH_GAIN], float3(255.0f));
    nxt[tid] = float4(d, m);
    glow[tid] = float4(d * m, 0.0f);
}
kernel void look_behind_mix(device const float4 *nxt [[buffer(0)]], device const float4 *glow [[buffer(1)]], device const uint8_t *behind [[buffer(2)]], device float4 *dst [[buffer(3)]], constant LookP &p [[buffer(4)]], uint tid [[thread_position_in_grid]]) {
    /* behind.halo / behind.inside / behind.level: screen the background
     * with the person, plus the halo glow, into cur (w = 1). */
    if (tid >= (uint)(p.w * p.h)) return;
    float m = nxt[tid].w;
    float3 d = nxt[tid].xyz;
    float3 g = min(glow[tid].xyz * p.p[BH_HALO], float3(255.0f)) * mix(float3(1.0f), float3(p.p[BH_INSIDE]), m);
    int i = (int)(tid / (uint)p.w) * p.stride + (int)(tid % (uint)p.w) * 3;
    float3 bg = float3(float(behind[i]), float(behind[i + 1]), float(behind[i + 2]));
    float3 c = mix(min(bg * p.p[BH_LEVEL], float3(255.0f)), d, m);
    float3 out = 255.0f - (255.0f - c) * (255.0f - g) / 255.0f;
    dst[tid] = float4(out, 1.0f);
}
kernel void look_glow_add(device const float4 *orig [[buffer(0)]], device const float4 *glow [[buffer(1)]], device float4 *dst [[buffer(2)]], constant LookP &p [[buffer(3)]], uint tid [[thread_position_in_grid]]) {
    /* orig: p.w x p.h; glow: p.i1 x p.i2 (downsampled). Bilinear upsample
     * + add scaled by glow.intensity, clamped. */
    if (tid >= (uint)(p.w * p.h)) return;
    int x = (int)(tid % (uint)p.w); int y = (int)(tid / (uint)p.w);
    float gx = (p.i1 > 1) ? (float)x * (float)(p.i1 - 1) / (float)(p.w - 1) : 0.0f;
    float gy = (p.i2 > 1) ? (float)y * (float)(p.i2 - 1) / (float)(p.h - 1) : 0.0f;
    int x0 = (int)floor(gx); int y0 = (int)floor(gy);
    int x1 = min(x0 + 1, p.i1 - 1); int y1 = min(y0 + 1, p.i2 - 1);
    float fx = gx - (float)x0; float fy = gy - (float)y0;
    float4 g = mix(mix(glow[y0 * p.i1 + x0], glow[y0 * p.i1 + x1], fx), mix(glow[y1 * p.i1 + x0], glow[y1 * p.i1 + x1], fx), fy);
    /* GL_COLOR_R..GL_COLOR_B = glow colour (0..255), GL_AMOUNT = amount: tint the glow wash */
    if (p.p[GL_AMOUNT] > 0.001f) { float l = max(g.x, max(g.y, g.z)); g = float4(mix(g.x, p.p[GL_COLOR_R] * (l / 255.0f), p.p[GL_AMOUNT]), mix(g.y, p.p[GL_COLOR_G] * (l / 255.0f), p.p[GL_AMOUNT]), mix(g.z, p.p[GL_COLOR_B] * (l / 255.0f), p.p[GL_AMOUNT]), 1.0f); }
    float4 o = orig[tid];
    dst[tid] = float4(min(255.0f, o.x + p.p[GL_INTENSITY] * g.x), min(255.0f, o.y + p.p[GL_INTENSITY] * g.y), min(255.0f, o.z + p.p[GL_INTENSITY] * g.z), 1.0f);
}
kernel void look_diffuse(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], device float4 *err [[buffer(2)]], constant LookP &p [[buffer(3)]]) {
    /* One thread per row (dispatched serially): carry error along x,
     * write the down-error for the next row into err[x]. Palette colours
     * are packed 0xRRGGBB in i0..i3, count in diffuse.count, error_across in diffuse.error_across. */
    int y = p.frame;
    float4 carry = float4(0.0f);
    for (int x = 0; x < p.w; x++) {
        float4 v = src[y * p.w + x] + carry;
        if (y > 0) v += err[x];
        float bestD = 1e18f; float4 best = float4(0.0f);
        int cnt = (int)(p.p[DF_COUNT] + 0.5f); if (cnt < 1) cnt = 1; if (cnt > 4) cnt = 4;
        for (int c = 0; c < cnt; c++) {
            int cv = (c == 0) ? p.i0 : ((c == 1) ? p.i1 : ((c == 2) ? p.i2 : p.i3));
            float4 col = float4((float)((cv >> 16) & 255), (float)((cv >> 8) & 255), (float)(cv & 255), 1.0f);
            float d = (v.x - col.x) * (v.x - col.x) + (v.y - col.y) * (v.y - col.y) + (v.z - col.z) * (v.z - col.z);
            if (d < bestD) { bestD = d; best = col; }
        }
        dst[y * p.w + x] = best;
        float4 e = v - best;
        carry = e * p.p[DF_ERROR_ACROSS];
        err[x] = e * (1.0f - p.p[DF_ERROR_ACROSS]);
    }
}
kernel void look_dashes(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {
    /* One thread per row of cells (tid = row). Carry brightness along
     * the row; a white dash when the total reaches 0.5. No carry between
     * rows, so dashes line up into vertical strings. */
    float scale = (float)p.w / 720.0f;
    int ch = (int)round(p.p[DA_CELL_H] * scale); if (ch < 1) ch = 1;
    int dh = (int)round(p.p[DA_DASH_H] * scale); if (dh < 1) dh = 1; if (dh > ch) dh = ch;
    if (tid >= (uint)((p.h + ch - 1) / ch)) return;
    int y0 = (int)tid * ch;
    int y1 = min(y0 + ch, p.h);
    float cw = max(1.0f, p.p[DA_CELL_W] * scale);
    float wamp = p.p[DA_WAVE_AMP] * scale;
    float wper = p.p[DA_WAVE_PERIOD] * scale; if (wper <= 0.0f) wper = 1.0f;
    float offset = wamp * sin(6.28318530718f * ((float)y0 / wper + p.p[DA_WAVE_SPEED] * (float)p.frame / 30.0f));
    for (int y = y0; y < y1; y++)
        for (int x = 0; x < p.w; x++)
            dst[y * p.w + x] = float4(0.0f, 0.0f, 0.0f, 1.0f);
    float carry = 0.0f;
    float sy = (float)y0 + (float)ch * 0.5f;
    int i0 = (int)floor((-offset - cw) / cw);
    for (int i = i0; (float)i * cw + offset < (float)p.w; i++) {
        float left = (float)i * cw + offset;
        float right = left + cw;
        float4 s = look_sample(src, p.w, p.h, left + cw * 0.5f, sy);
        float lum = (0.299f * s.x + 0.587f * s.y + 0.114f * s.z) / 255.0f;
        float total = lum + carry;
        bool dash = total >= 0.5f;
        carry = (total - (dash ? 1.0f : 0.0f)) * p.p[DA_CARRY];
        if (dash) {
            int x0 = max(0, min(p.w, (int)round(left)));
            int x1 = max(0, min(p.w, (int)round(right)));
            for (int y = y0; y < min(y0 + dh, p.h); y++)
                for (int x = x0; x < x1; x++)
                    dst[y * p.w + x] = float4(255.0f, 255.0f, 255.0f, 1.0f);
        }
    }
}
kernel void look_composite(device const uint8_t *orig [[buffer(0)]], device const float4 *cur [[buffer(1)]], device float4 *dst [[buffer(2)]], constant LookP &p [[buffer(3)]], uint tid [[thread_position_in_grid]]) {
    /* Blend cur (stage input) with the untouched 8-bit frame (orig).
     * opacity 0..1, mode (0 Normal, 1 Add). */
    if (tid >= (uint)(p.w * p.h)) return;
    float a = clamp(p.p[CO_OPACITY], 0.0f, 1.0f);
    float4 o = float4((float)orig[tid * 3], (float)orig[tid * 3 + 1], (float)orig[tid * 3 + 2], 1.0f);
    float4 c = cur[tid];
    if (p.p[CO_MODE] < 0.5f) {
        dst[tid] = mix(o, c, a);
    } else {
        dst[tid] = float4(min(255.0f, o.x + c.x * a), min(255.0f, o.y + c.y * a), min(255.0f, o.z + c.z * a), 1.0f);
    }
}
kernel void look_stage(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)(p.w * p.h)) return;
    int x = (int)(tid % (uint)p.w);
    int y = (int)(tid / (uint)p.w);
    float cx = (float)(p.w - 1) * 0.5f;
    float cy = (float)(p.h - 1) * 0.5f;
    float4 c = src[tid];
    switch (p.stage) {
    case LOOK_STAGE_CURVES: { /* curves: 4 control points in CU_PT0X..CU_PT3Y, monotone cubic Hermite */
        float px[4], py[4];
        px[0] = p.p[CU_PT0X]; py[0] = p.p[CU_PT0Y]; px[1] = p.p[CU_PT1X]; py[1] = p.p[CU_PT1Y];
        px[2] = p.p[CU_PT2X]; py[2] = p.p[CU_PT2Y]; px[3] = p.p[CU_PT3X]; py[3] = p.p[CU_PT3Y];
        float t01 = c.x / 255.0f; /* red channel; other channels follow */
        int seg = 0;
        if (t01 > px[2]) seg = 2; else if (t01 > px[1]) seg = 1;
        float h0 = px[1] - px[0], h1 = px[2] - px[1], h2 = px[3] - px[2];
        float m0, m1, m2, m3;
        float s0 = (h0 > 0.0f) ? (py[1] - py[0]) / h0 : 0.0f;
        float s1 = (h1 > 0.0f) ? (py[2] - py[1]) / h1 : 0.0f;
        float s2 = (h2 > 0.0f) ? (py[3] - py[2]) / h2 : 0.0f;
        m0 = s0;
        m3 = s2;
        m1 = (s0 * s1 > 0.0f) ? 2.0f / (1.0f / s0 + 1.0f / s1) : 0.0f;
        m2 = (s1 * s2 > 0.0f) ? 2.0f / (1.0f / s1 + 1.0f / s2) : 0.0f;
        float out[3];
        for (int ch = 0; ch < 3; ch++) {
            float v = (ch == 0) ? c.x : ((ch == 1) ? c.y : c.z);
            float t = v / 255.0f;
            int sg = (t > px[2]) ? 2 : ((t > px[1]) ? 1 : 0);
            float h = px[sg + 1] - px[sg];
            float u = (h > 0.0f) ? (t - px[sg]) / h : 0.0f;
            float mm = (sg == 0) ? m0 : ((sg == 1) ? m1 : m2);
            float mn = (sg == 0) ? m1 : ((sg == 1) ? m2 : m3);
            float u2 = u*u, u3 = u2*u;
            float val = (2.0f*u3 - 3.0f*u2 + 1.0f) * py[sg] + (u3 - 2.0f*u2 + u) * h * mm
                      + (-2.0f*u3 + 3.0f*u2) * py[sg + 1] + (u3 - u2) * h * mn;
            if (ch == 2 && p.i0 != 0) val += (float)p.i0 * 0.01f * 4.0f * t * (1.0f - t);
            out[ch] = clamp(val, 0.0f, 1.0f) * 255.0f;
        }
        dst[tid] = float4(out[0], out[1], out[2], 1.0f);
        return; }
    case LOOK_STAGE_EXPOSURE: { /* exposure: c' = (c * 2^exposure + offset)^(1/gamma), c in 0..1 */
        if (p.p[EX_GAMMA] == 0.0f) { dst[tid] = c; return; } 
        float e = pow(2.0f, p.p[EX_EXPOSURE]);
        float inv = 1.0f / p.p[EX_GAMMA];
        dst[tid] = float4(clamp(pow(clamp(c.x / 255.0f * e + p.p[EX_OFFSET], 0.0f, 1e9), inv), 0.0f, 1.0f) * 255.0f,
                          clamp(pow(clamp(c.y / 255.0f * e + p.p[EX_OFFSET], 0.0f, 1e9), inv), 0.0f, 1.0f) * 255.0f,
                          clamp(pow(clamp(c.z / 255.0f * e + p.p[EX_OFFSET], 0.0f, 1e9), inv), 0.0f, 1.0f) * 255.0f, 1.0f);
        return; }
    case LOOK_STAGE_TRANSFORM: { /* transform: scale about centre, bilinear */
        float sc = p.p[TF_SCALE] / 100.0f;
        if (sc == 0.0f) { dst[tid] = c; return; }
        float sx = cx + ((float)x - cx) / sc;
        float sy = cy + ((float)y - cy) / sc;
        dst[tid] = look_sample(src, p.w, p.h, sx, sy);
        return; }
    case LOOK_STAGE_CCBALL: { /* ccball: balls on a pitch_px grid, colour from cell centre.
               * pitch_px, size %, shading -100..0, displace,
               * property (0 bright,1 sat,2 R,3 G,4 B), scatter px @1920,
               * coloring (0 Crisp, 1 Medium), key_lo, key_hi (0,0 = off).
               * Nearest (largest z) wins.
               * Displacement is radial about the centre, so a ball covering
               * this pixel has its un-displaced centre on the c->p ray; walk
               * that segment (plus a 3x3 around the pixel's own cell). */
        float pitch = max(p.p[CC_PITCH_PX], 1.0f);
        /* rows (ccball.rows): row pitch = ratio x column pitch; 0 = off, square lattice. The bend comes from the depth projection below (displace / relief / sway), not from any screen-space warp. */
        float rowPitch = pitch * ((p.p[CC_ROWS] > 0.0f) ? p.p[CC_ROWS] : 1.0f);
        float rad = pitch * p.p[CC_SIZE] / 200.0f;
        if (rad <= 0.0f) { dst[tid] = float4(0.0f, 0.0f, 0.0f, 1.0f); return; }
        float shad = p.p[CC_SHADING] / 100.0f;
        float zoom = 2666.7f * (float)p.w / 1920.0f;
        float scatter = p.p[CC_SCATTER] * (float)p.w / 1920.0f;
        bool crisp = p.p[CC_COLORING] < 0.5f;
        bool keyOn = p.p[CC_KEY_HI] > p.p[CC_KEY_LO];
        float bestZ = -1e9f;
        float4 best = float4(0.0f, 0.0f, 0.0f, 1.0f);
        float dispA = fabs(p.p[CC_DISPLACE]);
        float tlo = zoom / (zoom + dispA);
        float thi = zoom / max(zoom - dispA, 1.0f);
        float q0x = cx + ((float)x - cx) * tlo;
        float q0y = cy + ((float)y - cy) * tlo;
        float q1x = cx + ((float)x - cx) * thi;
        float q1y = cy + ((float)y - cy) * thi;
        /* widen segment by rad + scatter along the ray */
        float dxr = (float)x - cx, dyr = (float)y - cy;
        float seg0 = sqrt(dxr * dxr + dyr * dyr);
        float ux = (seg0 > 1e-6f) ? dxr / seg0 : 1.0f;
        float uy = (seg0 > 1e-6f) ? dyr / seg0 : 0.0f;
        float widen = rad + scatter;
        q0x -= ux * widen; q0y -= uy * widen;
        q1x += ux * widen; q1y += uy * widen;
        float sxd = q1x - q0x, syd = q1y - q0y;
        float seg = sqrt(sxd * sxd + syd * syd);
        float step = max(min(pitch, rowPitch) * 0.5f, 1.0f);
        int nsteps = (int)ceil(seg / step) + 1;
        if (nsteps > 512) nsteps = 512;
        int lastCi = -1000000, lastCj = -1000000;
        for (int s = 0; s <= nsteps; s++) {
            float u = (nsteps > 0) ? (float)s / (float)nsteps : 0.0f;
            int ci = (int)floor((q0x + (q1x - q0x) * u) / pitch);
            int cj = (int)floor((q0y + (q1y - q0y) * u) / rowPitch);
            if (ci == lastCi && cj == lastCj) continue;
            lastCi = ci; lastCj = cj;
            if (ci < 0 || cj < 0) continue;
            float px = ((float)ci + 0.5f) * pitch;
            float py = ((float)cj + 0.5f) * rowPitch;
            int sx = clamp((int)floor(px + 0.5f), 0, p.w - 1);
            int sy = clamp((int)floor(py + 0.5f), 0, p.h - 1);
            float4 col = src[sy * p.w + sx];
            float mx = max(col.x, max(col.y, col.z));
            float mn = min(col.x, min(col.y, col.z));
            float prop = (p.p[CC_PROPERTY] < 0.5f) ? (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f
                     : (p.p[CC_PROPERTY] < 1.5f) ? ((mx > 0.0f) ? (mx - mn) / mx : 0.0f)
                     : (p.p[CC_PROPERTY] < 2.5f) ? col.x / 255.0f
                     : (p.p[CC_PROPERTY] < 3.5f) ? col.y / 255.0f : col.z / 255.0f;
            float z = p.p[CC_DISPLACE] * clamp(prop, 0.0f, 1.0f);
            float f = zoom / max(zoom - z, 1.0f);
                float qx = cx + (px - cx) * f;
                float qy = cy + (py - cy) * f;
            if (scatter != 0.0f) {
                uint h = (uint)ci * 374761393u + (uint)cj * 668265263u + 2246822519u;
                h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;
                qx += ((float)(h & 0xFFFFu) / 32767.0f - 1.0f) * scatter;
                qy += ((float)((h >> 16) & 0xFFFFu) / 32767.0f - 1.0f) * scatter;
            }
            float ddx = (float)x - qx, ddy = (float)y - qy;
            float r = sqrt(ddx * ddx + ddy * ddy) / rad;
            float alpha = crisp ? 1.0f : clamp((1.0f - r) / 0.35f, 0.0f, 1.0f);
            if (!crisp) alpha = alpha * alpha * (3.0f - 2.0f * alpha);
            if (r > 1.0f || alpha <= 0.0f) continue;
            float shade = 1.0f + shad * (1.0f - sqrt(max(1.0f - r * r, 0.0f)));
            /* key: brightness below key_lo goes black, above key_hi is kept,
             * smoothstep between; applied to the cell-centre colour
             * before the dot is written. */
            /* shimmer (ccball.shimmer): per-dot brightness flicker, hash of (ci, cj) +
             * frame/3 bucket, scaled by source brightness. 0 = off. */
            if (p.p[CC_SHIMMER] > 0.0f) {
                float slum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;
                col *= look_shimmer_factor(ci, cj, p.frame, slum, p.p[CC_SHIMMER]);
            }
            if (keyOn) {
                float lum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;
                float kt = clamp((lum - p.p[CC_KEY_LO]) / (p.p[CC_KEY_HI] - p.p[CC_KEY_LO]), 0.0f, 1.0f);
                col *= kt * kt * (3.0f - 2.0f * kt);
            }
            if (z > bestZ + 1e-6f) { bestZ = z; best = col * (shade * alpha); }
        }
        dst[tid] = best;
        return; }
    case LOOK_STAGE_TINT: { /* tint: mix(black_to, white_to, luma), blended by amount */
        float lum = (0.299f * c.x + 0.587f * c.y + 0.114f * c.z) / 255.0f;
        float a = p.p[TI_AMOUNT];
        dst[tid] = float4(c.x * (1.0f - a) + (p.p[TI_BLACK_R] + (p.p[TI_WHITE_R] - p.p[TI_BLACK_R]) * lum) * a,
                          c.y * (1.0f - a) + (p.p[TI_BLACK_G] + (p.p[TI_WHITE_G] - p.p[TI_BLACK_G]) * lum) * a,
                          c.z * (1.0f - a) + (p.p[TI_BLACK_B] + (p.p[TI_WHITE_B] - p.p[TI_BLACK_B]) * lum) * a, 1.0f);
        return; }
    case LOOK_STAGE_EDGES: { /* edges: Sobel magnitude on luma, inverted (bright lines on black) */
        float amt = clamp(p.p[ED_AMOUNT], 0.0f, 1.0f);
        float gx = 0.0f, gy = 0.0f;
        for (int dy = -1; dy <= 1; dy++) for (int dx = -1; dx <= 1; dx++) {
            int xx = clamp(x + dx, 0, p.w - 1); int yy = clamp(y + dy, 0, p.h - 1);
            float4 n = src[yy * p.w + xx];
            float v = (0.299f * n.x + 0.587f * n.y + 0.114f * n.z) / 255.0f;
            float kx = (dx == -1) ? -1.0f : ((dx == 1) ? 1.0f : 0.0f);
            float ky = (dy == -1) ? -1.0f : ((dy == 1) ? 1.0f : 0.0f);
            float wgt = (dx != 0 && dy != 0) ? 1.4142f : 1.0f;
            gx += kx * wgt * v; gy += ky * wgt * v;
        }
        float e = clamp(sqrt(gx * gx + gy * gy) * 0.5f, 0.0f, 1.0f) * 255.0f;
        dst[tid] = float4(c.x * (1.0f - amt) + e * amt, c.y * (1.0f - amt) + e * amt, c.z * (1.0f - amt) + e * amt, 1.0f);
        return; }
    case LOOK_STAGE_QCA: { /* qca: R at c+(p-c)/scale, B at c+(p-c)*scale, G untouched */
        float sc = p.p[QC_SCALE] / 100.0f;
        if (sc == 0.0f) { dst[tid] = c; return; }
        float4 rcol = look_sample(src, p.w, p.h, cx + ((float)x - cx) / sc, cy + ((float)y - cy) / sc);
        float4 bcol = look_sample(src, p.w, p.h, cx + ((float)x - cx) * sc, cy + ((float)y - cy) * sc);
        dst[tid] = float4(rcol.x, c.y, bcol.z, 1.0f);
        return; }
    case LOOK_STAGE_RADIALBLUR: { /* radialblur: Zoom, N taps along p -> centre. amount, taps */
        if (p.p[RB_AMOUNT] <= 0.0f) { dst[tid] = c; return; }
        int taps = (int)(p.p[RB_TAPS] + 0.5f); if (taps < 1) taps = 1; if (taps > 32) taps = 32;
        float length = p.p[RB_AMOUNT] * 2.0f * (float)p.w / 1920.0f;
        float dx = (float)x - cx, dy = (float)y - cy;
        float dist = sqrt(dx * dx + dy * dy);
        if (dist < 0.5f) { dst[tid] = c; return; }
        float4 sum = float4(0.0f);
        for (int i = 0; i < taps; i++) {
            float r = dist - (float)(i + 1) / (float)(taps + 1) * length;
            if (r < 0.0f) r = 0.0f;
            sum += look_sample(src, p.w, p.h, cx + dx / dist * r, cy + dy / dist * r);
        }
        dst[tid] = sum / (float)taps;
        return; }
    case LOOK_STAGE_HUESHIFT: { /* hueshift: rotate hue by angle degrees (HSV) */
        if (p.p[HU_ANGLE] == 0.0f) { dst[tid] = c; return; }
        float r = c.x / 255.0f, g = c.y / 255.0f, b = c.z / 255.0f;
        float mx = max(r, max(g, b)), mn = min(r, min(g, b)), d = mx - mn;
        if (d <= 0.0f) { dst[tid] = c; return; }
        float h;
        if (mx == r) h = fmod((g - b) / d, 6.0f);
        else if (mx == g) h = (b - r) / d + 2.0f;
        else h = (r - g) / d + 4.0f;
        h = fmod(h / 6.0f + p.p[HU_ANGLE] / 360.0f, 1.0f); if (h < 0.0f) h += 1.0f;
        h *= 6.0f;
        float x = mx * (1.0f - d * (1.0f - fabs(fmod(h, 2.0f) - 1.0f)));
        float3 rgb;
        if (h < 1.0f) rgb = float3(mx, x, mn);
        else if (h < 2.0f) rgb = float3(x, mx, mn);
        else if (h < 3.0f) rgb = float3(mn, mx, x);
        else if (h < 4.0f) rgb = float3(mn, x, mx);
        else if (h < 5.0f) rgb = float3(x, mn, mx);
        else rgb = float3(mx, mn, x);
        dst[tid] = float4(rgb.x * 255.0f, rgb.y * 255.0f, rgb.z * 255.0f, 1.0f);
        return; }
    case LOOK_STAGE_BANDS: { /* bands: bright horizontal bands. period @1920, width frac, speed px/frame, gain, mode (0 add, 1 multiply), slant (x shear) */
        float period = max(p.p[BA_PERIOD] * (float)p.w / 1920.0f, 1.0f);
        if (p.p[BA_GAIN] == 0.0f) { dst[tid] = c; return; }
        float phase = ((float)y - p.p[BA_SPEED] * (float)p.frame + p.p[BA_SLANT] * (float)x) / period;
        /* warp the phase with low-frequency noise so bands wobble */
        float wx = (float)x * 0.008f, wy = (float)y * 0.012f;
        float wix = floor(wx), wiy = floor(wy);
        float wfx = wx - wix, wfy = wy - wiy;
        float wsx = wfx * wfx * (3.0f - 2.0f * wfx), wsy = wfy * wfy * (3.0f - 2.0f * wfy);
        float wh00 = fract(sin(wix * 26.651f + wiy * 11.13f) * 24634.6345f);
        float wh10 = fract(sin((wix + 1.0f) * 26.651f + wiy * 11.13f) * 24634.6345f);
        float wh01 = fract(sin(wix * 26.651f + (wiy + 1.0f) * 11.13f) * 24634.6345f);
        float wh11 = fract(sin((wix + 1.0f) * 26.651f + (wiy + 1.0f) * 11.13f) * 24634.6345f);
        phase += (mix(mix(wh00, wh10, wsx), mix(wh01, wh11, wsx), wsy) - 0.5f) * 2.5f;
        /* second, finer warp octave to scramble the remaining regularity */
        float hx = (float)x * 0.04f, hy = (float)y * 0.06f;
        float hix = floor(hx), hiy = floor(hy);
        float hfx = hx - hix, hfy = hy - hiy;
        float hsx = hfx * hfx * (3.0f - 2.0f * hfx), hsy = hfy * hfy * (3.0f - 2.0f * hfy);
        float hh00 = fract(sin(hix * 17.317f + hiy * 29.77f) * 35178.123f);
        float hh10 = fract(sin((hix + 1.0f) * 17.317f + hiy * 29.77f) * 35178.123f);
        float hh01 = fract(sin(hix * 17.317f + (hiy + 1.0f) * 29.77f) * 35178.123f);
        float hh11 = fract(sin((hix + 1.0f) * 17.317f + (hiy + 1.0f) * 29.77f) * 35178.123f);
        phase += (mix(mix(hh00, hh10, hsx), mix(hh01, hh11, hsx), hsy) - 0.5f) * 0.6f;
        float frac = phase - floor(phase);
        float dd = min(frac, 1.0f - frac);
        float half_w = clamp(p.p[BA_WIDTH], 0.0f, 1.0f) * 0.5f;
        float band = clamp(1.0f - dd / max(half_w, 1e-6f), 0.0f, 1.0f);
        band = band * band * (3.0f - 2.0f * band);
        /* break the regular striping with smooth 2D value noise */
        float nx = (float)x * 0.02f, ny = (float)y * 0.03f;
        float ix = floor(nx), iy = floor(ny);
        float fx = nx - ix, fy = ny - iy;
        float sx = fx * fx * (3.0f - 2.0f * fx), sy = fy * fy * (3.0f - 2.0f * fy);
        float h00 = fract(sin(ix * 12.9898f + iy * 78.233f) * 43758.5453f);
        float h10 = fract(sin((ix + 1.0f) * 12.9898f + iy * 78.233f) * 43758.5453f);
        float h01 = fract(sin(ix * 12.9898f + (iy + 1.0f) * 78.233f) * 43758.5453f);
        float h11 = fract(sin((ix + 1.0f) * 12.9898f + (iy + 1.0f) * 78.233f) * 43758.5453f);
        float nz = mix(mix(h00, h10, sx), mix(h01, h11, sx), sy);
        band *= 0.35f + 0.65f * nz;
        if (p.p[BA_MODE] < 0.5f)
            dst[tid] = float4(min(255.0f, c.x + p.p[BA_GAIN] * band * 255.0f), min(255.0f, c.y + p.p[BA_GAIN] * band * 255.0f), min(255.0f, c.z + p.p[BA_GAIN] * band * 255.0f), 1.0f);
        else
            dst[tid] = c * (1.0f + p.p[BA_GAIN] * band);
        return; }
    case LOOK_STAGE_GRADMAP: { /* gradmap: 5 colour stops by luma, GM_STOPS..GM_STOPS + 14 RGB stops at 0,.25,.5,.75,1; GM_AMOUNT amount */
        float lum = (0.299f * c.x + 0.587f * c.y + 0.114f * c.z) / 255.0f;
        float stops[15];
        stops[0] = p.p[GM_STOPS + 0]; stops[1] = p.p[GM_STOPS + 1]; stops[2] = p.p[GM_STOPS + 2]; stops[3] = p.p[GM_STOPS + 3]; stops[4] = p.p[GM_STOPS + 4];
        stops[5] = p.p[GM_STOPS + 5]; stops[6] = p.p[GM_STOPS + 6]; stops[7] = p.p[GM_STOPS + 7]; stops[8] = p.p[GM_STOPS + 8]; stops[9] = p.p[GM_STOPS + 9];
        stops[10] = p.p[GM_STOPS + 10]; stops[11] = p.p[GM_STOPS + 11]; stops[12] = p.p[GM_STOPS + 12]; stops[13] = p.p[GM_STOPS + 13]; stops[14] = p.p[GM_STOPS + 14];
        int seg = (lum >= 0.75f) ? 3 : ((lum >= 0.5f) ? 2 : ((lum >= 0.25f) ? 1 : 0));
        float u = clamp((lum - 0.25f * (float)seg) / 0.25f, 0.0f, 1.0f);
        float a = clamp(p.p[GM_AMOUNT], 0.0f, 1.0f);
        dst[tid] = float4(c.x * (1.0f - a) + mix(stops[seg * 3], stops[seg * 3 + 3], u) * a,
                          c.y * (1.0f - a) + mix(stops[seg * 3 + 1], stops[seg * 3 + 4], u) * a,
                          c.z * (1.0f - a) + mix(stops[seg * 3 + 2], stops[seg * 3 + 5], u) * a, 1.0f);
        return; }
    case LOOK_STAGE_PULSE: { /* pulse: periodic/posterized exposure+glow lift. period s, depth, posterize steps (0 smooth), lift */
        if (p.p[PU_DEPTH] == 0.0f && p.p[PU_LIFT] == 0.0f) { dst[tid] = c; return; }
        float ph = ((float)p.frame / 30.0f) / max(p.p[PU_PERIOD], 0.05f);
        if (p.p[PU_POSTERIZE] > 0.5f) { int st = (int)(ph * p.p[PU_POSTERIZE]); ph = (float)st / p.p[PU_POSTERIZE] + 0.5f / p.p[PU_POSTERIZE]; }
        float wv = sin(6.2831853f * ph);
        float f = 1.0f + p.p[PU_DEPTH] * wv + p.p[PU_LIFT];
        dst[tid] = float4(min(255.0f, c.x * f), min(255.0f, c.y * f), min(255.0f, c.z * f), 1.0f);
        return; }
    case LOOK_STAGE_ROWTEAR: { /* rowtear: horizontal row offsets in posterized bursts. amount px @1920, duty, bursts/s, band px @1920 */
        if (p.p[RT_AMOUNT] == 0.0f) { dst[tid] = c; return; }
        int blk = (int)floor((float)p.frame * max(p.p[RT_BURSTS], 0.1f) / 30.0f);
        uint bh = (uint)blk * 2654435761u + 2246822519u; bh ^= bh >> 13; bh *= 1274126177u; bh ^= bh >> 16;
        if ((float)(bh & 0xFFFFu) / 65535.0f > clamp(p.p[RT_DUTY], 0.0f, 1.0f)) { dst[tid] = c; return; }
        float band = max(p.p[RT_BAND] * (float)p.w / 1920.0f, 1.0f);
        int bi = (int)floor((float)y / band);
        uint h = (uint)bi * 374761393u + (uint)blk * 668265263u + 97u; h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;
        float off = ((float)(h & 0xFFFFu) / 32767.0f - 1.0f) * p.p[RT_AMOUNT] * (float)p.w / 1920.0f;
        dst[tid] = look_sample(src, p.w, p.h, (float)x - off, (float)y);
        return; }
    case LOOK_STAGE_RGBDOTS: { /* rgbdots: per-channel split + random per-dot colour. split px @1920, pitch px, strength 0..1 */
        if (p.p[RD_SPLIT] == 0.0f && p.p[RD_STRENGTH] == 0.0f) { dst[tid] = c; return; }
        float split = p.p[RD_SPLIT] * (float)p.w / 1920.0f;
        float4 rc = look_sample(src, p.w, p.h, (float)x - split, (float)y);
        float4 bc = look_sample(src, p.w, p.h, (float)x + split, (float)y);
        float pitch = max(p.p[RD_PITCH], 1.0f);
        uint h = (uint)floor((float)x / pitch) * 374761393u + (uint)floor((float)y / pitch) * 668265263u + 7919u;
        h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;
        float mr = 1.0f + (((float)(h & 0xFFu) / 127.5f - 1.0f)) * p.p[RD_STRENGTH];
        float mg = 1.0f + (((float)((h >> 8) & 0xFFu) / 127.5f - 1.0f)) * p.p[RD_STRENGTH];
        float mb = 1.0f + (((float)((h >> 16) & 0xFFu) / 127.5f - 1.0f)) * p.p[RD_STRENGTH];
        dst[tid] = float4(min(255.0f, rc.x * mr), min(255.0f, c.y * mg), min(255.0f, bc.z * mb), 1.0f);
        return; }
    case LOOK_STAGE_SCAN: { /* scan: sweeping line / depth slice. speed cycles/s, thickness px @1920, intensity, mode (0 horiz, 1 vert, 2 depth), luma band half-width */
        if (p.p[SC_INTENSITY] == 0.0f) { dst[tid] = c; return; }
        float pos = fract((float)p.frame / 30.0f * max(p.p[SC_SPEED], 0.01f));
        float thick = max(p.p[SC_THICKNESS] * (float)p.w / 1920.0f, 1.0f);
        float d = 1e9f;
        if (p.p[SC_MODE] < 0.5f) d = fabs((float)y - pos * (float)(p.h - 1));
        else if (p.p[SC_MODE] < 1.5f) d = fabs((float)x - pos * (float)(p.w - 1));
        else { float lum = (0.299f * c.x + 0.587f * c.y + 0.114f * c.z) / 255.0f; d = fabs(lum - pos) / max(p.p[SC_WIDTH], 0.01f) * thick; }
        float w = clamp(1.0f - d / thick, 0.0f, 1.0f);
        dst[tid] = float4(min(255.0f, c.x + p.p[SC_INTENSITY] * w * 255.0f), min(255.0f, c.y + p.p[SC_INTENSITY] * w * 255.0f), min(255.0f, c.z + p.p[SC_INTENSITY] * w * 255.0f), 1.0f);
        return; }
    case LOOK_STAGE_SPARKLE: { /* sparkle: random per-dot flashes. pitch px, probability, gain (multiply) */
        if (p.p[SP_PROB] <= 0.0f) { dst[tid] = c; return; }
        float pitch = max(p.p[SP_PITCH], 1.0f);
        uint h = (uint)floor((float)x / pitch) * 374761393u + (uint)floor((float)y / pitch) * 668265263u + (uint)(p.frame / 2) * 2654435761u + 13u;
        h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;
        float r = (float)(h & 0xFFFFu) / 65535.0f;
        if (r < clamp(p.p[SP_PROB], 0.0f, 1.0f)) { float f = 1.0f + p.p[SP_GAIN]; dst[tid] = float4(min(255.0f, c.x * f), min(255.0f, c.y * f), min(255.0f, c.z * f), 1.0f); }
        else dst[tid] = c;
        return; }
    default:
        dst[tid] = c;
        return;
    }
}
kernel void look_ccball_relief(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)(p.w * p.h)) return;
    int x = (int)(tid % (uint)p.w);
    int y = (int)(tid / (uint)p.w);
    float cx = (float)(p.w - 1) * 0.5f;
    float cy = (float)(p.h - 1) * 0.5f;
    /* ccball relief: the ccball case with depth from blurred brightness
     * (relief_r px @720, relief_amp) replacing displace.
     * Dispatched only when relief_r/relief_amp > 0, so the ccball case stays pristine
     * and locked presets are byte-identical. If contour (contour_amp) is
     * also set, relief wins the dispatch and contour is dropped. */
        float pitch = max(p.p[CC_PITCH_PX], 1.0f);
        /* rows (ccball.rows): row pitch = ratio x column pitch; 0 = off, square lattice. The bend comes from the depth projection below (displace / relief / sway), not from any screen-space warp. */
        float rowPitch = pitch * ((p.p[CC_ROWS] > 0.0f) ? p.p[CC_ROWS] : 1.0f);
        float rad = pitch * p.p[CC_SIZE] / 200.0f;
        if (rad <= 0.0f) { dst[tid] = float4(0.0f, 0.0f, 0.0f, 1.0f); return; }
        float shad = p.p[CC_SHADING] / 100.0f;
        float zoom = 2666.7f * (float)p.w / 1920.0f;
        float scatter = p.p[CC_SCATTER] * (float)p.w / 1920.0f;
        bool crisp = p.p[CC_COLORING] < 0.5f;
        bool keyOn = p.p[CC_KEY_HI] > p.p[CC_KEY_LO];
        float reliefR = p.p[CC_RELIEF_R] * (float)p.w / 720.0f;
        float bestZ = -1e9f;
        float4 best = float4(0.0f, 0.0f, 0.0f, 1.0f);
        float dispA = (p.p[CC_RELIEF_R] > 0.0f && p.p[CC_RELIEF_AMP] > 0.0f) ? fabs(p.p[CC_RELIEF_AMP]) : fabs(p.p[CC_DISPLACE]);
        float tlo = zoom / (zoom + dispA);
        float thi = zoom / max(zoom - dispA, 1.0f);
        float q0x = cx + ((float)x - cx) * tlo;
        float q0y = cy + ((float)y - cy) * tlo;
        float q1x = cx + ((float)x - cx) * thi;
        float q1y = cy + ((float)y - cy) * thi;
        /* widen segment by rad + scatter along the ray */
        float dxr = (float)x - cx, dyr = (float)y - cy;
        float seg0 = sqrt(dxr * dxr + dyr * dyr);
        float ux = (seg0 > 1e-6f) ? dxr / seg0 : 1.0f;
        float uy = (seg0 > 1e-6f) ? dyr / seg0 : 0.0f;
        float widen = rad + scatter;
        q0x -= ux * widen; q0y -= uy * widen;
        q1x += ux * widen; q1y += uy * widen;
        float sxd = q1x - q0x, syd = q1y - q0y;
        float seg = sqrt(sxd * sxd + syd * syd);
        float step = max(min(pitch, rowPitch) * 0.5f, 1.0f);
        int nsteps = (int)ceil(seg / step) + 1;
        if (nsteps > 512) nsteps = 512;
        int lastCi = -1000000, lastCj = -1000000;
        for (int s = 0; s <= nsteps; s++) {
            float u = (nsteps > 0) ? (float)s / (float)nsteps : 0.0f;
            int ci = (int)floor((q0x + (q1x - q0x) * u) / pitch);
            int cj = (int)floor((q0y + (q1y - q0y) * u) / rowPitch);
            if (ci == lastCi && cj == lastCj) continue;
            lastCi = ci; lastCj = cj;
            if (ci < 0 || cj < 0) continue;
            float px = ((float)ci + 0.5f) * pitch;
            float py = ((float)cj + 0.5f) * rowPitch;
            int sx = clamp((int)floor(px + 0.5f), 0, p.w - 1);
            int sy = clamp((int)floor(py + 0.5f), 0, p.h - 1);
            float4 col = src[sy * p.w + sx];
            float mx = max(col.x, max(col.y, col.z));
            float mn = min(col.x, min(col.y, col.z));
            float prop = (p.p[CC_PROPERTY] < 0.5f) ? (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f
                     : (p.p[CC_PROPERTY] < 1.5f) ? ((mx > 0.0f) ? (mx - mn) / mx : 0.0f)
                     : (p.p[CC_PROPERTY] < 2.5f) ? col.x / 255.0f
                     : (p.p[CC_PROPERTY] < 3.5f) ? col.y / 255.0f : col.z / 255.0f;
            float z = (p.p[CC_RELIEF_R] > 0.0f && p.p[CC_RELIEF_AMP] > 0.0f) ? p.p[CC_RELIEF_AMP] * clamp(look_relief_brightness(src, p.w, p.h, px, py, reliefR), 0.0f, 1.0f) : p.p[CC_DISPLACE] * clamp(prop, 0.0f, 1.0f);
            float f = zoom / max(zoom - z, 1.0f);
                float qx = cx + (px - cx) * f;
                float qy = cy + (py - cy) * f;
            if (scatter != 0.0f) {
                uint h = (uint)ci * 374761393u + (uint)cj * 668265263u + 2246822519u;
                h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;
                qx += ((float)(h & 0xFFFFu) / 32767.0f - 1.0f) * scatter;
                qy += ((float)((h >> 16) & 0xFFFFu) / 32767.0f - 1.0f) * scatter;
            }
            float ddx = (float)x - qx, ddy = (float)y - qy;
            float r = sqrt(ddx * ddx + ddy * ddy) / rad;
            float alpha = crisp ? 1.0f : clamp((1.0f - r) / 0.35f, 0.0f, 1.0f);
            if (!crisp) alpha = alpha * alpha * (3.0f - 2.0f * alpha);
            if (r > 1.0f || alpha <= 0.0f) continue;
            float shade = 1.0f + shad * (1.0f - sqrt(max(1.0f - r * r, 0.0f)));
            /* key: brightness below key_lo goes black, above key_hi is kept,
             * smoothstep between; applied to the cell-centre colour
             * before the dot is written. */
            /* shimmer (ccball.shimmer): per-dot brightness flicker, hash of (ci, cj) +
             * frame/3 bucket, scaled by source brightness. 0 = off. */
            if (p.p[CC_SHIMMER] > 0.0f) {
                float slum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;
                col *= look_shimmer_factor(ci, cj, p.frame, slum, p.p[CC_SHIMMER]);
            }
            if (keyOn) {
                float lum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;
                float kt = clamp((lum - p.p[CC_KEY_LO]) / (p.p[CC_KEY_HI] - p.p[CC_KEY_LO]), 0.0f, 1.0f);
                col *= kt * kt * (3.0f - 2.0f * kt);
            }
            if (z > bestZ + 1e-6f) { bestZ = z; best = col * (shade * alpha); }
        }
        dst[tid] = best;
        return;
}
kernel void look_ccball_sway(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)(p.w * p.h)) return;
    int x = (int)(tid % (uint)p.w);
    int y = (int)(tid / (uint)p.w);
    float cx = (float)(p.w - 1) * 0.5f;
    float cy = (float)(p.h - 1) * 0.5f;
    /* ccball sway: the ccball case / relief geometry with the camera yawed by
     * sway_deg deg and pitched by half that, angle = deg * cos(2*pi*t/period)
     * with t = frame/30 (as pulse/contour). Dispatched only when
     * sway_deg/sway_period > 0, so the ccball case, relief and contour stay pristine when
     * off. Depth is relief (relief_r/relief_amp blurred brightness) when set, else
     * the existing displace depth (displace * property) -- sway alone still
     * moves bright dots more than dark ones. Rotation acts on (X, Y, z)
     * about the frame centre, so the swing scales with depth z. Sway
     * wins dispatch over relief/contour; relief depth and key honoured. */
        float pitch = max(p.p[CC_PITCH_PX], 1.0f);
        /* rows (ccball.rows): row pitch = ratio x column pitch; 0 = off, square lattice. The bend comes from the depth projection below (displace / relief / sway), not from any screen-space warp. */
        float rowPitch = pitch * ((p.p[CC_ROWS] > 0.0f) ? p.p[CC_ROWS] : 1.0f);
        float rad = pitch * p.p[CC_SIZE] / 200.0f;
        if (rad <= 0.0f) { dst[tid] = float4(0.0f, 0.0f, 0.0f, 1.0f); return; }
        float shad = p.p[CC_SHADING] / 100.0f;
        float zoom = 2666.7f * (float)p.w / 1920.0f;
        float scatter = p.p[CC_SCATTER] * (float)p.w / 1920.0f;
        bool crisp = p.p[CC_COLORING] < 0.5f;
        bool keyOn = p.p[CC_KEY_HI] > p.p[CC_KEY_LO];
        float reliefR = p.p[CC_RELIEF_R] * (float)p.w / 720.0f;
        float yaw = p.p[CC_SWAY_DEG] * cos(6.2831853f * ((float)p.frame / 30.0f) / max(p.p[CC_SWAY_PERIOD], 0.05f)) * 3.14159265f / 180.0f;
        float cyaw = cos(yaw), syaw = sin(yaw);
        float cpitch = cos(yaw * 0.5f), spitch = sin(yaw * 0.5f);
        bool reliefOn = (p.p[CC_RELIEF_R] > 0.0f && p.p[CC_RELIEF_AMP] > 0.0f);
        float zLo = reliefOn ? 0.0f : min(0.0f, p.p[CC_DISPLACE]);
        float zHi = reliefOn ? p.p[CC_RELIEF_AMP] : max(0.0f, p.p[CC_DISPLACE]);
        float2 q0r = look_sway_preimage((float)x - cx, (float)y - cy, zLo, zoom, cyaw, syaw, cpitch, spitch);
        float2 q1r = look_sway_preimage((float)x - cx, (float)y - cy, zHi, zoom, cyaw, syaw, cpitch, spitch);
        float q0x = cx + q0r.x, q0y = cy + q0r.y;
        float q1x = cx + q1r.x, q1y = cy + q1r.y;
        /* widen segment along itself by rad + scatter */
        float sxd = q1x - q0x, syd = q1y - q0y;
        float seg0 = sqrt(sxd * sxd + syd * syd);
        float ux = (seg0 > 1e-6f) ? sxd / seg0 : 1.0f;
        float uy = (seg0 > 1e-6f) ? syd / seg0 : 0.0f;
        float widen = rad + scatter;
        q0x -= ux * widen; q0y -= uy * widen;
        q1x += ux * widen; q1y += uy * widen;
        float seg = sqrt(sxd * sxd + syd * syd);
        float step = max(min(pitch, rowPitch) * 0.5f, 1.0f);
        int nsteps = (int)ceil(seg / step) + 1;
        if (nsteps > 512) nsteps = 512;
        int lastCi = -1000000, lastCj = -1000000;
        float bestZ = -1e9f;
        float4 best = float4(0.0f, 0.0f, 0.0f, 1.0f);
        for (int s = 0; s <= nsteps; s++) {
            float u = (nsteps > 0) ? (float)s / (float)nsteps : 0.0f;
            int ci = (int)floor((q0x + (q1x - q0x) * u) / pitch);
            int cj = (int)floor((q0y + (q1y - q0y) * u) / rowPitch);
            if (ci == lastCi && cj == lastCj) continue;
            lastCi = ci; lastCj = cj;
            if (ci < 0 || cj < 0) continue;
            float px = ((float)ci + 0.5f) * pitch;
            float py = ((float)cj + 0.5f) * rowPitch;
            int sx = clamp((int)floor(px + 0.5f), 0, p.w - 1);
            int sy = clamp((int)floor(py + 0.5f), 0, p.h - 1);
            float4 col = src[sy * p.w + sx];
            float mx = max(col.x, max(col.y, col.z));
            float mn = min(col.x, min(col.y, col.z));
            float prop = (p.p[CC_PROPERTY] < 0.5f) ? (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f
                     : (p.p[CC_PROPERTY] < 1.5f) ? ((mx > 0.0f) ? (mx - mn) / mx : 0.0f)
                     : (p.p[CC_PROPERTY] < 2.5f) ? col.x / 255.0f
                     : (p.p[CC_PROPERTY] < 3.5f) ? col.y / 255.0f : col.z / 255.0f;
            float z = reliefOn ? p.p[CC_RELIEF_AMP] * clamp(look_relief_brightness(src, p.w, p.h, px, py, reliefR), 0.0f, 1.0f) : p.p[CC_DISPLACE] * clamp(prop, 0.0f, 1.0f);
            float3 rot = look_sway_rotate(float3(px - cx, py - cy, z), cyaw, syaw, cpitch, spitch);
            float f = zoom / max(zoom - rot.z, 1.0f);
            float qx = cx + rot.x * f;
            float qy = cy + rot.y * f;
            if (scatter != 0.0f) {
                uint h = (uint)ci * 374761393u + (uint)cj * 668265263u + 2246822519u;
                h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;
                qx += ((float)(h & 0xFFFFu) / 32767.0f - 1.0f) * scatter;
                qy += ((float)((h >> 16) & 0xFFFFu) / 32767.0f - 1.0f) * scatter;
            }
            float ddx = (float)x - qx, ddy = (float)y - qy;
            float r = sqrt(ddx * ddx + ddy * ddy) / rad;
            float alpha = crisp ? 1.0f : clamp((1.0f - r) / 0.35f, 0.0f, 1.0f);
            if (!crisp) alpha = alpha * alpha * (3.0f - 2.0f * alpha);
            if (r > 1.0f || alpha <= 0.0f) continue;
            float shade = 1.0f + shad * (1.0f - sqrt(max(1.0f - r * r, 0.0f)));
            /* shimmer (ccball.shimmer): per-dot brightness flicker, hash of (ci, cj) +
             * frame/3 bucket, scaled by source brightness. 0 = off. */
            if (p.p[CC_SHIMMER] > 0.0f) {
                float slum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;
                col *= look_shimmer_factor(ci, cj, p.frame, slum, p.p[CC_SHIMMER]);
            }
            if (keyOn) {
                float lum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;
                float kt = clamp((lum - p.p[CC_KEY_LO]) / (p.p[CC_KEY_HI] - p.p[CC_KEY_LO]), 0.0f, 1.0f);
                col *= kt * kt * (3.0f - 2.0f * kt);
            }
            if (z > bestZ + 1e-6f) { bestZ = z; best = col * (shade * alpha); }
        }
        dst[tid] = best;
        return;
}
kernel void look_halftone_cells(device const float4 *src [[buffer(0)]], device float4 *cells [[buffer(1)]], constant LookP &p [[buffer(2)]], device const float *height [[buffer(3)]], uint tid [[thread_position_in_grid]]) {
    float pitch = max(p.p[CC_PITCH_PX], 1.0f);
    float rowPitch = pitch * ((p.p[CC_ROWS] > 0.0f) ? p.p[CC_ROWS] : 1.0f);
    int cw = (int)ceil((float)p.w / pitch) + 1;
    int ch = (int)ceil((float)p.h / rowPitch) + 1;
    if (tid >= (uint)(cw * ch)) return;
    int ci = (int)(tid % (uint)cw);
    int cj = (int)(tid / (uint)cw);
    float px = ((float)ci + 0.5f) * pitch + p.ox;
    float py = ((float)cj + 0.5f) * rowPitch + p.oy;
    int sx = clamp((int)floor(px + 0.5f), 0, p.w - 1);
    int sy = clamp((int)floor(py + 0.5f), 0, p.h - 1);
    float3 col = src[sy * p.w + sx].xyz;
    if (p.p[CC_CELL_AVG] > 0.5f) {
        col = float3(0.0f);
        for (int ty = -1; ty <= 1; ty++) for (int tx = -1; tx <= 1; tx++)
            col += look_sample(src, p.w, p.h, px + (float)tx * pitch / 3.0f, py + (float)ty * rowPitch / 3.0f).xyz;
        col /= 9.0f;
    }
    float relief = 0.0f;
    if (p.p[CC_RELIEF_R] > 0.0f && p.p[CC_RELIEF_AMP] > 0.0f) relief = clamp(look_relief_brightness(src, p.w, p.h, px, py, p.p[CC_RELIEF_R] * (float)p.w / 720.0f), 0.0f, 1.0f);
    if (p.p[CC_BODY] > 0.0f) {
        int hw = (p.w + 7) / 8, hh = (p.h + 7) / 8;
        float u = (px + 0.5f) / 8.0f - 0.5f, v = (py + 0.5f) / 8.0f - 0.5f;
        int x0 = clamp((int)floor(u), 0, hw - 1), x1 = clamp(x0 + 1, 0, hw - 1);
        int y0 = clamp((int)floor(v), 0, hh - 1), y1 = clamp(y0 + 1, 0, hh - 1);
        float fu = clamp(u - floor(u), 0.0f, 1.0f), fv = clamp(v - floor(v), 0.0f, 1.0f);
        float hv = mix(mix(height[y0 * hw + x0], height[y0 * hw + x1], fu), mix(height[y1 * hw + x0], height[y1 * hw + x1], fu), fv);
        relief = mix(relief, hv * (0.7f + 0.3f * relief), p.p[CC_BODY]);
    }
    cells[tid] = float4(col, relief);
}
kernel void look_ccball_halftone(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], device const float4 *cells [[buffer(3)]], device const float4 *cells2 [[buffer(4)]], uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)(p.w * p.h)) return;
    int x = (int)(tid % (uint)p.w);
    int y = (int)(tid / (uint)p.w);
    float cx = (float)(p.w - 1) * 0.5f;
    float cy = (float)(p.h - 1) * 0.5f;
    /* ccball halftone: dot radius follows cell tone. Runs only when size_max > 0. */
        float pitch = max(p.p[CC_PITCH_PX], 1.0f);
        /* rows (ccball.rows): row pitch = ratio x column pitch; 0 = off, square lattice. The bend comes from the depth projection below (displace / relief / sway), not from any screen-space warp. */
        float rowPitch = pitch * ((p.p[CC_ROWS] > 0.0f) ? p.p[CC_ROWS] : 1.0f);
        int cw = (int)ceil((float)p.w / pitch) + 1;
        int ch = (int)ceil((float)p.h / rowPitch) + 1;
        int cw2 = (int)ceil((float)p.w / (pitch * 0.5f)) + 1;
        int ch2 = (int)ceil((float)p.h / (rowPitch * 0.5f)) + 1;
        float half_cell = 0.5f * min(pitch, rowPitch);
        float shad = p.p[CC_SHADING] / 100.0f;
        float zoom = 2666.7f * (float)p.w / 1920.0f;
        float scatter = p.p[CC_SCATTER] * (float)p.w / 1920.0f;
        bool keyOn = p.p[CC_KEY_HI] > p.p[CC_KEY_LO];
        float yaw = p.p[CC_SWAY_DEG] * cos(6.2831853f * ((float)p.frame / 30.0f) / max(p.p[CC_SWAY_PERIOD], 0.05f)) * 3.14159265f / 180.0f;
        float cyaw = cos(yaw), syaw = sin(yaw);
        float cpitch = cos(yaw * 0.5f), spitch = sin(yaw * 0.5f);
        bool reliefOn = (p.p[CC_RELIEF_R] > 0.0f && p.p[CC_RELIEF_AMP] > 0.0f);
        float zLo = reliefOn ? 0.0f : min(0.0f, p.p[CC_DISPLACE]);
        float zHi = reliefOn ? p.p[CC_RELIEF_AMP] : max(0.0f, p.p[CC_DISPLACE]);
        float2 q0r = look_sway_preimage((float)x - cx, (float)y - cy, zLo, zoom, cyaw, syaw, cpitch, spitch);
        float2 q1r = look_sway_preimage((float)x - cx, (float)y - cy, zHi, zoom, cyaw, syaw, cpitch, spitch);
        float q0x = cx + q0r.x, q0y = cy + q0r.y;
        float q1x = cx + q1r.x, q1y = cy + q1r.y;
        /* widen segment along itself by rad + scatter */
        float sxd = q1x - q0x, syd = q1y - q0y;
        float seg0 = sqrt(sxd * sxd + syd * syd);
        float ux = (seg0 > 1e-6f) ? sxd / seg0 : 1.0f;
        float uy = (seg0 > 1e-6f) ? syd / seg0 : 0.0f;
        float widen = half_cell * p.p[CC_SIZE_MAX] / 100.0f + 0.5f + scatter;
        q0x -= ux * widen; q0y -= uy * widen;
        q1x += ux * widen; q1y += uy * widen;
        float seg = sqrt(sxd * sxd + syd * syd);
        float step = max(min(pitch, rowPitch) * 0.25f, 1.0f);
        int nsteps = (int)ceil(seg / step) + 1;
        if (nsteps > 512) nsteps = 512;
        int lastCi = -1000000, lastCj = -1000000;
        float bestZ = -1e9f;
        float nextZ = -1e9f;
        float3 best = float3(0.0f), next = float3(0.0f);
        float bestA = 0.0f, nextA = 0.0f;
        for (int s = 0; s <= nsteps; s++) {
            float u = (nsteps > 0) ? (float)s / (float)nsteps : 0.0f;
            int ci = (int)floor(((q0x + (q1x - q0x) * u) - p.ox) / pitch);
            int cj = (int)floor(((q0y + (q1y - q0y) * u) - p.oy) / rowPitch);
            if (ci == lastCi && cj == lastCj) continue;
            lastCi = ci; lastCj = cj;
            if (ci < 0 || cj < 0 || ci >= cw || cj >= ch) continue;
            float px0 = ((float)ci + 0.5f) * pitch + p.ox;
            float py0 = ((float)cj + 0.5f) * rowPitch + p.oy;
            bool split = (p.fr > 0.0f && p.p[CC_DETAIL] > 0.0f && pitch >= 4.0f && sqrt((px0 - p.fx) * (px0 - p.fx) + (py0 - p.fy) * (py0 - p.fy)) <= p.fr);
            for (int sub = 0; sub < (split ? 4 : 1); sub++) {
            int ci_e = ci, cj_e = cj;
            float pitch_e = pitch, rowPitch_e = rowPitch, half_e = half_cell;
            device const float4 *cells_e = cells;
            int cw_e = cw;
            if (split) {
                ci_e = 2 * ci + (sub & 1); cj_e = 2 * cj + ((sub >> 1) & 1);
                pitch_e = pitch * 0.5f; rowPitch_e = rowPitch * 0.5f; half_e = half_cell * 0.5f;
                cells_e = cells2; cw_e = cw2;
                if (ci_e < 0 || cj_e < 0 || ci_e >= cw2 || cj_e >= ch2) continue;
            }
            float px = ((float)ci_e + 0.5f) * pitch_e + p.ox;
            float py = ((float)cj_e + 0.5f) * rowPitch_e + p.oy;
            float3 col = cells_e[cj_e * cw_e + ci_e].xyz;
            float mx = max(col.x, max(col.y, col.z));
            float mn = min(col.x, min(col.y, col.z));
            float prop = (p.p[CC_PROPERTY] < 0.5f) ? (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f
                     : (p.p[CC_PROPERTY] < 1.5f) ? ((mx > 0.0f) ? (mx - mn) / mx : 0.0f)
                     : (p.p[CC_PROPERTY] < 2.5f) ? col.x / 255.0f
                     : (p.p[CC_PROPERTY] < 3.5f) ? col.y / 255.0f : col.z / 255.0f;
            float z = reliefOn ? p.p[CC_RELIEF_AMP] * cells_e[cj_e * cw_e + ci_e].w : p.p[CC_DISPLACE] * clamp(prop, 0.0f, 1.0f);
            float3 rot = look_sway_rotate(float3(px - cx, py - cy, z), cyaw, syaw, cpitch, spitch);
            float f = zoom / max(zoom - rot.z, 1.0f);
            float qx = cx + rot.x * f;
            float qy = cy + rot.y * f;
            if (scatter != 0.0f) {
                uint h = (uint)ci_e * 374761393u + (uint)cj_e * 668265263u + 2246822519u;
                h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;
                qx += ((float)(h & 0xFFFFu) / 32767.0f - 1.0f) * scatter;
                qy += ((float)((h >> 16) & 0xFFFFu) / 32767.0f - 1.0f) * scatter;
            }
            float ddx = (float)x - qx, ddy = (float)y - qy;
            float lum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;
            float t = lum;
            if (keyOn) {
                float kt = clamp((lum - p.p[CC_KEY_LO]) / (p.p[CC_KEY_HI] - p.p[CC_KEY_LO]), 0.0f, 1.0f);
                t *= kt * kt * (3.0f - 2.0f * kt);
            }
            t = clamp(t, 0.0f, 1.0f);
            if (t <= 0.0f) continue;
            float rad = half_e * mix(p.p[CC_SIZE_MIN], p.p[CC_SIZE_MAX], pow(t, p.p[CC_SIZE_GAMMA])) / 100.0f;
            float dist = sqrt(ddx * ddx + ddy * ddy);
            float alpha = clamp(rad - dist + 0.5f, 0.0f, 1.0f) * clamp(t / 0.04f, 0.0f, 1.0f);
            if (alpha <= 0.0f) continue;
            float r = min(dist / max(rad, 1e-3f), 1.0f);
            float shade = 1.0f + shad * (1.0f - sqrt(max(1.0f - r * r, 0.0f)));
            float ink = mix(p.p[CC_INK_FLOOR], 1.0f, t) * shade;
            if (p.p[CC_SHIMMER] > 0.0f) ink *= look_shimmer_factor(ci_e, cj_e, p.frame, lum, p.p[CC_SHIMMER]);
            float3 dot_col = min(col * (ink / max(lum, 1e-3f)), 255.0f);
            if (z > bestZ + 1e-6f) {
                nextZ = bestZ; next = best; nextA = bestA;
                bestZ = z; best = dot_col; bestA = alpha;
            } else if (z > nextZ + 1e-6f) {
                nextZ = z; next = dot_col; nextA = alpha;
            }
            } /* sub */
        }
        dst[tid] = float4(best * bestA + next * nextA * (1.0f - bestA), 1.0f);
        return;
}
kernel void look_ccball_contour(device const float4 *src [[buffer(0)]], device float4 *dst [[buffer(1)]], constant LookP &p [[buffer(2)]], uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)(p.w * p.h)) return;
    int x = (int)(tid % (uint)p.w);
    int y = (int)(tid / (uint)p.w);
    float cx = (float)(p.w - 1) * 0.5f;
    float cy = (float)(p.h - 1) * 0.5f;
        float pitch = max(p.p[CC_PITCH_PX], 1.0f);
        float rad = pitch * p.p[CC_SIZE] / 200.0f;
        if (rad <= 0.0f) { dst[tid] = float4(0.0f, 0.0f, 0.0f, 1.0f); return; }
        float shad = p.p[CC_SHADING] / 100.0f;
        float zoom = 2666.7f * (float)p.w / 1920.0f;
        float scatter = p.p[CC_SCATTER] * (float)p.w / 1920.0f;
        /* contour: bend the lattice into wavy lines. amp px @1920, period px @1920, speed cycles/s, direction (0 both, 1 rows, 2 cols, 3 radial), brightness weight. */
        float camp = p.p[CC_CONTOUR_AMP] * (float)p.w / 1920.0f;
        float cper = max(p.p[CC_CONTOUR_PERIOD] * (float)p.w / 1920.0f, pitch);
        float ct = (float)p.frame / 30.0f;
        bool crisp = p.p[CC_COLORING] < 0.5f;
        bool keyOn = p.p[CC_KEY_HI] > p.p[CC_KEY_LO];
        float bestZ = -1e9f;
        float4 best = float4(0.0f, 0.0f, 0.0f, 1.0f);
        float dispA = fabs(p.p[CC_DISPLACE]);
        float tlo = zoom / (zoom + dispA);
        float thi = zoom / max(zoom - dispA, 1.0f);
        float q0x = cx + ((float)x - cx) * tlo;
        float q0y = cy + ((float)y - cy) * tlo;
        float q1x = cx + ((float)x - cx) * thi;
        float q1y = cy + ((float)y - cy) * thi;
        /* widen segment by rad + scatter + camp along the ray */
        float dxr = (float)x - cx, dyr = (float)y - cy;
        float seg0 = sqrt(dxr * dxr + dyr * dyr);
        float ux = (seg0 > 1e-6f) ? dxr / seg0 : 1.0f;
        float uy = (seg0 > 1e-6f) ? dyr / seg0 : 0.0f;
        float widen = rad + scatter + camp;
        q0x -= ux * widen; q0y -= uy * widen;
        q1x += ux * widen; q1y += uy * widen;
        float sxd = q1x - q0x, syd = q1y - q0y;
        float seg = sqrt(sxd * sxd + syd * syd);
        float step = max(pitch * 0.5f, 1.0f);
        int nsteps = (int)ceil(seg / step) + 1;
        if (nsteps > 512) nsteps = 512;
        int lastCi = -1000000, lastCj = -1000000;
        for (int s = 0; s <= nsteps; s++) {
            float u = (nsteps > 0) ? (float)s / (float)nsteps : 0.0f;
            int ci = (int)floor((q0x + (q1x - q0x) * u) / pitch);
            int cj = (int)floor((q0y + (q1y - q0y) * u) / pitch);
            if (ci == lastCi && cj == lastCj) continue;
            lastCi = ci; lastCj = cj;
            for (int dcy = -1; dcy <= 1; dcy++) for (int dcx = -1; dcx <= 1; dcx++) {
                int eci = ci + dcx, ecj = cj + dcy;
                if (eci < 0 || ecj < 0) continue;
                float px = ((float)eci + 0.5f) * pitch;
                float py = ((float)ecj + 0.5f) * pitch;
            int sx = clamp((int)floor(px + 0.5f), 0, p.w - 1);
            int sy = clamp((int)floor(py + 0.5f), 0, p.h - 1);
            float4 col = src[sy * p.w + sx];
            float mx = max(col.x, max(col.y, col.z));
            float mn = min(col.x, min(col.y, col.z));
            float prop = (p.p[CC_PROPERTY] < 0.5f) ? (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f
                     : (p.p[CC_PROPERTY] < 1.5f) ? ((mx > 0.0f) ? (mx - mn) / mx : 0.0f)
                     : (p.p[CC_PROPERTY] < 2.5f) ? col.x / 255.0f
                     : (p.p[CC_PROPERTY] < 3.5f) ? col.y / 255.0f : col.z / 255.0f;
            float z = p.p[CC_DISPLACE] * clamp(prop, 0.0f, 1.0f);
            float f = zoom / max(zoom - z, 1.0f);
                float qx = cx + (px - cx) * f;
                float qy = cy + (py - cy) * f;
                if (camp > 0.0f) {
                    float4 n1 = look_sample(src, p.w, p.h, px + pitch * 0.5f, py);
                    float4 n2 = look_sample(src, p.w, p.h, px - pitch * 0.5f, py);
                    float4 n3 = look_sample(src, p.w, p.h, px, py + pitch * 0.5f);
                    float4 n4 = look_sample(src, p.w, p.h, px, py - pitch * 0.5f);
                    float blur = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) * 0.4f
                               + (0.299f * n1.x + 0.587f * n1.y + 0.114f * n1.z) * 0.15f
                               + (0.299f * n2.x + 0.587f * n2.y + 0.114f * n2.z) * 0.15f
                               + (0.299f * n3.x + 0.587f * n3.y + 0.114f * n3.z) * 0.15f
                               + (0.299f * n4.x + 0.587f * n4.y + 0.114f * n4.z) * 0.15f;
                    float bl = clamp(blur / 255.0f, 0.0f, 1.0f);
                    float ph = p.p[CC_CONTOUR_WEIGHT] * bl;
                    float wv = 6.2831853f * (p.p[CC_CONTOUR_SPEED] * ct);
                    float offx = 0.0f, offy = 0.0f;
                    if (p.p[CC_CONTOUR_DIR] < 0.5f) {
                        offx = camp * sin(6.2831853f * ((px * 0.6f + py * 0.8f) / cper + ph) - wv);
                        offy = camp * 0.7f * sin(6.2831853f * ((px * 0.8f - py * 0.6f) / cper + ph) - wv + 1.5707963f);
                    } else if (p.p[CC_CONTOUR_DIR] < 1.5f) {
                        offx = camp * sin(6.2831853f * (py / cper + ph) - wv);
                    } else if (p.p[CC_CONTOUR_DIR] < 2.5f) {
                        offy = camp * sin(6.2831853f * (px / cper + ph) - wv);
                    } else {
                        float rd = sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy));
                        float inv = (rd > 1e-6f) ? 1.0f / rd : 0.0f;
                        float s = camp * sin(6.2831853f * (rd / cper + ph) - wv);
                        offx = (px - cx) * inv * s; offy = (py - cy) * inv * s;
                    }
                    qx += offx; qy += offy;
                }
            if (scatter != 0.0f) {
                uint h = (uint)eci * 374761393u + (uint)ecj * 668265263u + 2246822519u;
                h ^= h >> 13; h *= 1274126177u; h ^= h >> 16;
                qx += ((float)(h & 0xFFFFu) / 32767.0f - 1.0f) * scatter;
                qy += ((float)((h >> 16) & 0xFFFFu) / 32767.0f - 1.0f) * scatter;
            }
            float ddx = (float)x - qx, ddy = (float)y - qy;
            float r = sqrt(ddx * ddx + ddy * ddy) / rad;
            float alpha = crisp ? 1.0f : clamp((1.0f - r) / 0.35f, 0.0f, 1.0f);
            if (!crisp) alpha = alpha * alpha * (3.0f - 2.0f * alpha);
            if (r > 1.0f || alpha <= 0.0f) continue;
            float shade = 1.0f + shad * (1.0f - sqrt(max(1.0f - r * r, 0.0f)));
            /* key: as in the ccball case above; before the dot is written. */
            /* shimmer (ccball.shimmer): per-dot brightness flicker, hash of (eci, ecj) +
             * frame/3 bucket, scaled by source brightness. 0 = off. */
            if (p.p[CC_SHIMMER] > 0.0f) {
                float slum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;
                col *= look_shimmer_factor(eci, ecj, p.frame, slum, p.p[CC_SHIMMER]);
            }
            if (keyOn) {
                float lum = (0.299f * col.x + 0.587f * col.y + 0.114f * col.z) / 255.0f;
                float kt = clamp((lum - p.p[CC_KEY_LO]) / (p.p[CC_KEY_HI] - p.p[CC_KEY_LO]), 0.0f, 1.0f);
                col *= kt * kt * (3.0f - 2.0f * kt);
            }
            if (z > bestZ + 1e-6f) { bestZ = z; best = col * (shade * alpha); }
            }
        }
        dst[tid] = best;
}