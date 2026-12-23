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
 * Batch 7 (swarm): float luma + scaled integer luma (x256) planes, Sobel
 * contour field (direct-sum box blur, as batch 5), integer block
 * motion on half-res integer luma with the CPU tie-break, parallel
 * particle move, one single-thread births kernel (scan order and
 * occupancy inserts preserved), and an atomic-accumulator draw
 * mirroring dot_stamp_mark / add_ellipse / add_mark_dir.
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <stddef.h>
#include <stdlib.h>
#include <string.h>

#include "bluenoise64.h"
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
    "    device const uint8_t *row = src + (size_t)y * (size_t)p.w * 3;\n"
    "    device uint8_t *g = dst + (size_t)y * (size_t)p.w * 3;\n"
    "    device uint8_t *t = scratch + (size_t)y * (size_t)p.w * 3;\n"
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
    "}\n"
    "/* ---- swarm (batch 7) ---- */\n"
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
    "int clampi_sw(int v, int lo, int hi) { return (v < lo) ? lo : ((v > hi) ? hi : v); }\n"
    "int iabs_sw(int v) { return (v < 0) ? -v : v; }\n"
    "struct SwarmLumaP { int w; int h; int stride; };\n"
    "struct SwarmHalfP { int w; int w2; int h2; };\n"
    "struct SwarmFlowP { int w; int h; int radius; };\n"
    "struct SwarmBlurP { int w; int h; int r; };\n"
    "struct SwarmMotionP { int w2; int h2; int block; int range; int nbx; int nby; };\n"
    "struct SwarmClearP { int n; };\n"
    "struct SwarmMoveP { int w; int h; int nbx; int nby; int block2; int cap; int bright; float T; float drift; };\n"
    "struct SwarmBirthP { int w; int h; int cap; int ocw; int och; int ocs; int nbx; int nby; int block2; int pitch; int life; int birth; int site; int frame; int bright; float T; float birth01; float near; };\n"
    "struct SwarmParticle { float x; float y; float vx; float vy; float ca; float sa; float tone; float alpha; int age; int life; int off; int alive; };\n"
    "struct SwarmDrawP { int n; int w; int h; int shape; float r; };\n"
    "kernel void fx_swarm_luma(device const uint8_t *px [[buffer(0)]],\n"
    "                          device float *luma [[buffer(1)]],\n"
    "                          device int *lumaI [[buffer(2)]],\n"
    "                          constant SwarmLumaP &p [[buffer(3)]],\n"
    "                          uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.w * p.h) return;\n"
    "    int x = (int)(tid % (uint)p.w); int y = (int)(tid / (uint)p.w);\n"
    "    int i = y * p.stride + x * 3;\n"
    "    luma[tid] = fx_div(fma(0.114f, float(px[i + 2]), fma(0.299f, float(px[i]), 0.587f * float(px[i + 1]))), 255.0f);\n"
    "    lumaI[tid] = (299 * (int)px[i] + 587 * (int)px[i + 1] + 114 * (int)px[i + 2]) * 256 / 1000;\n"
    "}\n"
    "kernel void fx_swarm_half(device const int *lumaI [[buffer(0)]],\n"
    "                          device int *dst [[buffer(1)]],\n"
    "                          constant SwarmHalfP &p [[buffer(2)]],\n"
    "                          uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.w2 * p.h2) return;\n"
    "    int x = (int)(tid % (uint)p.w2); int y = (int)(tid / (uint)p.w2);\n"
    "    int b = (2 * y) * p.w + 2 * x;\n"
    "    dst[tid] = (lumaI[b] + lumaI[b + 1] + lumaI[b + p.w] + lumaI[b + p.w + 1]) / 4;\n"
    "}\n"
    "kernel void fx_swarm_sobel(device const float *luma [[buffer(0)]],\n"
    "                           device float *jxx [[buffer(1)]],\n"
    "                           device float *jxy [[buffer(2)]],\n"
    "                           device float *jyy [[buffer(3)]],\n"
    "                           constant SwarmFlowP &p [[buffer(4)]],\n"
    "                           uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.w * p.h) return;\n"
    "    int x = (int)(tid % (uint)p.w); int y = (int)(tid / (uint)p.w);\n"
    "    int ym = (y > 0) ? y - 1 : 0; int yp = (y + 1 < p.h) ? y + 1 : p.h - 1;\n"
    "    int xm = (x > 0) ? x - 1 : 0; int xp = (x + 1 < p.w) ? x + 1 : p.w - 1;\n"
    "    float gx = ((luma[ym * p.w + xp] + fma(2.0f, luma[y * p.w + xp], 0.0f)) + luma[yp * p.w + xp]) - ((luma[ym * p.w + xm] + fma(2.0f, luma[y * p.w + xm], 0.0f)) + luma[yp * p.w + xm]);\n"
    "    float gy = ((luma[yp * p.w + xm] + fma(2.0f, luma[yp * p.w + x], 0.0f)) + luma[yp * p.w + xp]) - ((luma[ym * p.w + xm] + fma(2.0f, luma[ym * p.w + x], 0.0f)) + luma[ym * p.w + xp]);\n"
    "    jxx[tid] = fma(gx, gx, 0.0f); jxy[tid] = fma(gx, gy, 0.0f); jyy[tid] = fma(gy, gy, 0.0f);\n"
    "}\n"
    "kernel void fx_swarm_blur_h(device const float *src [[buffer(0)]],\n"
    "                            device float *dst [[buffer(1)]],\n"
    "                            constant SwarmBlurP &p [[buffer(2)]],\n"
    "                            uint row [[thread_position_in_grid]]) {\n"
    "    if ((int)row >= p.h) return;\n"
    "    float denom = (float)(2 * p.r + 1);\n"
    "    for (int x = 0; x < p.w; x++) {\n"
    "        float sum = 0.0f;\n"
    "        for (int k = -p.r; k <= p.r; k++) sum += src[(int)row * p.w + clampi_sw(x + k, 0, p.w - 1)];\n"
    "        dst[(int)row * p.w + x] = fx_div(sum, denom);\n"
    "    }\n"
    "}\n"
    "kernel void fx_swarm_blur_v(device const float *src [[buffer(0)]],\n"
    "                            device float *dst [[buffer(1)]],\n"
    "                            constant SwarmBlurP &p [[buffer(2)]],\n"
    "                            uint col [[thread_position_in_grid]]) {\n"
    "    if ((int)col >= p.w) return;\n"
    "    float denom = (float)(2 * p.r + 1);\n"
    "    for (int y = 0; y < p.h; y++) {\n"
    "        float sum = 0.0f;\n"
    "        for (int k = -p.r; k <= p.r; k++) sum += src[clampi_sw(y + k, 0, p.h - 1) * p.w + (int)col];\n"
    "        dst[y * p.w + (int)col] = fx_div(sum, denom);\n"
    "    }\n"
    "}\n"
    "kernel void fx_swarm_angle(device const float *jxx [[buffer(0)]],\n"
    "                           device const float *jxy [[buffer(1)]],\n"
    "                           device const float *jyy [[buffer(2)]],\n"
    "                           device float *angle [[buffer(3)]],\n"
    "                           constant SwarmFlowP &p [[buffer(4)]],\n"
    "                           uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.w * p.h) return;\n"
    "    float trace = jxx[tid] + jyy[tid];\n"
    "    if (trace < 1e-12f) { angle[tid] = 0.0f; return; }\n"
    "    float theta = 0.5f * atan2(fma(2.0f, jxy[tid], 0.0f), jxx[tid] - jyy[tid]);\n"
    "    float a = theta + fma(3.14159265f, 0.5f, 0.0f);\n"
    "    a = fmod(a, 3.14159265f);\n"
    "    if (a < 0.0f) a += 3.14159265f;\n"
    "    if (a >= 3.14159265f) a = 0.0f;\n"
    "    angle[tid] = a;\n"
    "}\n"
    "kernel void fx_swarm_clear_int(device int *dst [[buffer(0)]],\n"
    "                               constant SwarmClearP &p [[buffer(1)]],\n"
    "                               uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.n) return;\n"
    "    dst[tid] = 0;\n"
    "}\n"
    "kernel void fx_swarm_motion(device const int *prev [[buffer(0)]],\n"
    "                            device const int *cur [[buffer(1)]],\n"
    "                            device int *mdx [[buffer(2)]],\n"
    "                            device int *mdy [[buffer(3)]],\n"
    "                            constant SwarmMotionP &p [[buffer(4)]],\n"
    "                            uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.nbx * p.nby) return;\n"
    "    int bx = (int)(tid % (uint)p.nbx); int by = (int)(tid / (uint)p.nbx);\n"
    "    int x0 = bx * p.block; int y0 = by * p.block;\n"
    "    int best_dx = 0, best_dy = 0, best_sad = 0; bool have = false;\n"
    "    for (int dy = -p.range; dy <= p.range; dy++) {\n"
    "        for (int dx = -p.range; dx <= p.range; dx++) {\n"
    "            int sad = 0;\n"
    "            for (int yy = 0; yy < p.block; yy++) {\n"
    "                int y = y0 + yy;\n"
    "                int py = clampi_sw(y - dy, 0, p.h2 - 1);\n"
    "                for (int xx = 0; xx < p.block; xx++) {\n"
    "                    int x = x0 + xx;\n"
    "                    int px = clampi_sw(x - dx, 0, p.w2 - 1);\n"
    "                    int d = cur[y * p.w2 + x] - prev[py * p.w2 + px];\n"
    "                    sad += iabs_sw(d);\n"
    "                }\n"
    "            }\n"
    "            bool better = false;\n"
    "            if (!have || sad < best_sad) better = true;\n"
    "            else if (sad == best_sad) {\n"
    "                int cand = iabs_sw(dx) + iabs_sw(dy);\n"
    "                int best = iabs_sw(best_dx) + iabs_sw(best_dy);\n"
    "                if (cand != best) better = cand < best;\n"
    "                else if (dy != best_dy) better = dy < best_dy;\n"
    "                else better = dx < best_dx;\n"
    "            }\n"
    "            if (better) { best_sad = sad; best_dx = dx; best_dy = dy; have = true; }\n"
    "        }\n"
    "    }\n"
    "    mdx[tid] = best_dx; mdy[tid] = best_dy;\n"
    "}\n"
    "kernel void fx_swarm_move(device SwarmParticle *pt [[buffer(0)]],\n"
    "                          device const float *luma [[buffer(1)]],\n"
    "                          device const float *angle [[buffer(2)]],\n"
    "                          device const int *mdx [[buffer(3)]],\n"
    "                          device const int *mdy [[buffer(4)]],\n"
    "                          constant SwarmMoveP &p [[buffer(5)]],\n"
    "                          uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.cap) return;\n"
    "    SwarmParticle q = pt[tid];\n"
    "    if (!q.alive) return;\n"
    "    int bx = clampi_sw((int)q.x / p.block2, 0, p.nbx - 1);\n"
    "    int by = clampi_sw((int)q.y / p.block2, 0, p.nby - 1);\n"
    "    float mvx = 2.0f * (float)mdx[by * p.nbx + bx];\n"
    "    float mvy = 2.0f * (float)mdy[by * p.nbx + bx];\n"
    "    q.vx = 0.6f * q.vx + 0.4f * mvx;\n"
    "    q.vy = 0.6f * q.vy + 0.4f * mvy;\n"
    "    q.x += q.vx + p.drift * q.ca;\n"
    "    q.y += q.vy + p.drift * q.sa;\n"
    "    if (q.x < 0.0f || q.y < 0.0f || q.x >= (float)p.w || q.y >= (float)p.h) { q.alive = 0; pt[tid] = q; return; }\n"
    "    int idx = clampi_sw((int)q.y, 0, p.h - 1) * p.w + clampi_sw((int)q.x, 0, p.w - 1);\n"
    "    float L = luma[idx];\n"
    "    q.tone = 0.8f * q.tone + 0.2f * L;\n"
    "    float a = angle[idx];\n"
    "    q.ca = cos(a); q.sa = sin(a);\n"
    "    int fade = q.life / 5; if (fade < 4) fade = 4;\n"
    "    bool subj = p.bright ? (L > p.T) : (L < p.T);\n"
    "    q.off = subj ? 0 : q.off + 1;\n"
    "    if (q.off >= 3 && q.life - q.age > fade) q.life = q.age + fade;\n"
    "    q.age++;\n"
    "    if (q.age >= q.life) { q.alive = 0; pt[tid] = q; return; }\n"
    "    float fin = clamp(float(q.age) / 6.0f, 0.0f, 1.0f);\n"
    "    float fout = clamp(float(q.life - q.age) / float(fade), 0.0f, 1.0f);\n"
    "    q.alpha = fin * fout;\n"
    "    pt[tid] = q;\n"
    "}\n"
    "kernel void fx_swarm_births(device SwarmParticle *pt [[buffer(0)]],\n"
    "                            device const float *luma [[buffer(1)]],\n"
    "                            device const float *angle [[buffer(2)]],\n"
    "                            device const int *mdx [[buffer(3)]],\n"
    "                            device const int *mdy [[buffer(4)]],\n"
    "                            device int *head [[buffer(5)]],\n"
    "                            device int *next [[buffer(6)]],\n"
    "                            device const uint16_t *bn [[buffer(7)]],\n"
    "                            constant SwarmBirthP &p [[buffer(8)]],\n"
    "                            uint tid [[thread_position_in_grid]]) {\n"
    "    if (tid != 0u) return;\n"
    "    for (int c = 0; c < p.ocw * p.och; c++) head[c] = -1;\n"
    "    for (int k = 0; k < p.cap; k++) {\n"
    "        if (!pt[k].alive) continue;\n"
    "        int cx = clampi_sw((int)(pt[k].x / (float)p.ocs), 0, p.ocw - 1);\n"
    "        int cy = clampi_sw((int)(pt[k].y / (float)p.ocs), 0, p.och - 1);\n"
    "        next[k] = head[cy * p.ocw + cx];\n"
    "        head[cy * p.ocw + cx] = k;\n"
    "    }\n"
    "    int slot = 0;\n"
    "    for (int j = 0; j * p.site < p.h; j++) {\n"
    "        for (int i = 0; i * p.site < p.w; i++) {\n"
    "            float x = (float)(i * p.site) + 0.5f * (float)p.site;\n"
    "            float y = (float)(j * p.site) + 0.5f * (float)p.site;\n"
    "            if (x >= (float)p.w || y >= (float)p.h) continue;\n"
    "            int idx = clampi_sw((int)y, 0, p.h - 1) * p.w + clampi_sw((int)x, 0, p.w - 1);\n"
    "            float L = luma[idx];\n"
    "            bool subj = p.bright ? (L > p.T) : (L < p.T);\n"
    "            if (!subj) continue;\n"
    "            int rank = (int)bn[(j & 63) * 64 + (i & 63)];\n"
    "            if ((float)rank >= 1024.0f * (0.15f + 0.85f * L)) continue;\n"
    "            if (fx_rand01(0x5A1A4Du, (uint)p.frame, (uint)i, (uint)j) >= p.birth01) continue;\n"
    "            int cx = clampi_sw((int)(x / (float)p.ocs), 0, p.ocw - 1);\n"
    "            int cy = clampi_sw((int)(y / (float)p.ocs), 0, p.och - 1);\n"
    "            float r2 = p.near * p.near;\n"
    "            bool crowded = false;\n"
    "            for (int jj = cy - 1; jj <= cy + 1 && !crowded; jj++) {\n"
    "                if (jj < 0 || jj >= p.och) continue;\n"
    "                for (int ii = cx - 1; ii <= cx + 1 && !crowded; ii++) {\n"
    "                    if (ii < 0 || ii >= p.ocw) continue;\n"
    "                    for (int k = head[jj * p.ocw + ii]; k >= 0; k = next[k]) {\n"
    "                        float dx = pt[k].x - x; float dy = pt[k].y - y;\n"
    "                        if (dx * dx + dy * dy < r2) { crowded = true; break; }\n"
    "                    }\n"
    "                }\n"
    "            }\n"
    "            if (crowded) continue;\n"
    "            while (slot < p.cap && pt[slot].alive) slot++;\n"
    "            if (slot >= p.cap) return;\n"
    "            SwarmParticle q; q.x = 0.0f; q.y = 0.0f; q.vx = 0.0f; q.vy = 0.0f; q.ca = 0.0f; q.sa = 0.0f; q.tone = 0.0f; q.alpha = 0.0f; q.age = 0; q.life = 0; q.off = 0; q.alive = 0;\n"
    "            q.x = x; q.y = y;\n"
    "            int bx = clampi_sw((int)x / p.block2, 0, p.nbx - 1);\n"
    "            int by = clampi_sw((int)y / p.block2, 0, p.nby - 1);\n"
    "            q.vx = 2.0f * (float)mdx[by * p.nbx + bx];\n"
    "            q.vy = 2.0f * (float)mdy[by * p.nbx + bx];\n"
    "            float a = angle[idx]; q.ca = cos(a); q.sa = sin(a);\n"
    "            q.tone = L;\n"
    "            float jit = fx_rand01(0x11FE5u, (uint)p.frame, (uint)slot, 7u);\n"
    "            q.life = (int)((float)p.life * (0.75f + 0.5f * jit));\n"
    "            if (q.life < 2) q.life = 2;\n"
    "            q.alive = 1; q.alpha = 0.0f;\n"
    "            pt[slot] = q;\n"
    "            next[slot] = head[cy * p.ocw + cx];\n"
    "            head[cy * p.ocw + cx] = slot;\n"
    "        }\n"
    "    }\n"
    "}\n"
    "kernel void fx_swarm_clear_acc(device uint *accR [[buffer(0)]],\n"
    "                               device uint *accG [[buffer(1)]],\n"
    "                               device uint *accB [[buffer(2)]],\n"
    "                               constant SwarmClearP &p [[buffer(3)]],\n"
    "                               uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.n) return;\n"
    "    accR[tid] = 0u; accG[tid] = 0u; accB[tid] = 0u;\n"
    "}\n"
    "kernel void fx_swarm_draw(device const SwarmParticle *pt [[buffer(0)]],\n"
    "                          device atomic_uint *accR [[buffer(1)]],\n"
    "                          device atomic_uint *accG [[buffer(2)]],\n"
    "                          device atomic_uint *accB [[buffer(3)]],\n"
    "                          constant SwarmDrawP &p [[buffer(4)]],\n"
    "                          uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.n) return;\n"
    "    SwarmParticle q = pt[tid];\n"
    "    if (!q.alive) return;\n"
    "    float c = 255.0f * 1.0f * (0.35f + 0.65f * q.tone) * q.alpha;\n"
    "    float r = p.r;\n"
    "    if (p.shape == 0) {\n"
    "        int xa = (int)(q.x - r) - 1; int xb = (int)(q.x + r) + 1;\n"
    "        int ya = (int)(q.y - r) - 1; int yb = (int)(q.y + r) + 1;\n"
    "        if (xa < 0) xa = 0; if (ya < 0) ya = 0;\n"
    "        if (xb >= p.w) xb = p.w - 1; if (yb >= p.h) yb = p.h - 1;\n"
    "        if (xa > xb || ya > yb) return;\n"
    "        for (int sy = ya; sy <= yb; sy++) {\n"
    "            float ey = ((float)sy + 0.5f - q.y) / r; float ey2 = ey * ey;\n"
    "            for (int sx = xa; sx <= xb; sx++) {\n"
    "                float ex = ((float)sx + 0.5f - q.x) / r;\n"
    "                float d2 = ex * ex + ey2;\n"
    "                if (d2 >= 1.0f) continue;\n"
    "                int add = (int)(c * (1.0f - d2) + 0.5f);\n"
    "                if (add == 0) continue;\n"
    "                uint idx = (uint)sy * (uint)p.w + (uint)sx;\n"
    "                atomic_fetch_add_explicit(accR + idx, (uint)add, memory_order_relaxed);\n"
    "                atomic_fetch_add_explicit(accG + idx, (uint)add, memory_order_relaxed);\n"
    "                atomic_fetch_add_explicit(accB + idx, (uint)add, memory_order_relaxed);\n"
    "            }\n"
    "        }\n"
    "        return;\n"
    "    }\n"
    "    if (p.shape < 1 || p.shape > 3) return;\n"
    "    float lx, ly;\n"
    "    if (p.shape == 2) { lx = r; ly = r; } else { lx = fma(r, 3.0f, 0.0f); ly = fma(r, 0.5f, 0.0f); }\n"
    "    float ext = max(lx, ly);\n"
    "    int xa = (int)(q.x - ext) - 1; int xb = (int)(q.x + ext) + 1;\n"
    "    int ya = (int)(q.y - ext) - 1; int yb = (int)(q.y + ext) + 1;\n"
    "    if (xa < 0) xa = 0; if (ya < 0) ya = 0;\n"
    "    if (xb >= p.w) xb = p.w - 1; if (yb >= p.h) yb = p.h - 1;\n"
    "    if (xa > xb || ya > yb) return;\n"
    "    for (int sy = ya; sy <= yb; sy++) {\n"
    "        for (int sx = xa; sx <= xb; sx++) {\n"
    "            float dx = ((float)sx + 0.5f) - q.x;\n"
    "            float dy = ((float)sy + 0.5f) - q.y;\n"
    "            float u = fma(dx, q.ca, fma(dy, q.sa, 0.0f));\n"
    "            float v = fma(dy, q.ca, fma(-dx, q.sa, 0.0f));\n"
    "            float m;\n"
    "            if (p.shape == 2) {\n"
    "                float ex = dx / r; float ey = dy / r;\n"
    "                float d2 = fma(ex, ex, fma(ey, ey, 0.0f));\n"
    "                if (d2 >= 1.0f || d2 <= 0.36f) continue;\n"
    "                m = fma(fma(d2 - 0.36f, 1.0f - d2, 0.0f), 9.765625f, 0.0f);\n"
    "            } else if (p.shape == 1) {\n"
    "                float eu = u / lx; float ev = v / ly;\n"
    "                float d2 = fma(eu, eu, fma(ev, ev, 0.0f));\n"
    "                if (d2 >= 1.0f) continue;\n"
    "                m = 1.0f - d2;\n"
    "            } else {\n"
    "                float eu = u / lx; float ev = v / ly;\n"
    "                float d2a = fma(eu, eu, fma(ev, ev, 0.0f));\n"
    "                float mA = (d2a < 1.0f) ? 1.0f - d2a : 0.0f;\n"
    "                float eu2 = v / lx; float ev2 = u / ly;\n"
    "                float d2b = fma(eu2, eu2, fma(ev2, ev2, 0.0f));\n"
    "                float mB = (d2b < 1.0f) ? 1.0f - d2b : 0.0f;\n"
    "                m = max(mA, mB);\n"
    "                if (m <= 0.0f) continue;\n"
    "            }\n"
    "            int add = (int)fma(c, m, 0.5f);\n"
    "            if (add == 0) continue;\n"
    "            uint idx = (uint)sy * (uint)p.w + (uint)sx;\n"
    "            atomic_fetch_add_explicit(accR + idx, (uint)add, memory_order_relaxed);\n"
    "            atomic_fetch_add_explicit(accG + idx, (uint)add, memory_order_relaxed);\n"
    "            atomic_fetch_add_explicit(accB + idx, (uint)add, memory_order_relaxed);\n"
    "        }\n"
    "    }\n"
    "}\n"
    "kernel void fx_swarm_compose(device const uint *accR [[buffer(0)]],\n"
    "                             device const uint *accG [[buffer(1)]],\n"
    "                             device const uint *accB [[buffer(2)]],\n"
    "                             device uint8_t *out [[buffer(3)]],\n"
    "                             constant SwarmClearP &p [[buffer(4)]],\n"
    "                             uint tid [[thread_position_in_grid]]) {\n"
    "    if ((int)tid >= p.n) return;\n"
    "    int i3 = (int)tid * 3;\n"
    "    out[i3] = (uint8_t)min(255u, accR[tid]);\n"
    "    out[i3 + 1] = (uint8_t)min(255u, accG[tid]);\n"
    "    out[i3 + 2] = (uint8_t)min(255u, accB[tid]);\n"
    "}\n";
}

