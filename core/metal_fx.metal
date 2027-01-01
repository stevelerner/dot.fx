#include <metal_stdlib>
using namespace metal;
/* ---- dotpipe --look (Metal only): float4 frame buffers ---- */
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
kernel void look_trail_mix(device const float4 *cur [[buffer(0)]], device const float4 *blur [[buffer(1)]], device float4 *state [[buffer(2)]], device float4 *dst [[buffer(3)]], constant LookP &p [[buffer(4)]], uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)(p.w * p.h)) return;
    float3 c = cur[tid].rgb;
    float3 b = blur[tid].rgb;
    float y = dot(b, float3(0.3f, 0.6f, 0.1f));
    float mx = max(b.x, max(b.y, b.z));
    float3 hue = mx > 0.0f ? (b / mx) * (b / mx) : float3(1.0f);
    float4 now = float4(c * hue, y);
    float4 s = (p.i0 == 1) ? now : max(now, state[tid] * p.p[TR_KEEP]);
    state[tid] = s;
    float k = clamp((s.w - y - 14.0f) * 1.5f / 90.0f, 0.0f, 1.0f) * p.p[TR_LEVEL];
    dst[tid] = float4(max(c, s.rgb * k), cur[tid].w);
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
    case LOOK_STAGE_COLOR: { /* color: recolour by hue, c in 0..255 */
        float mx = max(c.x, max(c.y, c.z));
        float mn = min(c.x, min(c.y, c.z));
        float d = (mx - mn) * p.p[CO_SAT];
        float h = p.p[CO_HUE] / 60.0f;
        float ns[3] = { 5.0f, 3.0f, 1.0f };
        float out[3];
        for (int ch = 0; ch < 3; ch++) {
            float k = fmod(ns[ch] + h, 6.0f);
            out[ch] = mx - d * clamp(min(k, 4.0f - k), 0.0f, 1.0f);
        }
        dst[tid] = float4(out[0], out[1], out[2], c.w);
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