/* Metal plumbing for --look (see look.h); Objective-C only for the Metal calls, the API is plain C. */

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

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc23-extensions"
static const char kLookParamsH[] = {
#embed "look_params.h"
    , 0
};
#pragma clang diagnostic pop

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc23-extensions"
static const unsigned char kMetalFxMSL[] = {
#embed "metal_fx.metal"
    , 0
};
#pragma clang diagnostic pop

static const char *const kMSL = (const char *)kMetalFxMSL;

typedef struct {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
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
    id<MTLComputePipelineState> pipe_look_behind_mask;
    id<MTLComputePipelineState> pipe_look_behind_prep;
    id<MTLComputePipelineState> pipe_look_behind_mix;
    id<MTLComputePipelineState> pipe_look_trail_mix;
    /* --look float frame buffers (ping-pong), keyed by (w, h). */
    int lw, lh;
    id<MTLBuffer> look_a, look_b, look_in;
    id<MTLBuffer> look_scratch, look_scratch2;
    id<MTLBuffer> matte_mask;
    id<MTLBuffer> look_behind;
    id<MTLBuffer> look_trail;
    id<MTLBuffer> look_cells;
    id<MTLBuffer> look_cells2;
    id<MTLBuffer> look_height;
} metal_ctx_t;

static metal_ctx_t ctx = { 0 };
static int ctx_ready = 0;

/* The lock guards ctx. It is recursive, and device and queue are
 * borrowed from fx_common. */

static void release_ctx_buffers(void)
{
    [ctx.look_a release];    ctx.look_a = nil;
    [ctx.look_b release];    ctx.look_b = nil;
    [ctx.look_in release];   ctx.look_in = nil;
    [ctx.look_scratch release];  ctx.look_scratch = nil;
    [ctx.look_scratch2 release]; ctx.look_scratch2 = nil;
    [ctx.matte_mask release];    ctx.matte_mask = nil;
    [ctx.look_behind release];   ctx.look_behind = nil;
    [ctx.look_trail release];    ctx.look_trail = nil;
    [ctx.look_cells release];    ctx.look_cells = nil;
    [ctx.look_cells2 release];   ctx.look_cells2 = nil;
    [ctx.look_height release];   ctx.look_height = nil;
    ctx.lw = ctx.lh = 0;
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
        GETPIPE(look_behind_mask, pipe_look_behind_mask);
        GETPIPE(look_behind_prep, pipe_look_behind_prep);
        GETPIPE(look_behind_mix, pipe_look_behind_mix);
        GETPIPE(look_trail_mix, pipe_look_trail_mix);
        GETPIPE(look_glow_add, pipe_look_glow_add);
        GETPIPE(look_diffuse, pipe_look_diffuse);
        GETPIPE(look_composite, pipe_look_composite);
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
    [ctx.pipe_look_behind_mask release]; ctx.pipe_look_behind_mask = nil;
    [ctx.pipe_look_behind_prep release]; ctx.pipe_look_behind_prep = nil;
    [ctx.pipe_look_behind_mix release];  ctx.pipe_look_behind_mix = nil;
    [ctx.pipe_look_trail_mix release];   ctx.pipe_look_trail_mix = nil;
    [ctx.pipe_look_glow_add release];  ctx.pipe_look_glow_add = nil;
    [ctx.pipe_look_diffuse release];   ctx.pipe_look_diffuse = nil;
    [ctx.pipe_look_composite release];  ctx.pipe_look_composite = nil;
    [ctx.pipe_look_matte release];    ctx.pipe_look_matte = nil;
    ctx.queue = nil; /* borrowed from fx_common, released below */
    ctx.device = nil;
    ctx_ready = 0;
    fx_common_shutdown();
    fx_common_unlock();
}

/* ---- public C API ------------------------------------------------------ */

/* Trail state buffer was just (re)made: first trail use resets state. */
static int trail_fresh;

