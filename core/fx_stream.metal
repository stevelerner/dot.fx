#include <metal_stdlib>
using namespace metal;
kernel void fx_stream_identity(device const uint8_t *src [[buffer(0)]],
                               device uint8_t *dst [[buffer(1)]],
                               constant int &n [[buffer(2)]],
                               uint tid [[thread_position_in_grid]]) {
    if ((int)tid < n) dst[tid] = src[tid];
}
struct VaporCompP { int faint; };
kernel void fx_vapor_composite(device const uint8_t *px [[buffer(0)]],
                               device const uint8_t *ghost [[buffer(1)]],
                               device uint8_t *out [[buffer(2)]],
                               constant VaporCompP &p [[buffer(3)]],
                               uint tid [[thread_position_in_grid]]) {
    /* n is encoded in the dispatch count; guard via ghost length
     * is unnecessary: host dispatches exactly nbytes threads. */
    int d = (int)ghost[tid] - (int)px[tid];
    out[tid] = uint8_t((uint32_t)px[tid] + (uint32_t)(d > 0 ? d * p.faint / 100 : 0));
}
struct VaporUpdP { int w; int h; int decay; };
kernel void fx_vapor_update(device const uint8_t *px [[buffer(0)]],
                            device const uint8_t *trail_old [[buffer(1)]],
                            device const uint8_t *prev_old [[buffer(2)]],
                            device uint8_t *trail_new [[buffer(3)]],
                            device uint8_t *prev_new [[buffer(4)]],
                            constant VaporUpdP &p [[buffer(5)]],
                            uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.w * p.h) return;
    int x = (int)tid % p.w;
    int y = (int)tid / p.w;
    int i = (y * p.w + x) * 3;
    int lateral = (x > 0 && (prev_old[i - 3] > 0 || prev_old[i - 2] > 0 || prev_old[i - 1] > 0))
               || (x < p.w - 1 && (prev_old[i + 3] > 0 || prev_old[i + 4] > 0 || prev_old[i + 5] > 0));
    for (int c = 0; c < 3; c++) {
        int j = i + c;
        int t = (int)trail_old[j] * p.decay / 100;
        int d = (int)px[j] - (int)prev_old[j];
        if (d > 0 && lateral && d > t) t = d;
        prev_new[j] = px[j];
        trail_new[j] = uint8_t(t);
    }
}
struct VaporStreakP { int w; int h; int streak; int dir; };
kernel void fx_vapor_streak(device const uint8_t *src [[buffer(0)]],
                            device uint8_t *dst [[buffer(1)]],
                            device uint8_t *scratch [[buffer(2)]],
                            constant VaporStreakP &p [[buffer(3)]],
                            uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= (uint)p.h) return;
    int y = (int)tid;
    device const uint8_t *row = src + (size_t)y * (size_t)p.w * 3;
    device uint8_t *g = dst + (size_t)y * (size_t)p.w * 3;
    device uint8_t *t = scratch + (size_t)y * (size_t)p.w * 3;
    for (int c = 0; c < 3; c++) {
        if (p.dir == 0 || p.dir == 1) {
            for (int x = 0; x < p.w; x++) {
                int v = (x > 0) ? (int)g[(x - 1) * 3 + c] * p.streak / 100 : 0;
                int s = (int)row[x * 3 + c];
                g[x * 3 + c] = uint8_t(v > s ? v : s);
            }
        }
        if (p.dir == 0 || p.dir == 2) {
            for (int x = 0; x < p.w; x++) t[x * 3 + c] = row[x * 3 + c];
            for (int x = p.w - 1; x >= 0; x--) {
                int v = (x < p.w - 1) ? (int)t[(x + 1) * 3 + c] * p.streak / 100 : 0;
                if (v > (int)t[x * 3 + c]) t[x * 3 + c] = uint8_t(v);
            }
            if (p.dir == 0) {
                for (int x = 0; x < p.w; x++)
                    if (t[x * 3 + c] > g[x * 3 + c]) g[x * 3 + c] = t[x * 3 + c];
            } else {
                for (int x = 0; x < p.w; x++) g[x * 3 + c] = t[x * 3 + c];
            }
        }
    }
}
/* ---- swarm (batch 7) ---- */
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
int clampi_sw(int v, int lo, int hi) { return (v < lo) ? lo : ((v > hi) ? hi : v); }
int iabs_sw(int v) { return (v < 0) ? -v : v; }
struct SwarmLumaP { int w; int h; int stride; };
struct SwarmHalfP { int w; int w2; int h2; };
struct SwarmFlowP { int w; int h; int radius; };
struct SwarmBlurP { int w; int h; int r; };
struct SwarmMotionP { int w2; int h2; int block; int range; int nbx; int nby; };
struct SwarmClearP { int n; };
struct SwarmMoveP { int w; int h; int nbx; int nby; int block2; int cap; int bright; float T; float drift; };
struct SwarmBirthP { int w; int h; int cap; int ocw; int och; int ocs; int nbx; int nby; int block2; int pitch; int life; int birth; int site; int frame; int bright; float T; float birth01; float near; };
struct SwarmParticle { float x; float y; float vx; float vy; float ca; float sa; float tone; float alpha; int age; int life; int off; int alive; };
struct SwarmDrawP { int n; int w; int h; int shape; float r; };
kernel void fx_swarm_luma(device const uint8_t *px [[buffer(0)]],
                          device float *luma [[buffer(1)]],
                          device int *lumaI [[buffer(2)]],
                          constant SwarmLumaP &p [[buffer(3)]],
                          uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.w * p.h) return;
    int x = (int)(tid % (uint)p.w); int y = (int)(tid / (uint)p.w);
    int i = y * p.stride + x * 3;
    luma[tid] = fx_div(fma(0.114f, float(px[i + 2]), fma(0.299f, float(px[i]), 0.587f * float(px[i + 1]))), 255.0f);
    lumaI[tid] = (299 * (int)px[i] + 587 * (int)px[i + 1] + 114 * (int)px[i + 2]) * 256 / 1000;
}
kernel void fx_swarm_half(device const int *lumaI [[buffer(0)]],
                          device int *dst [[buffer(1)]],
                          constant SwarmHalfP &p [[buffer(2)]],
                          uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.w2 * p.h2) return;
    int x = (int)(tid % (uint)p.w2); int y = (int)(tid / (uint)p.w2);
    int b = (2 * y) * p.w + 2 * x;
    dst[tid] = (lumaI[b] + lumaI[b + 1] + lumaI[b + p.w] + lumaI[b + p.w + 1]) / 4;
}
kernel void fx_swarm_sobel(device const float *luma [[buffer(0)]],
                           device float *jxx [[buffer(1)]],
                           device float *jxy [[buffer(2)]],
                           device float *jyy [[buffer(3)]],
                           constant SwarmFlowP &p [[buffer(4)]],
                           uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.w * p.h) return;
    int x = (int)(tid % (uint)p.w); int y = (int)(tid / (uint)p.w);
    int ym = (y > 0) ? y - 1 : 0; int yp = (y + 1 < p.h) ? y + 1 : p.h - 1;
    int xm = (x > 0) ? x - 1 : 0; int xp = (x + 1 < p.w) ? x + 1 : p.w - 1;
    float gx = ((luma[ym * p.w + xp] + fma(2.0f, luma[y * p.w + xp], 0.0f)) + luma[yp * p.w + xp]) - ((luma[ym * p.w + xm] + fma(2.0f, luma[y * p.w + xm], 0.0f)) + luma[yp * p.w + xm]);
    float gy = ((luma[yp * p.w + xm] + fma(2.0f, luma[yp * p.w + x], 0.0f)) + luma[yp * p.w + xp]) - ((luma[ym * p.w + xm] + fma(2.0f, luma[ym * p.w + x], 0.0f)) + luma[ym * p.w + xp]);
    jxx[tid] = fma(gx, gx, 0.0f); jxy[tid] = fma(gx, gy, 0.0f); jyy[tid] = fma(gy, gy, 0.0f);
}
kernel void fx_swarm_blur_h(device const float *src [[buffer(0)]],
                            device float *dst [[buffer(1)]],
                            constant SwarmBlurP &p [[buffer(2)]],
                            uint row [[thread_position_in_grid]]) {
    if ((int)row >= p.h) return;
    float denom = (float)(2 * p.r + 1);
    for (int x = 0; x < p.w; x++) {
        float sum = 0.0f;
        for (int k = -p.r; k <= p.r; k++) sum += src[(int)row * p.w + clampi_sw(x + k, 0, p.w - 1)];
        dst[(int)row * p.w + x] = fx_div(sum, denom);
    }
}
kernel void fx_swarm_blur_v(device const float *src [[buffer(0)]],
                            device float *dst [[buffer(1)]],
                            constant SwarmBlurP &p [[buffer(2)]],
                            uint col [[thread_position_in_grid]]) {
    if ((int)col >= p.w) return;
    float denom = (float)(2 * p.r + 1);
    for (int y = 0; y < p.h; y++) {
        float sum = 0.0f;
        for (int k = -p.r; k <= p.r; k++) sum += src[clampi_sw(y + k, 0, p.h - 1) * p.w + (int)col];
        dst[y * p.w + (int)col] = fx_div(sum, denom);
    }
}
kernel void fx_swarm_angle(device const float *jxx [[buffer(0)]],
                           device const float *jxy [[buffer(1)]],
                           device const float *jyy [[buffer(2)]],
                           device float *angle [[buffer(3)]],
                           constant SwarmFlowP &p [[buffer(4)]],
                           uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.w * p.h) return;
    float trace = jxx[tid] + jyy[tid];
    if (trace < 1e-12f) { angle[tid] = 0.0f; return; }
    float theta = 0.5f * atan2(fma(2.0f, jxy[tid], 0.0f), jxx[tid] - jyy[tid]);
    float a = theta + fma(3.14159265f, 0.5f, 0.0f);
    a = fmod(a, 3.14159265f);
    if (a < 0.0f) a += 3.14159265f;
    if (a >= 3.14159265f) a = 0.0f;
    angle[tid] = a;
}
kernel void fx_swarm_clear_int(device int *dst [[buffer(0)]],
                               constant SwarmClearP &p [[buffer(1)]],
                               uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.n) return;
    dst[tid] = 0;
}
kernel void fx_swarm_motion(device const int *prev [[buffer(0)]],
                            device const int *cur [[buffer(1)]],
                            device int *mdx [[buffer(2)]],
                            device int *mdy [[buffer(3)]],
                            constant SwarmMotionP &p [[buffer(4)]],
                            uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.nbx * p.nby) return;
    int bx = (int)(tid % (uint)p.nbx); int by = (int)(tid / (uint)p.nbx);
    int x0 = bx * p.block; int y0 = by * p.block;
    int best_dx = 0, best_dy = 0, best_sad = 0; bool have = false;
    for (int dy = -p.range; dy <= p.range; dy++) {
        for (int dx = -p.range; dx <= p.range; dx++) {
            int sad = 0;
            for (int yy = 0; yy < p.block; yy++) {
                int y = y0 + yy;
                int py = clampi_sw(y - dy, 0, p.h2 - 1);
                for (int xx = 0; xx < p.block; xx++) {
                    int x = x0 + xx;
                    int px = clampi_sw(x - dx, 0, p.w2 - 1);
                    int d = cur[y * p.w2 + x] - prev[py * p.w2 + px];
                    sad += iabs_sw(d);
                }
            }
            bool better = false;
            if (!have || sad < best_sad) better = true;
            else if (sad == best_sad) {
                int cand = iabs_sw(dx) + iabs_sw(dy);
                int best = iabs_sw(best_dx) + iabs_sw(best_dy);
                if (cand != best) better = cand < best;
                else if (dy != best_dy) better = dy < best_dy;
                else better = dx < best_dx;
            }
            if (better) { best_sad = sad; best_dx = dx; best_dy = dy; have = true; }
        }
    }
    mdx[tid] = best_dx; mdy[tid] = best_dy;
}
kernel void fx_swarm_move(device SwarmParticle *pt [[buffer(0)]],
                          device const float *luma [[buffer(1)]],
                          device const float *angle [[buffer(2)]],
                          device const int *mdx [[buffer(3)]],
                          device const int *mdy [[buffer(4)]],
                          constant SwarmMoveP &p [[buffer(5)]],
                          uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.cap) return;
    SwarmParticle q = pt[tid];
    if (!q.alive) return;
    int bx = clampi_sw((int)q.x / p.block2, 0, p.nbx - 1);
    int by = clampi_sw((int)q.y / p.block2, 0, p.nby - 1);
    float mvx = 2.0f * (float)mdx[by * p.nbx + bx];
    float mvy = 2.0f * (float)mdy[by * p.nbx + bx];
    q.vx = 0.6f * q.vx + 0.4f * mvx;
    q.vy = 0.6f * q.vy + 0.4f * mvy;
    q.x += q.vx + p.drift * q.ca;
    q.y += q.vy + p.drift * q.sa;
    if (q.x < 0.0f || q.y < 0.0f || q.x >= (float)p.w || q.y >= (float)p.h) { q.alive = 0; pt[tid] = q; return; }
    int idx = clampi_sw((int)q.y, 0, p.h - 1) * p.w + clampi_sw((int)q.x, 0, p.w - 1);
    float L = luma[idx];
    q.tone = 0.8f * q.tone + 0.2f * L;
    float a = angle[idx];
    q.ca = cos(a); q.sa = sin(a);
    int fade = q.life / 5; if (fade < 4) fade = 4;
    bool subj = p.bright ? (L > p.T) : (L < p.T);
    q.off = subj ? 0 : q.off + 1;
    if (q.off >= 3 && q.life - q.age > fade) q.life = q.age + fade;
    q.age++;
    if (q.age >= q.life) { q.alive = 0; pt[tid] = q; return; }
    float fin = clamp(float(q.age) / 6.0f, 0.0f, 1.0f);
    float fout = clamp(float(q.life - q.age) / float(fade), 0.0f, 1.0f);
    q.alpha = fin * fout;
    pt[tid] = q;
}
kernel void fx_swarm_births(device SwarmParticle *pt [[buffer(0)]],
                            device const float *luma [[buffer(1)]],
                            device const float *angle [[buffer(2)]],
                            device const int *mdx [[buffer(3)]],
                            device const int *mdy [[buffer(4)]],
                            device int *head [[buffer(5)]],
                            device int *next [[buffer(6)]],
                            device const uint16_t *bn [[buffer(7)]],
                            constant SwarmBirthP &p [[buffer(8)]],
                            uint tid [[thread_position_in_grid]]) {
    if (tid != 0u) return;
    for (int c = 0; c < p.ocw * p.och; c++) head[c] = -1;
    for (int k = 0; k < p.cap; k++) {
        if (!pt[k].alive) continue;
        int cx = clampi_sw((int)(pt[k].x / (float)p.ocs), 0, p.ocw - 1);
        int cy = clampi_sw((int)(pt[k].y / (float)p.ocs), 0, p.och - 1);
        next[k] = head[cy * p.ocw + cx];
        head[cy * p.ocw + cx] = k;
    }
    int slot = 0;
    for (int j = 0; j * p.site < p.h; j++) {
        for (int i = 0; i * p.site < p.w; i++) {
            float x = (float)(i * p.site) + 0.5f * (float)p.site;
            float y = (float)(j * p.site) + 0.5f * (float)p.site;
            if (x >= (float)p.w || y >= (float)p.h) continue;
            int idx = clampi_sw((int)y, 0, p.h - 1) * p.w + clampi_sw((int)x, 0, p.w - 1);
            float L = luma[idx];
            bool subj = p.bright ? (L > p.T) : (L < p.T);
            if (!subj) continue;
            int rank = (int)bn[(j & 63) * 64 + (i & 63)];
            if ((float)rank >= 1024.0f * (0.15f + 0.85f * L)) continue;
            if (fx_rand01(0x5A1A4Du, (uint)p.frame, (uint)i, (uint)j) >= p.birth01) continue;
            int cx = clampi_sw((int)(x / (float)p.ocs), 0, p.ocw - 1);
            int cy = clampi_sw((int)(y / (float)p.ocs), 0, p.och - 1);
            float r2 = p.near * p.near;
            bool crowded = false;
            for (int jj = cy - 1; jj <= cy + 1 && !crowded; jj++) {
                if (jj < 0 || jj >= p.och) continue;
                for (int ii = cx - 1; ii <= cx + 1 && !crowded; ii++) {
                    if (ii < 0 || ii >= p.ocw) continue;
                    for (int k = head[jj * p.ocw + ii]; k >= 0; k = next[k]) {
                        float dx = pt[k].x - x; float dy = pt[k].y - y;
                        if (dx * dx + dy * dy < r2) { crowded = true; break; }
                    }
                }
            }
            if (crowded) continue;
            while (slot < p.cap && pt[slot].alive) slot++;
            if (slot >= p.cap) return;
            SwarmParticle q; q.x = 0.0f; q.y = 0.0f; q.vx = 0.0f; q.vy = 0.0f; q.ca = 0.0f; q.sa = 0.0f; q.tone = 0.0f; q.alpha = 0.0f; q.age = 0; q.life = 0; q.off = 0; q.alive = 0;
            q.x = x; q.y = y;
            int bx = clampi_sw((int)x / p.block2, 0, p.nbx - 1);
            int by = clampi_sw((int)y / p.block2, 0, p.nby - 1);
            q.vx = 2.0f * (float)mdx[by * p.nbx + bx];
            q.vy = 2.0f * (float)mdy[by * p.nbx + bx];
            float a = angle[idx]; q.ca = cos(a); q.sa = sin(a);
            q.tone = L;
            float jit = fx_rand01(0x11FE5u, (uint)p.frame, (uint)slot, 7u);
            q.life = (int)((float)p.life * (0.75f + 0.5f * jit));
            if (q.life < 2) q.life = 2;
            q.alive = 1; q.alpha = 0.0f;
            pt[slot] = q;
            next[slot] = head[cy * p.ocw + cx];
            head[cy * p.ocw + cx] = slot;
        }
    }
}
kernel void fx_swarm_clear_acc(device uint *accR [[buffer(0)]],
                               device uint *accG [[buffer(1)]],
                               device uint *accB [[buffer(2)]],
                               constant SwarmClearP &p [[buffer(3)]],
                               uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.n) return;
    accR[tid] = 0u; accG[tid] = 0u; accB[tid] = 0u;
}
kernel void fx_swarm_draw(device const SwarmParticle *pt [[buffer(0)]],
                          device atomic_uint *accR [[buffer(1)]],
                          device atomic_uint *accG [[buffer(2)]],
                          device atomic_uint *accB [[buffer(3)]],
                          constant SwarmDrawP &p [[buffer(4)]],
                          uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.n) return;
    SwarmParticle q = pt[tid];
    if (!q.alive) return;
    float c = 255.0f * 1.0f * (0.35f + 0.65f * q.tone) * q.alpha;
    float r = p.r;
    if (p.shape == 0) {
        int xa = (int)(q.x - r) - 1; int xb = (int)(q.x + r) + 1;
        int ya = (int)(q.y - r) - 1; int yb = (int)(q.y + r) + 1;
        if (xa < 0) xa = 0; if (ya < 0) ya = 0;
        if (xb >= p.w) xb = p.w - 1; if (yb >= p.h) yb = p.h - 1;
        if (xa > xb || ya > yb) return;
        for (int sy = ya; sy <= yb; sy++) {
            float ey = ((float)sy + 0.5f - q.y) / r; float ey2 = ey * ey;
            for (int sx = xa; sx <= xb; sx++) {
                float ex = ((float)sx + 0.5f - q.x) / r;
                float d2 = ex * ex + ey2;
                if (d2 >= 1.0f) continue;
                int add = (int)(c * (1.0f - d2) + 0.5f);
                if (add == 0) continue;
                uint idx = (uint)sy * (uint)p.w + (uint)sx;
                atomic_fetch_add_explicit(accR + idx, (uint)add, memory_order_relaxed);
                atomic_fetch_add_explicit(accG + idx, (uint)add, memory_order_relaxed);
                atomic_fetch_add_explicit(accB + idx, (uint)add, memory_order_relaxed);
            }
        }
        return;
    }
    if (p.shape < 1 || p.shape > 3) return;
    float lx, ly;
    if (p.shape == 2) { lx = r; ly = r; } else { lx = fma(r, 3.0f, 0.0f); ly = fma(r, 0.5f, 0.0f); }
    float ext = max(lx, ly);
    int xa = (int)(q.x - ext) - 1; int xb = (int)(q.x + ext) + 1;
    int ya = (int)(q.y - ext) - 1; int yb = (int)(q.y + ext) + 1;
    if (xa < 0) xa = 0; if (ya < 0) ya = 0;
    if (xb >= p.w) xb = p.w - 1; if (yb >= p.h) yb = p.h - 1;
    if (xa > xb || ya > yb) return;
    for (int sy = ya; sy <= yb; sy++) {
        for (int sx = xa; sx <= xb; sx++) {
            float dx = ((float)sx + 0.5f) - q.x;
            float dy = ((float)sy + 0.5f) - q.y;
            float u = fma(dx, q.ca, fma(dy, q.sa, 0.0f));
            float v = fma(dy, q.ca, fma(-dx, q.sa, 0.0f));
            float m;
            if (p.shape == 2) {
                float ex = dx / r; float ey = dy / r;
                float d2 = fma(ex, ex, fma(ey, ey, 0.0f));
                if (d2 >= 1.0f || d2 <= 0.36f) continue;
                m = fma(fma(d2 - 0.36f, 1.0f - d2, 0.0f), 9.765625f, 0.0f);
            } else if (p.shape == 1) {
                float eu = u / lx; float ev = v / ly;
                float d2 = fma(eu, eu, fma(ev, ev, 0.0f));
                if (d2 >= 1.0f) continue;
                m = 1.0f - d2;
            } else {
                float eu = u / lx; float ev = v / ly;
                float d2a = fma(eu, eu, fma(ev, ev, 0.0f));
                float mA = (d2a < 1.0f) ? 1.0f - d2a : 0.0f;
                float eu2 = v / lx; float ev2 = u / ly;
                float d2b = fma(eu2, eu2, fma(ev2, ev2, 0.0f));
                float mB = (d2b < 1.0f) ? 1.0f - d2b : 0.0f;
                m = max(mA, mB);
                if (m <= 0.0f) continue;
            }
            int add = (int)fma(c, m, 0.5f);
            if (add == 0) continue;
            uint idx = (uint)sy * (uint)p.w + (uint)sx;
            atomic_fetch_add_explicit(accR + idx, (uint)add, memory_order_relaxed);
            atomic_fetch_add_explicit(accG + idx, (uint)add, memory_order_relaxed);
            atomic_fetch_add_explicit(accB + idx, (uint)add, memory_order_relaxed);
        }
    }
}
kernel void fx_swarm_compose(device const uint *accR [[buffer(0)]],
                             device const uint *accG [[buffer(1)]],
                             device const uint *accB [[buffer(2)]],
                             device uint8_t *out [[buffer(3)]],
                             constant SwarmClearP &p [[buffer(4)]],
                             uint tid [[thread_position_in_grid]]) {
    if ((int)tid >= p.n) return;
    int i3 = (int)tid * 3;
    out[i3] = (uint8_t)min(255u, accR[tid]);
    out[i3 + 1] = (uint8_t)min(255u, accG[tid]);
    out[i3 + 2] = (uint8_t)min(255u, accB[tid]);
}
