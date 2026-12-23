/* flow.c — per-pixel contour orientation and coherence from the box-smoothed
 * structure tensor (Sobel gradients). Host-side only: computed once per frame
 * and shared by both backends, so there is no MSL mirror. */
#include "flow.h"

#include <math.h>
#include <stdlib.h>

static int clamp_idx(int v, int max)
{
    if (v < 0)
        return 0;
    if (v > max)
        return max;
    return v;
}

static void box_blur(float *plane, float *tmp, int w, int h, int r)
{
    double denom;
    int x;
    int y;
    int k;

    if (r <= 0)
        return;
    denom = (double)(2 * r + 1);

    for (y = 0; y < h; y++) {
        double sum = 0.0;
        for (k = -r; k <= r; k++)
            sum += plane[y * w + clamp_idx(k, w - 1)];
        for (x = 0; x < w; x++) {
            tmp[y * w + x] = (float)(sum / denom);
            if (x + 1 < w) {
                sum -= plane[y * w + clamp_idx(x - r, w - 1)];
                sum += plane[y * w + clamp_idx(x + r + 1, w - 1)];
            }
        }
    }

    for (x = 0; x < w; x++) {
        double sum = 0.0;
        for (k = -r; k <= r; k++)
            sum += tmp[clamp_idx(k, h - 1) * w + x];
        for (y = 0; y < h; y++) {
            plane[y * w + x] = (float)(sum / denom);
            if (y + 1 < h) {
                sum -= tmp[clamp_idx(y - r, h - 1) * w + x];
                sum += tmp[clamp_idx(y + r + 1, h - 1) * w + x];
            }
        }
    }
}

int flow_box_blur(float *plane, int w, int h, int radius)
{
    if (plane == NULL || w < 1 || h < 1 || radius < 0)
        return -1;
    if (radius == 0)
        return 0;
    float *tmp = (float *)malloc(sizeof(float) * (size_t)w * (size_t)h);
    if (tmp == NULL)
        return -1;
    box_blur(plane, tmp, w, h, radius);
    free(tmp);
    return 0;
}

int flow_field(const float *luma, int w, int h, int radius, float *out_angle, float *out_coh)
{
    size_t n;
    float *buf;
    float *jxx;
    float *jxy;
    float *jyy;
    float *tmp;
    int x;
    int y;
    size_t i;

    if (luma == NULL || out_angle == NULL || out_coh == NULL ||
        w < 3 || h < 3 || radius < 0)
        return -1;

    n = (size_t)w * (size_t)h;
    buf = (float *)malloc(sizeof(float) * 4 * n);
    if (buf == NULL)
        return -1;
    jxx = buf;
    jxy = buf + n;
    jyy = buf + 2 * n;
    tmp = buf + 3 * n;

    for (y = 0; y < h; y++) {
        int ym = y > 0 ? y - 1 : 0;
        int yp = y + 1 < h ? y + 1 : h - 1;
        for (x = 0; x < w; x++) {
            int xm = x > 0 ? x - 1 : 0;
            int xp = x + 1 < w ? x + 1 : w - 1;
            float gx = (luma[ym * w + xp] + 2.0f * luma[y * w + xp] + luma[yp * w + xp]) -
                       (luma[ym * w + xm] + 2.0f * luma[y * w + xm] + luma[yp * w + xm]);
            float gy = (luma[yp * w + xm] + 2.0f * luma[yp * w + x] + luma[yp * w + xp]) -
                       (luma[ym * w + xm] + 2.0f * luma[ym * w + x] + luma[ym * w + xp]);
            size_t idx = (size_t)y * (size_t)w + (size_t)x;
            jxx[idx] = gx * gx;
            jxy[idx] = gx * gy;
            jyy[idx] = gy * gy;
        }
    }

    box_blur(jxx, tmp, w, h, radius);
    box_blur(jxy, tmp, w, h, radius);
    box_blur(jyy, tmp, w, h, radius);

    for (i = 0; i < n; i++) {
        float trace = jxx[i] + jyy[i];
        float diff;
        float theta;
        float a;
        float coh;

        if (trace < 1e-12f) {
            out_angle[i] = 0.0f;
            out_coh[i] = 0.0f;
            continue;
        }
        theta = 0.5f * atan2f(2.0f * jxy[i], jxx[i] - jyy[i]);
        a = theta + 3.14159265f * 0.5f;
        a = fmodf(a, 3.14159265f);
        if (a < 0.0f)
            a += 3.14159265f;
        if (a >= 3.14159265f)
            a = 0.0f;
        out_angle[i] = a;

        diff = jxx[i] - jyy[i];
        coh = sqrtf(diff * diff + 4.0f * jxy[i] * jxy[i]) / trace;
        if (coh < 0.0f)
            coh = 0.0f;
        if (coh > 1.0f)
            coh = 1.0f;
        out_coh[i] = coh;
    }

    free(buf);
    return 0;
}