static void ensure_look_buffers(int w, int h)
{
    if (ctx.lw == w && ctx.lh == h)
        return;
    release_ctx_buffers();
    trail_fresh = 1;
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
    ctx.look_behind = [ctx.device newBufferWithLength:(size_t)w * (size_t)h * 3
                                       options:MTLResourceStorageModeShared];
    ctx.look_trail = [ctx.device newBufferWithLength:(size_t)w * (size_t)h * 16
                                       options:MTLResourceStorageModeShared];
    ctx.lw = (ctx.look_a && ctx.look_b && ctx.look_in && ctx.look_scratch && ctx.look_scratch2 && ctx.matte_mask && ctx.look_cells && ctx.look_cells2 && ctx.look_height && ctx.look_behind && ctx.look_trail) ? w : 0;
    ctx.lh = (ctx.look_a && ctx.look_b && ctx.look_in && ctx.look_scratch && ctx.look_scratch2 && ctx.matte_mask && ctx.look_cells && ctx.look_cells2 && ctx.look_height && ctx.look_behind && ctx.look_trail) ? h : 0;
}

typedef struct { int w, h, stride, stage, frame; float p[LOOK_NPARAMS]; int i0, i1, i2, i3; float fx, fy, fr, ox, oy; } LookP;
typedef struct { int w; int h; float level; } MatteP; /* look_matte (core/matte.m) */

/* Last face/head for ccball.detail, tracked across frames. */
static float head_cx, head_cy, head_size;
static int head_valid, head_held;
/* Follow point for ccball.follow, separate from the face tracking. */
static float follow_cx, follow_cy;
static int follow_valid;
/* Previous height map for ccball.body, temporally smoothed. */
static float *height_prev;
static int height_prev_w, height_prev_h;

