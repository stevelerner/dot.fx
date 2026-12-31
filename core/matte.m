/* matte.m — Vision front-end + MSL for the `matte` look stage.
 *
 * Kernel: look_matte scales the current frame by
 * mix(level, 1, person_probability): person kept, background scaled
 * to `level` (p0). level <= 0 is identity (host also skips dispatch
 * and Vision entirely when level == 0, so off is byte-identical).
 * This kernel is separate from every ccball kernel.
 *
 * Host: matte_mask() runs VNGeneratePersonSegmentationRequest on the
 * actual source frame (the caller passes the input RGB24 before any
 * look stage runs). Any Vision failure is reported and returned as
 * -1 — no silent fallback.
 */

#import <Foundation/Foundation.h>
#import <Vision/Vision.h>
#import <CoreVideo/CoreVideo.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <time.h>

#include "matte.h"

const char *matte_msl(void)
{
    return
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "struct MatteP { int w; int h; float level; };\n"
    "kernel void look_matte(device const float4 *src [[buffer(0)]],\n"
    "                       device float4 *dst [[buffer(1)]],\n"
    "                       device const float *mask [[buffer(2)]],\n"
    "                       constant MatteP &p [[buffer(3)]],\n"
    "                       uint tid [[thread_position_in_grid]]) {\n"
    "    if (tid >= (uint)(p.w * p.h)) return;\n"
    "    if (p.level <= 0.0f) { dst[tid] = src[tid]; return; }\n"
    "    float m = clamp(mask[tid], 0.0f, 1.0f);\n"
    "    float s = mix(p.level, 1.0f, m);\n"
    "    float4 c = src[tid];\n"
    "    dst[tid] = float4(c.x * s, c.y * s, c.z * s, c.w);\n"
    "}\n";
}

static CVPixelBufferRef matte_input_buffer(const uint8_t *rgb, int w, int h,
                                           int stride)
{
    NSDictionary *attrs = @{ (NSString *)kCVPixelBufferCGImageCompatibilityKey: @YES,
                             (NSString *)kCVPixelBufferCGBitmapContextCompatibilityKey: @YES };
    CVPixelBufferRef pb = NULL;
    CVReturn rc = CVPixelBufferCreate(kCFAllocatorDefault, (size_t)w, (size_t)h,
                                      kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)attrs, &pb);
    if (rc != kCVReturnSuccess || pb == NULL) {
        fprintf(stderr, "matte: CVPixelBufferCreate failed (rc=%d)\n", (int)rc);
        if (pb != NULL) CFRelease(pb);
        return NULL;
    }
    OSStatus lock = CVPixelBufferLockBaseAddress(pb, 0);
    if (lock != 0) {
        fprintf(stderr, "matte: CVPixelBufferLockBaseAddress (write) failed\n");
        CFRelease(pb);
        return NULL;
    }
    uint8_t *dst = (uint8_t *)CVPixelBufferGetBaseAddress(pb);
    size_t rowBytes = (size_t)CVPixelBufferGetBytesPerRow(pb);
    for (int y = 0; y < h; y++) {
        const uint8_t *s = rgb + (size_t)y * (size_t)stride;
        uint8_t *d = dst + (size_t)y * rowBytes;
        for (int x = 0; x < w; x++) {
            d[4 * x + 0] = s[3 * x + 2]; /* B */
            d[4 * x + 1] = s[3 * x + 1]; /* G */
            d[4 * x + 2] = s[3 * x + 0]; /* R */
            d[4 * x + 3] = 255;
        }
    }
    CVPixelBufferUnlockBaseAddress(pb, 0);
    return pb;
}

static int matte_subject = MATTE_PERSON;
static VNSequenceRequestHandler *track_handler; /* retained, whole clip */
static VNTrackObjectRequest *track_req; /* retained */
static float track_cx, track_cy; /* last tracked box centre, px, y down */
static int track_active;
static float face_cx, face_cy, face_size; /* last chosen face, px */
static int face_w, face_h; /* picture size face_* belongs to */
static int face_remembered;

