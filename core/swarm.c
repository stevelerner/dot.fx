/* swarm.c — persistent particles (see swarm.h).
 *
 * Per frame, in this order (fixed iteration order ⇒ deterministic):
 *   1. luma plane, half-res luma, Otsu subject split (portal_split), contour
 *      direction (flow_field) and motion vs the previous frame (motion_field
 *      on half-res, 8 px blocks = 16 px at full res);
 *   2. move every live particle: velocity eases toward the motion field
 *      (v = 0.6 v + 0.4 m), plus a small drift along the contour; a
 *      particle off the subject for 3 frames starts its fade-out; it dies
 *      when its life runs out or it leaves the frame;
 *   3. birth: blue-noise sites (bluenoise64, spacing pitch/2) whose rank
 *      passes the tone threshold (stippling: lit areas hold more sites)
 *      spawn at `birth`% per frame where the subject is and no live
 *      particle is within 0.7 pitch.
 * Randomness is fx_rand01 keyed by (site, frame) or (slot, birth frame).
 */

#include "swarm.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "bluenoise64.h"
#include "dot.h"
#include "flow.h"
#include "fx_hash.h"
#include "motion.h"

#define MB 8      /* motion block at half res */
#define MR 6      /* motion search range at half res */

struct swarm {
    int w, h, w2, h2;
    swarm_params_t p;
    int frame;
    int have_prev;
    swarm_particle_t *pt;
    float *luma, *half, *prev_half, *angle, *coh;
    int *mdx, *mdy;
    int nbx, nby;
    int *head, *next;  /* occupancy grid: per-cell linked list of live particles */
    int ocw, och, ocs; /* grid size and cell size (px) */
};

static float clampf(float v, float lo, float hi) { return v < lo ? lo : (v > hi ? hi : v); }
static int clampi(int v, int lo, int hi) { return v < lo ? lo : (v > hi ? hi : v); }

swarm_t *swarm_new(int width, int height, const swarm_params_t *p)
{
    if (width < 32 || height < 32 || p == NULL || p->pitch < 4 || p->life < 2 ||
        p->drift < 0 || p->birth < 1 || p->birth > 100 || p->cap < 1)
        return NULL;
    swarm_t *s = calloc(1, sizeof *s);
    if (s == NULL)
        return NULL;
    s->w = width; s->h = height;
    s->w2 = width / 2; s->h2 = height / 2;
    s->p = *p;
    s->nbx = s->w2 / MB; s->nby = s->h2 / MB;
    s->ocs = p->pitch;
    s->ocw = (width + s->ocs - 1) / s->ocs;
    s->och = (height + s->ocs - 1) / s->ocs;
    size_t n = (size_t)width * (size_t)height, n2 = (size_t)s->w2 * (size_t)s->h2;
    s->pt = calloc((size_t)p->cap, sizeof *s->pt);
    s->luma = malloc(n * sizeof(float));
    s->angle = malloc(n * sizeof(float));
    s->coh = malloc(n * sizeof(float));
    s->half = malloc(n2 * sizeof(float));
    s->prev_half = malloc(n2 * sizeof(float));
    s->mdx = calloc((size_t)(s->nbx * s->nby) + 1, sizeof(int));
    s->mdy = calloc((size_t)(s->nbx * s->nby) + 1, sizeof(int));
    s->head = malloc((size_t)s->ocw * (size_t)s->och * sizeof(int));
    s->next = malloc((size_t)p->cap * sizeof(int));
    if (!s->pt || !s->luma || !s->angle || !s->coh || !s->half || !s->prev_half ||
        !s->mdx || !s->mdy || !s->head || !s->next) {
        swarm_free(s);
        return NULL;
    }
    return s;
}

void swarm_free(swarm_t *s)
{
    if (s == NULL)
        return;
    free(s->pt); free(s->luma); free(s->angle); free(s->coh);
    free(s->half); free(s->prev_half); free(s->mdx); free(s->mdy); free(s->head); free(s->next);
    free(s);
}

