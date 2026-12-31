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

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc23-extensions"
static const unsigned char kFxStreamMSL[] = {
#embed "fx_stream.metal"
    , 0
};
#pragma clang diagnostic pop

const char *fx_stream_msl(void)
{
    return (const char *)kFxStreamMSL;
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