static void matte_track_drop(void)
{
    [track_req release]; track_req = nil;
    [track_handler release]; track_handler = nil;
    track_active = 0;
}
static int matte_frame; /* set by matte_begin_frame, for MATTE_DEBUG */
static int any_dbg_objects; static double any_dbg_overlap; /* -1 = no previous */
static double any_dbg_area; static int any_dbg_held;
static double any_last_area; /* chosen share at instanceMask size, last success */
static uint8_t *any_prev; /* binary map (1 = last chosen object) at instanceMask size */
static int any_prev_w, any_prev_h;
static float *any_last_mask; /* last full-res mask, for holding over missing frames */
static int any_last_w, any_last_h;
static int any_held; /* consecutive frames any_last_mask has been reused */

void matte_set_subject(int subject)
{
    matte_subject = (subject == MATTE_ANY) ? MATTE_ANY : MATTE_PERSON;
}

int matte_get_subject(void)
{
    return matte_subject;
}

void matte_begin_frame(int frame)
{
    matte_frame = frame;
    if (frame != 0) return;
    face_remembered = 0; face_w = face_h = 0;
    matte_track_drop();
    free(any_prev); any_prev = NULL; any_prev_w = any_prev_h = 0;
    free(any_last_mask); any_last_mask = NULL; any_last_w = any_last_h = 0;
    any_held = 0;
}

static int matte_any_missing(int w, int h, float **mask_out)
{
    if (any_last_mask != NULL && any_last_w == w && any_last_h == h && any_held < 10) {
        float *mask = (float *)malloc((size_t)w * (size_t)h * sizeof(float));
        if (mask == NULL) { fprintf(stderr, "matte: out of memory\n"); return -1; }
        memcpy(mask, any_last_mask, (size_t)w * (size_t)h * sizeof(float));
        any_held++;
        any_dbg_held = 1; any_dbg_area = any_last_area;
        *mask_out = mask;
        return 0;
    }
    any_dbg_held = 0; any_dbg_area = 0.0;
    free(any_prev); any_prev = NULL; any_prev_w = any_prev_h = 0;
    free(any_last_mask); any_last_mask = NULL; any_last_w = any_last_h = 0;
    any_held = 0;
    float *mask = (float *)calloc((size_t)w * (size_t)h, sizeof(float));
    if (mask == NULL) { fprintf(stderr, "matte: out of memory\n"); return -1; }
    *mask_out = mask;
    return 0;
}

/* Copy a Vision OneComponent8 / OneComponent32Float mask buffer into a
 * caller-owned w*h float array, nearest sampled. Returns 0 or -1. */
static int matte_copy_mask(CVPixelBufferRef pb, int w, int h, float **mask_out)
{
    OSType fmt = CVPixelBufferGetPixelFormatType(pb);
    if (fmt != kCVPixelFormatType_OneComponent8 &&
        fmt != kCVPixelFormatType_OneComponent32Float) {
        fprintf(stderr, "matte: unsupported Vision mask format %u\n", (unsigned)fmt);
        return -1;
    }
    int mw = (int)CVPixelBufferGetWidth(pb);
    int mh = (int)CVPixelBufferGetHeight(pb);
    size_t rowBytes = (size_t)CVPixelBufferGetBytesPerRow(pb);
    if (mw <= 0 || mh <= 0 ||
        CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly) != 0) {
        fprintf(stderr, "matte: Vision mask lock failed\n");
        return -1;
    }
    const uint8_t *base = (const uint8_t *)CVPixelBufferGetBaseAddress(pb);
    float *mask = (float *)malloc((size_t)w * (size_t)h * sizeof(float));
    if (mask == NULL) {
        fprintf(stderr, "matte: out of memory\n");
        CVPixelBufferUnlockBaseAddress(pb, 0);
        return -1;
    }
    for (int y = 0; y < h; y++) {
        int sy = (int)((long long)y * mh / h);
        if (sy >= mh) sy = mh - 1;
        const uint8_t *srow = base + (size_t)sy * rowBytes;
        for (int x = 0; x < w; x++) {
            int sx = (int)((long long)x * mw / w);
            if (sx >= mw) sx = mw - 1;
            if (fmt == kCVPixelFormatType_OneComponent8)
                mask[(size_t)y * w + x] = (float)srow[sx] / 255.0f;
            else
                mask[(size_t)y * w + x] = ((const float *)srow)[sx];
        }
    }
    CVPixelBufferUnlockBaseAddress(pb, 0);
    *mask_out = mask;
    return 0;
}