static void *g_pipe = NULL;
static void *g_pipe_composite = NULL;
static void *g_pipe_update = NULL;
static void *g_pipe_streak = NULL;
static void *g_pipe_sw_luma = NULL;
static void *g_pipe_sw_half = NULL;
static void *g_pipe_sw_sobel = NULL;
static void *g_pipe_sw_blur_h = NULL;
static void *g_pipe_sw_blur_v = NULL;
static void *g_pipe_sw_angle = NULL;
static void *g_pipe_sw_clear_int = NULL;
static void *g_pipe_sw_motion = NULL;
static void *g_pipe_sw_move = NULL;
static void *g_pipe_sw_births = NULL;
static void *g_pipe_sw_clear_acc = NULL;
static void *g_pipe_sw_draw = NULL;
static void *g_pipe_sw_compose = NULL;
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
    rc |= fx_common_make_pipeline(library, "fx_swarm_luma", &g_pipe_sw_luma);
    rc |= fx_common_make_pipeline(library, "fx_swarm_half", &g_pipe_sw_half);
    rc |= fx_common_make_pipeline(library, "fx_swarm_sobel", &g_pipe_sw_sobel);
    rc |= fx_common_make_pipeline(library, "fx_swarm_blur_h", &g_pipe_sw_blur_h);
    rc |= fx_common_make_pipeline(library, "fx_swarm_blur_v", &g_pipe_sw_blur_v);
    rc |= fx_common_make_pipeline(library, "fx_swarm_angle", &g_pipe_sw_angle);
    rc |= fx_common_make_pipeline(library, "fx_swarm_clear_int", &g_pipe_sw_clear_int);
    rc |= fx_common_make_pipeline(library, "fx_swarm_motion", &g_pipe_sw_motion);
    rc |= fx_common_make_pipeline(library, "fx_swarm_move", &g_pipe_sw_move);
    rc |= fx_common_make_pipeline(library, "fx_swarm_births", &g_pipe_sw_births);
    rc |= fx_common_make_pipeline(library, "fx_swarm_clear_acc", &g_pipe_sw_clear_acc);
    rc |= fx_common_make_pipeline(library, "fx_swarm_draw", &g_pipe_sw_draw);
    rc |= fx_common_make_pipeline(library, "fx_swarm_compose", &g_pipe_sw_compose);
    fx_common_release(library);
    if (rc != 0) {
        fx_common_release(g_pipe); g_pipe = NULL;
        fx_common_release(g_pipe_composite); g_pipe_composite = NULL;
        fx_common_release(g_pipe_update); g_pipe_update = NULL;
        fx_common_release(g_pipe_streak); g_pipe_streak = NULL;
        fx_common_release(g_pipe_sw_luma); g_pipe_sw_luma = NULL;
        fx_common_release(g_pipe_sw_half); g_pipe_sw_half = NULL;
        fx_common_release(g_pipe_sw_sobel); g_pipe_sw_sobel = NULL;
        fx_common_release(g_pipe_sw_blur_h); g_pipe_sw_blur_h = NULL;
        fx_common_release(g_pipe_sw_blur_v); g_pipe_sw_blur_v = NULL;
        fx_common_release(g_pipe_sw_angle); g_pipe_sw_angle = NULL;
        fx_common_release(g_pipe_sw_clear_int); g_pipe_sw_clear_int = NULL;
        fx_common_release(g_pipe_sw_motion); g_pipe_sw_motion = NULL;
        fx_common_release(g_pipe_sw_move); g_pipe_sw_move = NULL;
        fx_common_release(g_pipe_sw_births); g_pipe_sw_births = NULL;
        fx_common_release(g_pipe_sw_clear_acc); g_pipe_sw_clear_acc = NULL;
        fx_common_release(g_pipe_sw_draw); g_pipe_sw_draw = NULL;
        fx_common_release(g_pipe_sw_compose); g_pipe_sw_compose = NULL;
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
    fx_common_release(g_pipe_sw_luma); g_pipe_sw_luma = NULL;
    fx_common_release(g_pipe_sw_half); g_pipe_sw_half = NULL;
    fx_common_release(g_pipe_sw_sobel); g_pipe_sw_sobel = NULL;
    fx_common_release(g_pipe_sw_blur_h); g_pipe_sw_blur_h = NULL;
    fx_common_release(g_pipe_sw_blur_v); g_pipe_sw_blur_v = NULL;
    fx_common_release(g_pipe_sw_angle); g_pipe_sw_angle = NULL;
    fx_common_release(g_pipe_sw_clear_int); g_pipe_sw_clear_int = NULL;
    fx_common_release(g_pipe_sw_motion); g_pipe_sw_motion = NULL;
    fx_common_release(g_pipe_sw_move); g_pipe_sw_move = NULL;
    fx_common_release(g_pipe_sw_births); g_pipe_sw_births = NULL;
    fx_common_release(g_pipe_sw_clear_acc); g_pipe_sw_clear_acc = NULL;
    fx_common_release(g_pipe_sw_draw); g_pipe_sw_draw = NULL;
    fx_common_release(g_pipe_sw_compose); g_pipe_sw_compose = NULL;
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

/* ---- swarm (batch 7) ---- */
#define SW_MB 8
#define SW_MR 6

struct fx_swarm {
    int w, h, w2, h2, nbx, nby, ocw, och, ocs, cap;
    int pitch, life, drift, birth;
    int frame, have_prev, cur;
    void *luma, *lumaI, *half[2], *jxx, *jxy, *jyy, *tmp, *angle;
    void *mdx, *mdy, *particles, *head, *next, *bn;
    void *accR, *accG, *accB;
    fx_swarm_particle_t *last; /* host readback of the last step */
};

/* Subject-region split: Otsu threshold of the frame's 256-bin luma
 * histogram (host-side, threshold pick only). Moved here from the
 * deleted core/dot.c when swarm became Metal-only. */
static int portal_split(const uint8_t *pixels, int width, int height, int stride,
                        int *bright)
{
    unsigned long hist[256];
    int i;
    for (i = 0; i < 256; i++)
        hist[i] = 0;
    for (int y = 0; y < height; y++) {
        const uint8_t *row = pixels + (size_t)y * (size_t)stride;
        for (int x = 0; x < width; x++) {
            const uint8_t *q = row + (size_t)x * 3;
            float luma = (0.299f * q[0] + 0.587f * q[1] + 0.114f * q[2]) / 255.0f;
            int b = (int)(luma * 256.0f);
            if (b > 255) b = 255;
            hist[b]++;
        }
    }
    unsigned long N = 0, tm = 0;
    for (i = 0; i < 256; i++) {
        N += hist[i];
        tm += hist[i] * (unsigned long)i;
    }
    unsigned long w0 = 0, m0 = 0, best = 0;
    int best_i = 128;
    for (i = 0; i < 255; i++) {
        w0 += hist[i];
        m0 += hist[i] * (unsigned long)i;
        unsigned long w1 = N - w0;
        if (w0 == 0 || w1 == 0)
            continue;
        float mu0 = (float)m0 / (float)w0;
        float mu1 = (float)(tm - m0) / (float)w1;
        float d = mu0 - mu1;
        float v = (float)w0 * (float)w1 * d * d;
        if (v > best) {
            best = v;
            best_i = i;
        }
    }
    if (bright != NULL) {
        unsigned long dark = 0;
        for (i = 0; i < best_i; i++)
            dark += hist[i];
        *bright = (dark * 2 > N) ? 1 : 0; /* minority side = subject */
    }
    return best_i;
}

fx_swarm_t *fx_swarm_new(int width, int height, const swarm_params_t *p)
{
    if (width < 32 || height < 32 || p == NULL || p->pitch < 4 || p->life < 2 ||
        p->drift < 0 || p->birth < 1 || p->birth > 100 || p->cap < 1)
        return NULL;
    if (fx_common_lock() != 0)
        return NULL;
    if (fx_stream_ensure() != 0) {
        fx_common_unlock();
        return NULL;
    }
    fx_swarm_t *s = (fx_swarm_t *)calloc(1, sizeof *s);
    if (s == NULL) {
        fx_common_unlock();
        return NULL;
    }
    s->w = width; s->h = height;
    s->w2 = width / 2; s->h2 = height / 2;
    s->pitch = p->pitch; s->life = p->life; s->drift = p->drift;
    s->birth = p->birth; s->cap = p->cap;
    s->nbx = s->w2 / SW_MB; s->nby = s->h2 / SW_MB;
    s->ocs = p->pitch;
    s->ocw = (width + s->ocs - 1) / s->ocs;
    s->och = (height + s->ocs - 1) / s->ocs;
    size_t n = (size_t)width * (size_t)height, n2 = (size_t)s->w2 * (size_t)s->h2;
    s->luma = fx_vapor_zero_buffer(n * sizeof(float));
    s->lumaI = fx_vapor_zero_buffer(n * sizeof(int));
    s->half[0] = fx_vapor_zero_buffer(n2 * sizeof(int));
    s->half[1] = fx_vapor_zero_buffer(n2 * sizeof(int));
    s->jxx = fx_vapor_zero_buffer(n * sizeof(float));
    s->jxy = fx_vapor_zero_buffer(n * sizeof(float));
    s->jyy = fx_vapor_zero_buffer(n * sizeof(float));
    s->tmp = fx_vapor_zero_buffer(n * sizeof(float));
    s->angle = fx_vapor_zero_buffer(n * sizeof(float));
    s->mdx = fx_vapor_zero_buffer((size_t)(s->nbx * s->nby) * sizeof(int));
    s->mdy = fx_vapor_zero_buffer((size_t)(s->nbx * s->nby) * sizeof(int));
    s->particles = fx_vapor_zero_buffer((size_t)s->cap * sizeof(fx_swarm_particle_t));
    s->head = fx_vapor_zero_buffer((size_t)s->ocw * (size_t)s->och * sizeof(int));
    s->next = fx_vapor_zero_buffer((size_t)s->cap * sizeof(int));
    s->accR = fx_vapor_zero_buffer(n * sizeof(uint32_t));
    s->accG = fx_vapor_zero_buffer(n * sizeof(uint32_t));
    s->accB = fx_vapor_zero_buffer(n * sizeof(uint32_t));
    s->bn = fx_common_new_buffer_bytes(bluenoise64, sizeof bluenoise64);
    s->last = (fx_swarm_particle_t *)calloc((size_t)s->cap, sizeof *s->last);
    fx_common_unlock();
    if (s->luma == NULL || s->lumaI == NULL || s->half[0] == NULL || s->half[1] == NULL ||
        s->jxx == NULL || s->jxy == NULL || s->jyy == NULL || s->tmp == NULL ||
        s->angle == NULL || s->mdx == NULL || s->mdy == NULL || s->particles == NULL ||
        s->head == NULL || s->next == NULL || s->accR == NULL || s->accG == NULL ||
        s->accB == NULL || s->bn == NULL || s->last == NULL) {
        fx_swarm_free(s);
        return NULL;
    }
    return s;
}

void fx_swarm_free(fx_swarm_t *s)
{
    if (s == NULL)
        return;
    fx_common_release(s->luma); fx_common_release(s->lumaI);
    fx_common_release(s->half[0]); fx_common_release(s->half[1]);
    fx_common_release(s->jxx); fx_common_release(s->jxy); fx_common_release(s->jyy);
    fx_common_release(s->tmp); fx_common_release(s->angle);
    fx_common_release(s->mdx); fx_common_release(s->mdy);
    fx_common_release(s->particles); fx_common_release(s->head); fx_common_release(s->next);
    fx_common_release(s->bn);
    fx_common_release(s->accR); fx_common_release(s->accG); fx_common_release(s->accB);
    free(s->last);
    free(s);
}

const fx_swarm_particle_t *fx_swarm_particles(const fx_swarm_t *s, int *n)
{
    if (n) *n = s ? s->cap : 0;
    return s ? s->last : NULL;
}

int fx_swarm_step(fx_swarm_t *s, const uint8_t *pixels, int stride,
                  uint8_t *out, int shape)
{
    if (s == NULL || pixels == NULL || out == NULL || stride < s->w * 3 ||
        shape < 0 || shape > 3)
        return -1;
    int bright = 0;
    int splitv = portal_split(pixels, s->w, s->h, stride, &bright);
    float T = (float)splitv / 256.0f;
    if (splitv <= 0) { bright = 1; T = 0.0f; }
    if (fx_common_lock() != 0)
        return -1;
    if (fx_stream_ensure() != 0) {
        fx_common_unlock();
        return -1;
    }
    size_t nbytes = (size_t)stride * (size_t)s->h;
    size_t npix = (size_t)s->w * (size_t)s->h;
    void *src = fx_common_new_buffer_bytes(pixels, nbytes);
    void *dst = fx_common_new_buffer(nbytes);
    if (src == NULL || dst == NULL) {
        fx_common_release(src); fx_common_release(dst);
        fx_common_unlock();
        return -1;
    }
    int cur = s->cur, prev = 1 - cur;
    int rc = -1;
    @autoreleasepool {
        void *cb = fx_common_command_buffer(fx_common_queue());
        void *enc = (cb != NULL) ? fx_common_compute_encoder(cb) : NULL;
        if (cb != NULL && enc != NULL) {
            id<MTLComputeCommandEncoder> e = (id<MTLComputeCommandEncoder>)enc;
            struct { int w; int h; int stride; } lp;
            lp.w = s->w; lp.h = s->h; lp.stride = stride;
            [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_luma];
            [e setBuffer:src offset:0 atIndex:0];
            [e setBuffer:s->luma offset:0 atIndex:1];
            [e setBuffer:s->lumaI offset:0 atIndex:2];
            [e setBytes:&lp length:sizeof(lp) atIndex:3];
            fx_common_dispatch_1d(enc, (unsigned int)npix, 256);
            struct { int w; int w2; int h2; } hp;
            hp.w = s->w; hp.w2 = s->w2; hp.h2 = s->h2;
            [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_half];
            [e setBuffer:s->lumaI offset:0 atIndex:0];
            [e setBuffer:s->half[cur] offset:0 atIndex:1];
            [e setBytes:&hp length:sizeof(hp) atIndex:2];
            fx_common_dispatch_1d(enc, (unsigned int)(s->w2 * s->h2), 256);
            struct { int w; int h; int radius; } fp;
            fp.w = s->w; fp.h = s->h; fp.radius = s->pitch;
            [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_sobel];
            [e setBuffer:s->luma offset:0 atIndex:0];
            [e setBuffer:s->jxx offset:0 atIndex:1];
            [e setBuffer:s->jxy offset:0 atIndex:2];
            [e setBuffer:s->jyy offset:0 atIndex:3];
            [e setBytes:&fp length:sizeof(fp) atIndex:4];
            fx_common_dispatch_1d(enc, (unsigned int)npix, 256);
            if (s->pitch > 0) {
                struct { int w; int h; int r; } bp;
                bp.w = s->w; bp.h = s->h; bp.r = s->pitch;
                void *srcs[3]; srcs[0] = s->jxx; srcs[1] = s->jxy; srcs[2] = s->jyy;
                for (int k = 0; k < 3; k++) {
                    [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_blur_h];
                    [e setBuffer:srcs[k] offset:0 atIndex:0];
                    [e setBuffer:s->tmp offset:0 atIndex:1];
                    [e setBytes:&bp length:sizeof(bp) atIndex:2];
                    fx_common_dispatch_1d(enc, (unsigned int)s->h, 256);
                    [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_blur_v];
                    [e setBuffer:s->tmp offset:0 atIndex:0];
                    [e setBuffer:srcs[k] offset:0 atIndex:1];
                    [e setBytes:&bp length:sizeof(bp) atIndex:2];
                    fx_common_dispatch_1d(enc, (unsigned int)s->w, 256);
                }
            }
            [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_angle];
            [e setBuffer:s->jxx offset:0 atIndex:0];
            [e setBuffer:s->jxy offset:0 atIndex:1];
            [e setBuffer:s->jyy offset:0 atIndex:2];
            [e setBuffer:s->angle offset:0 atIndex:3];
            [e setBytes:&fp length:sizeof(fp) atIndex:4];
            fx_common_dispatch_1d(enc, (unsigned int)npix, 256);
            if (s->have_prev) {
                struct { int w2; int h2; int block; int range; int nbx; int nby; } mp;
                mp.w2 = s->w2; mp.h2 = s->h2; mp.block = SW_MB; mp.range = SW_MR;
                mp.nbx = s->nbx; mp.nby = s->nby;
                [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_motion];
                [e setBuffer:s->half[prev] offset:0 atIndex:0];
                [e setBuffer:s->half[cur] offset:0 atIndex:1];
                [e setBuffer:s->mdx offset:0 atIndex:2];
                [e setBuffer:s->mdy offset:0 atIndex:3];
                [e setBytes:&mp length:sizeof(mp) atIndex:4];
                fx_common_dispatch_1d(enc, (unsigned int)(s->nbx * s->nby), 256);
            } else {
                struct { int n; } cp;
                cp.n = s->nbx * s->nby;
                [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_clear_int];
                [e setBuffer:s->mdx offset:0 atIndex:0];
                [e setBytes:&cp length:sizeof(cp) atIndex:1];
                fx_common_dispatch_1d(enc, (unsigned int)cp.n, 256);
                [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_clear_int];
                [e setBuffer:s->mdy offset:0 atIndex:0];
                [e setBytes:&cp length:sizeof(cp) atIndex:1];
                fx_common_dispatch_1d(enc, (unsigned int)cp.n, 256);
            }
            struct { int w; int h; int nbx; int nby; int block2; int cap; int bright; float T; float drift; } mv;
            mv.w = s->w; mv.h = s->h; mv.nbx = s->nbx; mv.nby = s->nby;
            mv.block2 = 2 * SW_MB; mv.cap = s->cap; mv.bright = bright;
            mv.T = T; mv.drift = (float)s->drift * 0.02f;
            [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_move];
            [e setBuffer:s->particles offset:0 atIndex:0];
            [e setBuffer:s->luma offset:0 atIndex:1];
            [e setBuffer:s->angle offset:0 atIndex:2];
            [e setBuffer:s->mdx offset:0 atIndex:3];
            [e setBuffer:s->mdy offset:0 atIndex:4];
            [e setBytes:&mv length:sizeof(mv) atIndex:5];
            fx_common_dispatch_1d(enc, (unsigned int)s->cap, 256);
            struct { int w; int h; int cap; int ocw; int och; int ocs; int nbx; int nby; int block2; int pitch; int life; int birth; int site; int frame; int bright; float T; float birth01; float near; } bp2;
            bp2.w = s->w; bp2.h = s->h; bp2.cap = s->cap;
            bp2.ocw = s->ocw; bp2.och = s->och; bp2.ocs = s->ocs;
            bp2.nbx = s->nbx; bp2.nby = s->nby; bp2.block2 = 2 * SW_MB;
            bp2.pitch = s->pitch; bp2.life = s->life; bp2.birth = s->birth;
            bp2.site = (s->pitch / 2 > 1) ? s->pitch / 2 : 1;
            bp2.frame = s->frame; bp2.bright = bright;
            bp2.T = T; bp2.birth01 = (float)s->birth * 0.01f;
            bp2.near = 0.7f * (float)s->pitch;
            [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_births];
            [e setBuffer:s->particles offset:0 atIndex:0];
            [e setBuffer:s->luma offset:0 atIndex:1];
            [e setBuffer:s->angle offset:0 atIndex:2];
            [e setBuffer:s->mdx offset:0 atIndex:3];
            [e setBuffer:s->mdy offset:0 atIndex:4];
            [e setBuffer:s->head offset:0 atIndex:5];
            [e setBuffer:s->next offset:0 atIndex:6];
            [e setBuffer:s->bn offset:0 atIndex:7];
            [e setBytes:&bp2 length:sizeof(bp2) atIndex:8];
            fx_common_dispatch_1d(enc, 1, 1);
            struct { int n; } ap;
            ap.n = (int)npix;
            [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_clear_acc];
            [e setBuffer:s->accR offset:0 atIndex:0];
            [e setBuffer:s->accG offset:0 atIndex:1];
            [e setBuffer:s->accB offset:0 atIndex:2];
            [e setBytes:&ap length:sizeof(ap) atIndex:3];
            fx_common_dispatch_1d(enc, (unsigned int)npix, 256);
            struct { int n; int w; int h; int shape; float r; } dp;
            dp.n = s->cap; dp.w = s->w; dp.h = s->h; dp.shape = shape;
            dp.r = (float)s->pitch * 0.4f;
            [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_draw];
            [e setBuffer:s->particles offset:0 atIndex:0];
            [e setBuffer:s->accR offset:0 atIndex:1];
            [e setBuffer:s->accG offset:0 atIndex:2];
            [e setBuffer:s->accB offset:0 atIndex:3];
            [e setBytes:&dp length:sizeof(dp) atIndex:4];
            fx_common_dispatch_1d(enc, (unsigned int)s->cap, 256);
            [e setComputePipelineState:(id<MTLComputePipelineState>)g_pipe_sw_compose];
            [e setBuffer:s->accR offset:0 atIndex:0];
            [e setBuffer:s->accG offset:0 atIndex:1];
            [e setBuffer:s->accB offset:0 atIndex:2];
            [e setBuffer:dst offset:0 atIndex:3];
            [e setBytes:&ap length:sizeof(ap) atIndex:4];
            fx_common_dispatch_1d(enc, (unsigned int)npix, 256);
            fx_common_end_encoding(enc);
            rc = fx_common_commit_wait(cb);
        }
        if (rc == 0) {
            const void *contents = fx_common_buffer_contents(dst);
            const void *pcontents = fx_common_buffer_contents(s->particles);
            if (contents == NULL || pcontents == NULL) {
                rc = -1;
            } else {
                memcpy(out, contents, nbytes);
                memcpy(s->last, pcontents, (size_t)s->cap * sizeof *s->last);
            }
        }
    }
    fx_common_release(src);
    fx_common_release(dst);
    if (rc == 0) {
        s->cur = prev;
        s->have_prev = 1;
        s->frame++;
    }
    fx_common_unlock();
    return rc;
}