int metal_look(uint8_t *rgb, int width, int height, int stride,
               const look_stage_t *stages, int nstages, int frame,
               const uint8_t *behind)
{
    if (rgb == NULL || width <= 0 || height <= 0 || stride < width * 3 ||
        nstages < 0 || (nstages > 0 && stages == NULL))
        return -1;
    for (int k = 0; k < nstages; k++) {
        if (stages[k].stage < 0 || stages[k].stage >= LOOK_STAGE_COUNT)
            return -1;
        if (stages[k].stage == LOOK_STAGE_BEHIND && behind == NULL) {
            fprintf(stderr, "look: behind needs a background\n");
            return -1;
        }
    }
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
            if (stages[k].stage == LOOK_STAGE_BEHIND)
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
         * with detail > 0. Tracked: centre follows, size is smoothed,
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
        if (!matte_failed && ctx.look_a && ctx.look_b && ctx.look_in && ctx.matte_mask && ctx.look_height && ctx.look_behind && ctx.look_trail &&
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
                                srcb = dstb; dstb = (dstb == ctx.look_scratch) ? ctx.look_scratch2 : ctx.look_scratch;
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
                                srcb = dstb; dstb = (dstb == ctx.look_scratch) ? ctx.look_scratch2 : ctx.look_scratch;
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

                        if (stages[k].stage == LOOK_STAGE_TRAIL) {
                            /* Blur cur (kept unchanged) into look_scratch2,
                             * then mix the faded trail state into nxt. */
                            float tscale = (float)(width < height ? width : height) / 720.0f;
                            if (tscale < 1.0f) tscale = 1.0f;
                            int trail_r = (int)lroundf(3.0f * tscale);
                            id<MTLBuffer> srcb = cur, dstb = ctx.look_scratch;
                            for (int pass = 0; pass < 6; pass++) {
                                LookP gp;
                                memset(&gp, 0, sizeof gp);
                                gp.w = width; gp.h = height; gp.i0 = trail_r;
                                [enc setComputePipelineState:(pass % 2 == 1) ? ctx.pipe_look_box_v : ctx.pipe_look_box_h];
                                [enc setBuffer:srcb offset:0 atIndex:0];
                                [enc setBuffer:dstb offset:0 atIndex:1];
                                [enc setBytes:&gp length:sizeof(gp) atIndex:2];
                                [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                                    threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                                id<MTLBuffer> tmp = srcb; srcb = dstb; dstb = tmp;
                                if (pass == 0)
                                    dstb = ctx.look_scratch2; /* keep cur unchanged */
                            }
                            LookP tp;
                            memset(&tp, 0, sizeof tp);
                            tp.w = width; tp.h = height; tp.stride = stride;
                            tp.i0 = (frame == 0 || trail_fresh) ? 1 : 0;
                            memcpy(tp.p, stages[k].p, sizeof tp.p);
                            [enc setComputePipelineState:ctx.pipe_look_trail_mix];
                            [enc setBuffer:cur offset:0 atIndex:0];
                            [enc setBuffer:ctx.look_scratch2 offset:0 atIndex:1];
                            [enc setBuffer:ctx.look_trail offset:0 atIndex:2];
                            [enc setBuffer:nxt offset:0 atIndex:3];
                            [enc setBytes:&tp length:sizeof(tp) atIndex:4];
                            [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                                threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                            trail_fresh = 0;
                            id<MTLBuffer> tmp = cur; cur = nxt; nxt = tmp;
                            continue;
                        }

                        if (stages[k].stage == LOOK_STAGE_BEHIND) {
                            /* Person over a background render: blur the
                             * cutout mask, then the person * mask, and
                             * screen the two with a halo. Writes into cur
                             * directly; no swap after this stage. */
                            if (behind == NULL || matte_host == NULL || !ctx.look_behind)
                                continue;
                            LookP bp;
                            memset(&bp, 0, sizeof bp);
                            bp.w = width; bp.h = height; bp.stride = stride;
                            memcpy(bp.p, stages[k].p, sizeof bp.p);
                            memcpy([ctx.matte_mask contents], matte_host,
                                   (size_t)npix * sizeof(float));
                            memcpy([ctx.look_behind contents], behind, nb);
                            [enc setComputePipelineState:ctx.pipe_look_behind_mask];
                            [enc setBuffer:ctx.matte_mask offset:0 atIndex:0];
                            [enc setBuffer:ctx.look_scratch offset:0 atIndex:1];
                            [enc setBytes:&bp length:sizeof(bp) atIndex:2];
                            [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                                threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                            float wscale = (float)width / 720.0f;
                            int mask_r = (int)lroundf(wscale);
                            if (mask_r < 1) mask_r = 1;
                            id<MTLBuffer> srcb = ctx.look_scratch, dstb = ctx.look_scratch2;
                            for (int pass = 0; pass < 6; pass++) {
                                LookP gp;
                                memset(&gp, 0, sizeof gp);
                                gp.w = width; gp.h = height; gp.i0 = mask_r;
                                [enc setComputePipelineState:(pass % 2 == 1) ? ctx.pipe_look_box_v : ctx.pipe_look_box_h];
                                [enc setBuffer:srcb offset:0 atIndex:0];
                                [enc setBuffer:dstb offset:0 atIndex:1];
                                [enc setBytes:&gp length:sizeof(gp) atIndex:2];
                                [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                                    threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                                id<MTLBuffer> tmp = srcb; srcb = dstb; dstb = tmp;
                            }
                            [enc setComputePipelineState:ctx.pipe_look_behind_prep];
                            [enc setBuffer:cur offset:0 atIndex:0];
                            [enc setBuffer:nxt offset:0 atIndex:1];
                            [enc setBuffer:ctx.look_scratch offset:0 atIndex:2];
                            [enc setBuffer:ctx.look_scratch2 offset:0 atIndex:3];
                            [enc setBytes:&bp length:sizeof(bp) atIndex:4];
                            [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                                threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                            int halo_r = isfinite(stages[k].p[BH_HALO_R]) ? (int)lroundf(stages[k].p[BH_HALO_R] * wscale) : 0;
                            if (halo_r < 0) halo_r = 0;
                            srcb = ctx.look_scratch2; dstb = ctx.look_scratch;
                            for (int pass = 0; pass < 6; pass++) {
                                LookP gp;
                                memset(&gp, 0, sizeof gp);
                                gp.w = width; gp.h = height; gp.i0 = halo_r;
                                [enc setComputePipelineState:(pass % 2 == 1) ? ctx.pipe_look_box_v : ctx.pipe_look_box_h];
                                [enc setBuffer:srcb offset:0 atIndex:0];
                                [enc setBuffer:dstb offset:0 atIndex:1];
                                [enc setBytes:&gp length:sizeof(gp) atIndex:2];
                                [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                                    threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
                                id<MTLBuffer> tmp = srcb; srcb = dstb; dstb = tmp;
                            }
                            [enc setComputePipelineState:ctx.pipe_look_behind_mix];
                            [enc setBuffer:nxt offset:0 atIndex:0];
                            [enc setBuffer:ctx.look_scratch2 offset:0 atIndex:1];
                            [enc setBuffer:ctx.look_behind offset:0 atIndex:2];
                            [enc setBuffer:cur offset:0 atIndex:3];
                            [enc setBytes:&bp length:sizeof(bp) atIndex:4];
                            [enc dispatchThreadgroups:MTLSizeMake((npix + tg - 1) / tg, 1, 1)
                                threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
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
                        fprintf(stderr, "dotpipe: metal: %s\n",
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