static int matte_mask_any_impl(const uint8_t *rgb, int w, int h, int stride,
                          float **mask_out)
{
    any_dbg_objects = 0; any_dbg_overlap = -1.0; any_dbg_area = 0.0; any_dbg_held = 0;
    CVPixelBufferRef input = matte_input_buffer(rgb, w, h, stride);
    if (input == NULL) return -1;
    int rc = -1;
    int missing = 0;
    uint8_t *inst = NULL;
    @autoreleasepool {
        VNGenerateForegroundInstanceMaskRequest *req =
            [[VNGenerateForegroundInstanceMaskRequest alloc] init];
        VNImageRequestHandler *handler =
            [[VNImageRequestHandler alloc] initWithCVPixelBuffer:input options:@{}];
        NSError *err = nil;
        BOOL ok = [handler performRequests:@[req] error:&err];
        if (!ok || err != nil) {
            fprintf(stderr, "matte: Vision performRequests failed: %s\n",
                    err != nil ? [[err localizedDescription] UTF8String] : "unknown error");
            [handler release]; [req release];
            goto done;
        }
        NSArray<VNInstanceMaskObservation *> *results = req.results;
        if (results.count == 0 || results[0] == nil || results[0].instanceMask == NULL) {
            missing = 1;
            [handler release]; [req release];
            goto done;
        }
        CVPixelBufferRef inst_pb = results[0].instanceMask; /* not retained */
        if (CVPixelBufferGetPixelFormatType(inst_pb) != kCVPixelFormatType_OneComponent8) {
            fprintf(stderr, "matte: unsupported instanceMask format %u\n",
                    (unsigned)CVPixelBufferGetPixelFormatType(inst_pb));
            [handler release]; [req release];
            goto done;
        }
        int mw = (int)CVPixelBufferGetWidth(inst_pb);
        int mh = (int)CVPixelBufferGetHeight(inst_pb);
        size_t rowBytes = (size_t)CVPixelBufferGetBytesPerRow(inst_pb);
        if (mw <= 0 || mh <= 0 ||
            CVPixelBufferLockBaseAddress(inst_pb, kCVPixelBufferLock_ReadOnly) != 0) {
            fprintf(stderr, "matte: instanceMask lock failed\n");
            [handler release]; [req release];
            goto done;
        }
        inst = (uint8_t *)malloc((size_t)mw * (size_t)mh);
        if (inst == NULL) {
            fprintf(stderr, "matte: out of memory\n");
            CVPixelBufferUnlockBaseAddress(inst_pb, 0);
            [handler release]; [req release];
            goto done;
        }
        {
            const uint8_t *base = (const uint8_t *)CVPixelBufferGetBaseAddress(inst_pb);
            for (int y = 0; y < mh; y++)
                memcpy(inst + (size_t)y * mw, base + (size_t)y * rowBytes, (size_t)mw);
        }
        CVPixelBufferUnlockBaseAddress(inst_pb, 0);
        if (any_prev != NULL && (any_prev_w != mw || any_prev_h != mh)) {
            free(any_prev); any_prev = NULL; any_prev_w = any_prev_h = 0;
        }
        int chosen = 0;
        any_dbg_overlap = -1.0;
        for (int label = 1; label <= 255; label++) {
            int seen = 0;
            for (size_t k = 0; k < (size_t)mw * (size_t)mh; k++)
                if (inst[k] == (uint8_t)label) { seen = 1; break; }
            if (seen) any_dbg_objects++;
        }
        if (any_prev == NULL) {
            long long best = 0;
            for (int label = 1; label <= 255; label++) {
                long long count = 0;
                for (size_t k = 0; k < (size_t)mw * (size_t)mh; k++)
                    if (inst[k] == (uint8_t)label) count++;
                if (count > best) { best = count; chosen = label; }
            }
        } else {
            long long prev_count = 0;
            for (size_t k = 0; k < (size_t)mw * (size_t)mh; k++)
                if (any_prev[k]) prev_count++;
            double best_iou = -1.0;
            for (int label = 1; label <= 255; label++) {
                long long count = 0, shared = 0;
                for (size_t k = 0; k < (size_t)mw * (size_t)mh; k++)
                    if (inst[k] == (uint8_t)label) { count++; if (any_prev[k]) shared++; }
                if (count == 0) continue;
                double iou = (double)shared / (double)(count + prev_count - shared);
                if (iou > best_iou) { best_iou = iou; chosen = label; }
            }
            if (chosen == 0 || best_iou < 0.1) {
                any_dbg_overlap = (chosen == 0) ? -1.0 : best_iou;
                missing = 1;
                [handler release]; [req release];
                goto done;
            }
            any_dbg_overlap = best_iou;
        }
        if (chosen == 0) {
            missing = 1;
            [handler release]; [req release];
            goto done;
        }
        {
            long long chosen_count = 0;
            for (size_t k = 0; k < (size_t)mw * (size_t)mh; k++)
                if (inst[k] == (uint8_t)chosen) chosen_count++;
            any_dbg_area = (double)chosen_count / (double)((size_t)mw * (size_t)mh);
            any_last_area = any_dbg_area;
        }
        uint8_t *new_prev = (uint8_t *)malloc((size_t)mw * (size_t)mh);
        if (new_prev == NULL) {
            fprintf(stderr, "matte: out of memory\n");
            [handler release]; [req release];
            goto done;
        }
        for (size_t k = 0; k < (size_t)mw * (size_t)mh; k++)
            new_prev[k] = (inst[k] == (uint8_t)chosen) ? 1 : 0;
        free(any_prev); any_prev = new_prev; any_prev_w = mw; any_prev_h = mh;
        NSError *err2 = nil;
        NSIndexSet *set = [NSIndexSet indexSetWithIndex:(NSUInteger)chosen];
        CVPixelBufferRef scaled =
            [results[0] generateScaledMaskForImageForInstances:set
                                       fromRequestHandler:handler error:&err2];
        if (scaled == NULL || err2 != nil) {
            fprintf(stderr, "matte: generateScaledMaskForImageForInstances failed: %s\n",
                    err2 != nil ? [[err2 localizedDescription] UTF8String] : "no mask");
            if (scaled != NULL) CFRelease(scaled);
            [handler release]; [req release];
            goto done;
        }
        float *mask = NULL;
        if (matte_copy_mask(scaled, w, h, &mask) != 0) {
            CFRelease(scaled);
            [handler release]; [req release];
            goto done;
        }
        float *saved = (float *)malloc((size_t)w * (size_t)h * sizeof(float));
        if (saved == NULL) {
            fprintf(stderr, "matte: out of memory\n");
            free(mask);
            CFRelease(scaled);
            [handler release]; [req release];
            goto done;
        }
        memcpy(saved, mask, (size_t)w * (size_t)h * sizeof(float));
        free(any_last_mask); any_last_mask = saved; any_last_w = w; any_last_h = h;
        any_held = 0;
        *mask_out = mask;
        rc = 0;
        CFRelease(scaled);
        [handler release]; [req release];
    }
done:
    free(inst);
    CFRelease(input);
    if (missing) return matte_any_missing(w, h, mask_out);
    return rc;
}

