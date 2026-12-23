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

int matte_mask(const uint8_t *rgb, int w, int h, int stride, float **mask_out)
{
    if (rgb == NULL || mask_out == NULL || w <= 0 || h <= 0 || stride < w * 3)
        return -1;
    *mask_out = NULL;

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
