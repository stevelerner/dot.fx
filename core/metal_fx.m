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
    id<MTLComputePipelineState> pipe_look_behind_mask;
    id<MTLComputePipelineState> pipe_look_behind_prep;
    id<MTLComputePipelineState> pipe_look_behind_mix;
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
    id<MTLBuffer> look_behind;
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
    [ctx.look_behind release];   ctx.look_behind = nil;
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
        GETPIPE(look_behind_mask, pipe_look_behind_mask);
        GETPIPE(look_behind_prep, pipe_look_behind_prep);
        GETPIPE(look_behind_mix, pipe_look_behind_mix);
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
    [ctx.pipe_look_behind_mask release]; ctx.pipe_look_behind_mask = nil;
    [ctx.pipe_look_behind_prep release]; ctx.pipe_look_behind_prep = nil;
    [ctx.pipe_look_behind_mix release];  ctx.pipe_look_behind_mix = nil;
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
    [ctx.look_behind release]; ctx.look_behind = nil;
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
    ctx.lw = (ctx.look_a && ctx.look_b && ctx.look_in && ctx.look_scratch && ctx.look_scratch2 && ctx.matte_mask && ctx.look_cells && ctx.look_cells2 && ctx.look_height && ctx.look_behind) ? w : 0;
    ctx.lh = (ctx.look_a && ctx.look_b && ctx.look_in && ctx.look_scratch && ctx.look_scratch2 && ctx.matte_mask && ctx.look_cells && ctx.look_cells2 && ctx.look_height && ctx.look_behind) ? h : 0;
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
        if (!matte_failed && ctx.look_a && ctx.look_b && ctx.look_in && ctx.matte_mask && ctx.look_height && ctx.look_behind &&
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