static int matte_mask_any(const uint8_t *rgb, int w, int h, int stride,
                          float **mask_out)
{
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    int rc = matte_mask_any_impl(rgb, w, h, stride, mask_out);
    clock_gettime(CLOCK_MONOTONIC, &t1);
    const char *dbg = getenv("MATTE_DEBUG");
    if (dbg != NULL && strcmp(dbg, "1") == 0) {
        double ms = (t1.tv_sec - t0.tv_sec) * 1000.0 +
                    (t1.tv_nsec - t0.tv_nsec) / 1e6;
        fprintf(stderr, "matte f=%d ms=%.3f objects=%d overlap=%.3f area=%.3f held=%d\n",
                matte_frame, ms, any_dbg_objects, any_dbg_overlap, any_dbg_area,
                any_dbg_held);
    }
    return rc;
}

int matte_mask(const uint8_t *rgb, int w, int h, int stride, float **mask_out)
{
    if (rgb == NULL || mask_out == NULL || w <= 0 || h <= 0 || stride < w * 3)
        return -1;
    *mask_out = NULL;
    if (matte_subject == MATTE_ANY)
        return matte_mask_any(rgb, w, h, stride, mask_out);

    CVPixelBufferRef input = matte_input_buffer(rgb, w, h, stride);
    if (input == NULL)
        return -1;

    int rc = -1;
    @autoreleasepool {
        VNGeneratePersonSegmentationRequest *req =
            [[VNGeneratePersonSegmentationRequest alloc] init];
        req.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelBalanced;
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8;
        VNImageRequestHandler *handler =
            [[VNImageRequestHandler alloc] initWithCVPixelBuffer:input options:@{}];
        NSError *err = nil;
        BOOL ok = [handler performRequests:@[req] error:&err];
        [handler release];
        if (!ok || err != nil) {
            fprintf(stderr, "matte: Vision performRequests failed: %s\n",
                    err != nil ? [[err localizedDescription] UTF8String] : "unknown error");
            [req release];
            goto done;
        }
        NSArray<VNPixelBufferObservation *> *results = req.results;
        if (results.count == 0 || results[0].pixelBuffer == NULL) {
            fprintf(stderr, "matte: Vision returned no person segmentation\n");
            [req release];
            goto done;
        }
        CVPixelBufferRef mask_pb = results[0].pixelBuffer; /* not retained */
        OSType fmt = CVPixelBufferGetPixelFormatType(mask_pb);
        if (fmt != kCVPixelFormatType_OneComponent8 &&
            fmt != kCVPixelFormatType_OneComponent32Float) {
            fprintf(stderr, "matte: unsupported Vision mask format %u\n",
                    (unsigned)fmt);
            [req release];
            goto done;
        }
        int mw = (int)CVPixelBufferGetWidth(mask_pb);
        int mh = (int)CVPixelBufferGetHeight(mask_pb);
        size_t rowBytes = (size_t)CVPixelBufferGetBytesPerRow(mask_pb);
        if (mw <= 0 || mh <= 0 ||
            CVPixelBufferLockBaseAddress(mask_pb, kCVPixelBufferLock_ReadOnly) != 0) {
            fprintf(stderr, "matte: Vision mask lock failed\n");
            [req release];
            goto done;
        }
        const uint8_t *base = (const uint8_t *)CVPixelBufferGetBaseAddress(mask_pb);
        float *mask = (float *)malloc((size_t)w * (size_t)h * sizeof(float));
        if (mask == NULL) {
            fprintf(stderr, "matte: out of memory\n");
            CVPixelBufferUnlockBaseAddress(mask_pb, 0);
            [req release];
            goto done;
        }
        /* Nearest sample, same row order as the input CVPixelBuffer
         * (row 0 = first source row). */
        for (int y = 0; y < h; y++) {
            int sy = (int)((long long)y * mh / h);
            if (sy >= mh) sy = mh - 1;
            const uint8_t *srow = base + (size_t)sy * rowBytes;
            for (int x = 0; x < w; x++) {
                int sx = (int)((long long)x * mw / w);
                if (sx >= mw) sx = mw - 1;
                if (fmt == kCVPixelFormatType_OneComponent8)
                    mask[(size_t)y * w + x] = (float)srow[sx] / 255.0f;
                else
                    mask[(size_t)y * w + x] =
                        ((const float *)srow)[sx];
            }
        }
        CVPixelBufferUnlockBaseAddress(mask_pb, 0);
        *mask_out = mask;
        rc = 0;
        [req release];
    }
done:
    CFRelease(input);
    return rc;
}