const swarm_particle_t *swarm_particles(const swarm_t *s, int *n)
{
    if (n) *n = s ? s->p.cap : 0;
    return s ? s->pt : NULL;
}

static int occ_index(const swarm_t *s, float x, float y)
{
    int cx = clampi((int)(x / (float)s->ocs), 0, s->ocw - 1);
    int cy = clampi((int)(y / (float)s->ocs), 0, s->och - 1);
    return cy * s->ocw + cx;
}

static void occ_insert(swarm_t *s, int k)
{
    int c = occ_index(s, s->pt[k].x, s->pt[k].y);
    s->next[k] = s->head[c];
    s->head[c] = k;
}

/* any live particle within `rad` px of (x, y)? (3x3 cells; rad <= cell size) */
static int crowded(const swarm_t *s, float x, float y, float rad)
{
    int cx = clampi((int)(x / (float)s->ocs), 0, s->ocw - 1);
    int cy = clampi((int)(y / (float)s->ocs), 0, s->och - 1);
    float r2 = rad * rad;
    for (int j = cy - 1; j <= cy + 1; j++) {
        if (j < 0 || j >= s->och) continue;
        for (int i = cx - 1; i <= cx + 1; i++) {
            if (i < 0 || i >= s->ocw) continue;
            for (int k = s->head[j * s->ocw + i]; k >= 0; k = s->next[k]) {
                float dx = s->pt[k].x - x, dy = s->pt[k].y - y;
                if (dx * dx + dy * dy < r2) return 1;
            }
        }
    }
    return 0;
}