int matte_face(const uint8_t *rgb, int w, int h, int stride,
               float *cx, float *cy, float *size)
{
    if (rgb == NULL || cx == NULL || cy == NULL || size == NULL ||
        w <= 0 || h <= 0 || stride < w * 3)
        return -1;
    CVPixelBufferRef input = matte_input_buffer(rgb, w, h, stride);
    if (input == NULL) return -1;
    int rc = 0;
    @autoreleasepool {
        VNDetectFaceRectanglesRequest *req =
            [[VNDetectFaceRectanglesRequest alloc] init];
        VNImageRequestHandler *handler =
            [[VNImageRequestHandler alloc] initWithCVPixelBuffer:input options:@{}];
        NSError *err = nil;
        BOOL ok = [handler performRequests:@[req] error:&err];
        [handler release];
        if (!ok || err != nil) {
            fprintf(stderr, "matte: face Vision failed: %s\n",
                    err != nil ? [[err localizedDescription] UTF8String] : "unknown error");
            rc = -1;
            [req release];
            goto done;
        }
        NSArray<VNFaceObservation *> *results = req.results;
        if (results.count > 0) {
            if (face_remembered && (face_w != w || face_h != h))
                face_remembered = 0;
            CGRect best = results[0].boundingBox;
            for (NSUInteger k = 1; k < results.count; k++)
                if (results[k].boundingBox.size.height > best.size.height)
                    best = results[k].boundingBox;
            int found = 0;
            if (face_remembered) {
                float best_dist = 0.0f;
                CGRect nearest = best;
                for (NSUInteger k = 0; k < results.count; k++) {
                    CGRect box = results[k].boundingBox;
                    float ccx = (float)((box.origin.x + box.size.width / 2.0) * w);
                    float ccy = (float)((1.0 - (box.origin.y + box.size.height / 2.0)) * h);
                    float dx = ccx - face_cx;
                    float dy = ccy - face_cy;
                    float dist = sqrtf(dx * dx + dy * dy);
                    if (dist <= 1.5f * face_size && (!found || dist < best_dist)) {
                        found = 1; best_dist = dist; nearest = box;
                    }
                }
                if (found) best = nearest;
            }
            *cx = (float)((best.origin.x + best.size.width / 2.0) * w);
            *cy = (float)((1.0 - (best.origin.y + best.size.height / 2.0)) * h);
            *size = (float)(best.size.height * h);
            face_cx = *cx; face_cy = *cy; face_size = *size;
            face_w = w; face_h = h; face_remembered = 1;
            rc = 1;
        }
        [req release];
    }
done:
    CFRelease(input);
    return rc;
}

static int matte_animal_head(const uint8_t *rgb, int w, int h, int stride,
                             float *cx, float *cy, float *size)
{
    CVPixelBufferRef input = matte_input_buffer(rgb, w, h, stride);
    if (input == NULL) return -1;
    int rc = 0;
    @autoreleasepool {
        VNDetectAnimalBodyPoseRequest *req =
            [[VNDetectAnimalBodyPoseRequest alloc] init];
        VNImageRequestHandler *handler =
            [[VNImageRequestHandler alloc] initWithCVPixelBuffer:input options:@{}];
        NSError *err = nil;
        BOOL ok = [handler performRequests:@[req] error:&err];
        [handler release];
        if (!ok || err != nil) {
            fprintf(stderr, "matte: animal pose Vision failed: %s\n",
                    err != nil ? [[err localizedDescription] UTF8String] : "unknown error");
            rc = -1;
            [req release];
            goto done;
        }
        NSArray<VNAnimalBodyPoseObservation *> *results = req.results;
        if (results.count > 0) {
            VNAnimalBodyPoseObservationJointName joints[9];
            joints[0] = VNAnimalBodyPoseObservationJointNameNose;
            joints[1] = VNAnimalBodyPoseObservationJointNameLeftEye;
            joints[2] = VNAnimalBodyPoseObservationJointNameRightEye;
            joints[3] = VNAnimalBodyPoseObservationJointNameLeftEarTop;
            joints[4] = VNAnimalBodyPoseObservationJointNameRightEarTop;
            joints[5] = VNAnimalBodyPoseObservationJointNameLeftEarMiddle;
            joints[6] = VNAnimalBodyPoseObservationJointNameRightEarMiddle;
            joints[7] = VNAnimalBodyPoseObservationJointNameLeftEarBottom;
            joints[8] = VNAnimalBodyPoseObservationJointNameRightEarBottom;
            double minx = 1e9, miny = 1e9, maxx = -1e9, maxy = -1e9;
            int n = 0;
            for (unsigned k = 0; k < sizeof joints / sizeof joints[0]; k++) {
                NSError *jerr = nil;
                VNRecognizedPoint *pt = [results[0] recognizedPointForJointName:joints[k]
                                                                      error:&jerr];
                if (pt == nil || pt.confidence <= 0.3f) continue;
                if (pt.location.x < minx) minx = pt.location.x;
                if (pt.location.x > maxx) maxx = pt.location.x;
                if (pt.location.y < miny) miny = pt.location.y;
                if (pt.location.y > maxy) maxy = pt.location.y;
                n++;
            }
            if (n >= 2) {
                double bw = maxx - minx, bh = maxy - miny;
                *cx = (float)(((minx + maxx) / 2.0) * w);
                *cy = (float)((1.0 - (miny + maxy) / 2.0) * h);
                *size = (float)(1.5 * ((bw * w) > (bh * h) ? bw * w : bh * h));
                rc = 1;
            }
        }
        [req release];
    }
done:
    CFRelease(input);
    return rc;
}