int swarm_step(swarm_t *s, const uint8_t *pixels, int stride)
{
    if (s == NULL || pixels == NULL || stride < s->w * 3)
        return -1;
    const int w = s->w, h = s->h;
    const swarm_params_t *p = &s->p;

    /* 1. fields */
    for (int y = 0; y < h; y++) {
        const uint8_t *row = pixels + (size_t)y * (size_t)stride;
        for (int x = 0; x < w; x++) {
            const uint8_t *q = row + (size_t)x * 3;
            s->luma[(size_t)y * w + x] = (0.299f * q[0] + 0.587f * q[1] + 0.114f * q[2]) / 255.0f;
        }
    }
    for (int y = 0; y < s->h2; y++)
        for (int x = 0; x < s->w2; x++) {
            const float *a = s->luma + (size_t)(2 * y) * w + 2 * x;
            s->half[(size_t)y * s->w2 + x] = 0.25f * (a[0] + a[1] + a[w] + a[w + 1]);
        }
    int bright = 0;
    int splitv = portal_split(pixels, w, h, stride, &bright);
    float T = (float)splitv / 256.0f;
    if (splitv <= 0) {
        /* Degenerate Otsu: a single dominant bin (e.g. a pure-black
         * background) puts the split at 0, where the minority-side test
         * would match nothing. Fall back to non-black = subject. */
        bright = 1; T = 0.0f;
    }
    if (flow_field(s->luma, w, h, p->pitch, s->angle, s->coh) != 0)
        return -1;
    if (s->have_prev) {
        if (motion_field(s->prev_half, s->half, s->w2, s->h2, MB, MR, s->mdx, s->mdy) != 0)
            return -1;
    } else {
        memset(s->mdx, 0, sizeof(int) * (size_t)(s->nbx * s->nby));
        memset(s->mdy, 0, sizeof(int) * (size_t)(s->nbx * s->nby));
    }
#define SUBJECT(L) (bright ? ((L) > T) : ((L) < T))
#define AT(plane, X, Y) (plane)[(size_t)clampi((int)(Y), 0, h - 1) * w + clampi((int)(X), 0, w - 1)]
#define MOTION(X, Y, VX, VY) do { \
        int bx_ = clampi((int)(X) / (2 * MB), 0, s->nbx - 1); \
        int by_ = clampi((int)(Y) / (2 * MB), 0, s->nby - 1); \
        VX = 2.0f * (float)s->mdx[by_ * s->nbx + bx_]; \
        VY = 2.0f * (float)s->mdy[by_ * s->nbx + bx_]; } while (0)

    /* 2. move, age, fade, die */
    const float drift = (float)p->drift * 0.02f;
    for (int c = 0; c < s->ocw * s->och; c++) s->head[c] = -1;
    for (int i = 0; i < p->cap; i++) {
        swarm_particle_t *q = &s->pt[i];
        if (!q->alive) continue;
        float mvx, mvy;
        MOTION(q->x, q->y, mvx, mvy);
        q->vx = 0.6f * q->vx + 0.4f * mvx;
        q->vy = 0.6f * q->vy + 0.4f * mvy;
        q->x += q->vx + drift * q->ca;
        q->y += q->vy + drift * q->sa;
        if (q->x < 0.0f || q->y < 0.0f || q->x >= (float)w || q->y >= (float)h) {
            q->alive = 0;
            continue;
        }
        float L = AT(s->luma, q->x, q->y);
        q->tone = 0.8f * q->tone + 0.2f * L;
        float a = AT(s->angle, q->x, q->y);
        q->ca = cosf(a);
        q->sa = sinf(a);
        int fade = q->life / 5 > 4 ? q->life / 5 : 4;
        q->off = SUBJECT(L) ? 0 : q->off + 1;
        if (q->off >= 3 && q->life - q->age > fade)
            q->life = q->age + fade;          /* left the subject: start fading */
        q->age++;
        if (q->age >= q->life) {
            q->alive = 0;
            continue;
        }
        float fin = clampf((float)q->age / 6.0f, 0.0f, 1.0f);
        float fout = clampf((float)(q->life - q->age) / (float)fade, 0.0f, 1.0f);
        q->alpha = fin * fout;
        occ_insert(s, i);
    }

    /* 3. birth at blue-noise sites */
    const int site = p->pitch / 2 > 1 ? p->pitch / 2 : 1;
    const float birth01 = (float)p->birth * 0.01f;
    const float near = 0.7f * (float)p->pitch;
    int slot = 0;
    for (int j = 0; j * site < h; j++) {
        for (int i = 0; i * site < w; i++) {
            float x = (float)(i * site) + 0.5f * (float)site;
            float y = (float)(j * site) + 0.5f * (float)site;
            if (x >= (float)w || y >= (float)h) continue;
            float L = AT(s->luma, x, y);
            if (!SUBJECT(L)) continue;
            /* stippling: a site exists where its rank passes the tone
             * threshold — 1 in 4 sites at white (spacing ~ pitch), fewer in
             * the dark */
            int rank = bluenoise64[(j & 63) * 64 + (i & 63)];
            if ((float)rank >= 1024.0f * (0.15f + 0.85f * L)) continue;
            if (fx_rand01(0x5A1A4Du, (uint32_t)s->frame, (uint32_t)i, (uint32_t)j) >= birth01) continue;
            if (crowded(s, x, y, near)) continue;
            while (slot < p->cap && s->pt[slot].alive) slot++;
            if (slot >= p->cap) goto births_done;
            swarm_particle_t *q = &s->pt[slot];
            memset(q, 0, sizeof *q);
            q->x = x; q->y = y;
            MOTION(x, y, q->vx, q->vy);
            float a = AT(s->angle, x, y);
            q->ca = cosf(a); q->sa = sinf(a);
            q->tone = L;
            float jit = fx_rand01(0x11FE5u, (uint32_t)s->frame, (uint32_t)slot, 7u);
            q->life = (int)((float)p->life * (0.75f + 0.5f * jit));
            if (q->life < 2) q->life = 2;
            q->alive = 1;
            q->alpha = 0.0f;
            occ_insert(s, slot);
        }
    }
births_done:
#undef SUBJECT
#undef AT
#undef MOTION
    memcpy(s->prev_half, s->half, sizeof(float) * (size_t)s->w2 * (size_t)s->h2);
    s->have_prev = 1;
    s->frame++;
    return 0;
}