int matte_head(const uint8_t *rgb, int w, int h, int stride,
               float *cx, float *cy, float *size)
{
    if (matte_subject == MATTE_ANY) {
        int rc = matte_face(rgb, w, h, stride, cx, cy, size);
        if (rc == 1 || rc == -1) return rc;
        return matte_animal_head(rgb, w, h, stride, cx, cy, size);
    }
    return matte_face(rgb, w, h, stride, cx, cy, size);
}

int matte_track(const uint8_t *rgb, int w, int h, int stride,
                const float *mask, float *dx, float *dy)
{
    if (rgb == NULL || mask == NULL || dx == NULL || dy == NULL ||
        w <= 0 || h <= 0 || stride < w * 3)
        return -1;
    *dx = 0.0f; *dy = 0.0f;
    if (!track_active) {
        int minx = w, miny = h, maxx = -1, maxy = -1;
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++)
                if (mask[(size_t)y * w + x] > 0.5f) {
                    if (x < minx) minx = x;
                    if (x > maxx) maxx = x;
                    if (y < miny) miny = y;
                    if (y > maxy) maxy = y;
                }
        if (maxx < 0) return 0; /* empty mask: nothing to start from */
        matte_track_drop();
        CGRect box = CGRectMake((double)minx / w, 1.0 - (double)(maxy + 1) / h,
                                (double)(maxx - minx + 1) / w,
                                (double)(maxy - miny + 1) / h);
        @autoreleasepool {
            track_handler = [[VNSequenceRequestHandler alloc] init];
            VNDetectedObjectObservation *obs =
                [VNDetectedObjectObservation observationWithBoundingBox:box];
            track_req = [[VNTrackObjectRequest alloc]
                initWithDetectedObjectObservation:obs];
        }
        track_cx = (float)(minx + maxx + 1) / 2.0f;
        track_cy = (float)(miny + maxy + 1) / 2.0f;
        track_active = 1;
        return 0;
    }
    CVPixelBufferRef input = matte_input_buffer(rgb, w, h, stride);
    if (input == NULL) { matte_track_drop(); return -1; }
    int rc = 0;
    @autoreleasepool {
        NSError *err = nil;
        BOOL ok = [track_handler performRequests:@[track_req]
                                   onCVPixelBuffer:input error:&err];
        if (!ok || err != nil) {
            fprintf(stderr, "matte: track Vision failed: %s\n",
                    err != nil ? [[err localizedDescription] UTF8String] : "unknown error");
            matte_track_drop();
            rc = -1;
            goto done;
        }
        NSArray<VNObservation *> *results = track_req.results;
        if (results.count == 0 || ![results[0] isKindOfClass:[VNDetectedObjectObservation class]]) {
            matte_track_drop();
            goto done;
        }
        VNDetectedObjectObservation *obs = (VNDetectedObjectObservation *)results[0];
        CGRect box = obs.boundingBox;
        if (obs.confidence < 0.3f || box.origin.x <= 0.0 || box.origin.y <= 0.0 ||
            box.origin.x + box.size.width >= 1.0 || box.origin.y + box.size.height >= 1.0) {
            matte_track_drop();
            goto done;
        }
        float ncx = (float)((box.origin.x + box.size.width / 2.0) * w);
        float ncy = (float)((1.0 - (box.origin.y + box.size.height / 2.0)) * h);
        *dx = ncx - track_cx;
        *dy = ncy - track_cy;
        track_cx = ncx; track_cy = ncy;
        track_req.inputObservation = obs;
        rc = 1;
    }
done:
    CFRelease(input);
    return rc;
}

int matte_height(const float *mask, int w, int h, float *out)
{
    if (mask == NULL || out == NULL || w <= 0 || h <= 0) return -1;
    int bw = (w + 7) / 8, bh = (h + 7) / 8;
    size_t n = (size_t)bw * (size_t)bh;
    float *dist = (float *)malloc(n * sizeof(float));
    float *tmp = (float *)malloc(n * sizeof(float));
    if (dist == NULL || tmp == NULL) {
        free(dist); free(tmp);
        return -1;
    }
    for (int by = 0; by < bh; by++) {
        for (int bx = 0; bx < bw; bx++) {
            double sum = 0.0; int cnt = 0;
            for (int y = by * 8; y < by * 8 + 8 && y < h; y++)
                for (int x = bx * 8; x < bx * 8 + 8 && x < w; x++) {
                    sum += mask[(size_t)y * w + x]; cnt++;
                }
            dist[(size_t)by * bw + bx] = (cnt > 0 && sum / cnt > 0.5) ? 1e9f : 0.0f;
        }
    }
    for (int by = 0; by < bh; by++)
        for (int bx = 0; bx < bw; bx++) {
            size_t i = (size_t)by * bw + bx;
            if (dist[i] == 0.0f) continue;
            float d = dist[i];
            if (bx > 0) d = fminf(d, dist[i - 1] + 1.0f);
            if (by > 0) d = fminf(d, dist[i - bw] + 1.0f);
            if (bx > 0 && by > 0) d = fminf(d, dist[i - bw - 1] + 1.414f);
            if (bx + 1 < bw && by > 0) d = fminf(d, dist[i - bw + 1] + 1.414f);
            dist[i] = d;
        }
    for (int by = bh - 1; by >= 0; by--)
        for (int bx = bw - 1; bx >= 0; bx--) {
            size_t i = (size_t)by * bw + bx;
            if (dist[i] == 0.0f) continue;
            float d = dist[i];
            if (bx + 1 < bw) d = fminf(d, dist[i + 1] + 1.0f);
            if (by + 1 < bh) d = fminf(d, dist[i + bw] + 1.0f);
            if (bx + 1 < bw && by + 1 < bh) d = fminf(d, dist[i + bw + 1] + 1.414f);
            if (bx > 0 && by + 1 < bh) d = fminf(d, dist[i + bw - 1] + 1.414f);
            dist[i] = d;
        }
    float R = 60.0f * (float)w / 720.0f / 8.0f;
    for (size_t i = 0; i < n; i++) {
        float t = fminf(dist[i] / R, 1.0f);
        out[i] = sqrtf(1.0f - (1.0f - t) * (1.0f - t));
    }
    free(dist);
    for (int pass = 0; pass < 2; pass++) {
        for (int by = 0; by < bh; by++)
            for (int bx = 0; bx < bw; bx++) {
                double sum = 0.0;
                for (int dy = -1; dy <= 1; dy++) {
                    int yy = by + dy; if (yy < 0) yy = 0; if (yy >= bh) yy = bh - 1;
                    for (int dx = -1; dx <= 1; dx++) {
                        int xx = bx + dx; if (xx < 0) xx = 0; if (xx >= bw) xx = bw - 1;
                        sum += out[(size_t)yy * bw + xx];
                    }
                }
                tmp[(size_t)by * bw + bx] = (float)(sum / 9.0);
            }
        memcpy(out, tmp, n * sizeof(float));
    }
    free(tmp);
    return 0;
}
