/* flowtest.m — measure movement between neighbouring raw RGB24 frames.
 *
 * Usage: flowtest <width> <height>   raw RGB24 frames on stdin, results
 *        on stdout. flowtest <width> <height> --dump <file> also writes
 *        per-pair 4x4-block-averaged movement (picture px) to <file>:
 *        height/4 rows of width/4 (dx, dy) 32-bit float pairs, little
 *        endian, nothing else; width and height must be multiples of 4.
 *        flowtest --selftest runs a synthetic shift test.
 *        flowtest --probe <width> <height> reads one frame and probes
 *        Vision revisions and accuracy levels on synthetic shifts.
 *
 * For each pair A (earlier) and B (later), "movement" means: what is at
 * (x, y) in A is at (x + dx, y + dy) in B, y down. The Vision request
 * handler holds the FROM image (A) and the request's target is the TO
 * image (B): VNGenerateOpticalFlowRequest reports the movement from
 * the handler's image to the targeted image, so the vectors are used
 * as-is for movement A -> B. Do not change the self-test's expected
 * (5, 3).
 *
 * Metal-only project: this tool is Vision/CoreVideo only, no ARC.
 */

#import <Foundation/Foundation.h>
#import <Vision/Vision.h>
#import <CoreVideo/CoreVideo.h>

#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static double brightness_at(const uint8_t *px)
{
    return ((double)px[0] + (double)px[1] + (double)px[2]) / 3.0;
}

/* Bilinear brightness sample of frame b at (tx, ty), y down.
 * Returns 0 when the sample (or its neighbours) falls outside. */
static int sample_brightness(const uint8_t *b, int w, int h,
                             double tx, double ty, double *out)
{
    int x0, y0, x1, y1;
    double fx, fy;
    if (tx < 0.0 || ty < 0.0 || tx > (double)(w - 1) || ty > (double)(h - 1))
        return 0;
    x0 = (int)floor(tx);
    y0 = (int)floor(ty);
    x1 = (x0 + 1 < w) ? x0 + 1 : w - 1;
    y1 = (y0 + 1 < h) ? y0 + 1 : h - 1;
    fx = tx - (double)x0;
    fy = ty - (double)y0;
    {
        double v00 = brightness_at(b + ((size_t)y0 * (size_t)w + (size_t)x0) * 3u);
        double v10 = brightness_at(b + ((size_t)y0 * (size_t)w + (size_t)x1) * 3u);
        double v01 = brightness_at(b + ((size_t)y1 * (size_t)w + (size_t)x0) * 3u);
        double v11 = brightness_at(b + ((size_t)y1 * (size_t)w + (size_t)x1) * 3u);
        *out = v00 * (1.0 - fx) * (1.0 - fy) + v10 * fx * (1.0 - fy) +
               v01 * (1.0 - fx) * fy + v11 * fx * fy;
    }
    return 1;
}

static int cmp_double(const void *a, const void *b)
{
    double da = *(const double *)a;
    double db = *(const double *)b;
    return (da > db) - (da < db);
}

/* Caller owns the array; it is sorted in place. */
static double median_sorted(const double *a, size_t n)
{
    if (n % 2u == 1u)
        return a[n / 2u];
    return (a[n / 2u - 1u] + a[n / 2u]) / 2.0;
}

/* Wrap one RGB24 frame (stride w*3) in a 32BGRA CVPixelBuffer.
 * Returns NULL on failure, printing the reason. Caller CFReleases. */
static CVPixelBufferRef make_pixel_buffer(const uint8_t *rgb, int w, int h)
{
    NSDictionary *attrs = @{ (NSString *)kCVPixelBufferCGImageCompatibilityKey: @YES,
                             (NSString *)kCVPixelBufferCGBitmapContextCompatibilityKey: @YES,
                             (NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{} };
    CVPixelBufferRef pb = NULL;
    CVReturn rc = CVPixelBufferCreate(kCFAllocatorDefault, (size_t)w, (size_t)h,
                                      kCVPixelFormatType_32BGRA,
                                      (__bridge CFDictionaryRef)attrs, &pb);
    if (rc != kCVReturnSuccess || pb == NULL) {
        fprintf(stderr, "flowtest: CVPixelBufferCreate failed (rc=%d)\n", (int)rc);
        if (pb != NULL) CFRelease(pb);
        return NULL;
    }
    if (CVPixelBufferLockBaseAddress(pb, 0) != 0) {
        fprintf(stderr, "flowtest: CVPixelBufferLockBaseAddress (write) failed\n");
        CFRelease(pb);
        return NULL;
    }
    {
        uint8_t *dst = (uint8_t *)CVPixelBufferGetBaseAddress(pb);
        size_t rowBytes = (size_t)CVPixelBufferGetBytesPerRow(pb);
        int y, x;
        for (y = 0; y < h; y++) {
            const uint8_t *s = rgb + (size_t)y * (size_t)w * 3u;
            uint8_t *d = dst + (size_t)y * rowBytes;
            for (x = 0; x < w; x++) {
                d[4 * x + 0] = s[3 * x + 2]; /* B */
                d[4 * x + 1] = s[3 * x + 1]; /* G */
                d[4 * x + 2] = s[3 * x + 0]; /* R */
                d[4 * x + 3] = 255;
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(pb, 0);
    return pb;
}

/* Run one pair with the given Vision request revision and
 * computation accuracy. On success fills ms (Vision call only), still,
 * moved, the median movement dx, dy (picture px, A -> B, y down), and
 * the flow buffer's width and height. When dump_out is non-NULL it also
 * fills (w/4)*(h/4) (dx, dy) float pairs, row-major, each averaged over
 * every pixel of its 4x4 block from the picture-pixel movement above;
 * the caller guarantees w and h are multiples of 4. Returns 0 or -1. */
static int process_pair(const uint8_t *a, const uint8_t *b, int w, int h,
                        NSUInteger revision,
                        VNGenerateOpticalFlowRequestComputationAccuracy accuracy,
                        double *ms_out, double *still_out, double *moved_out,
                        double *dx_out, double *dy_out, int *fw_out, int *fh_out,
                        float *dump_out)
{
    if (fw_out != NULL) *fw_out = 0;
    if (fh_out != NULL) *fh_out = 0;
    CVPixelBufferRef pb_a = make_pixel_buffer(a, w, h);
    CVPixelBufferRef pb_b = NULL;
    int rc = -1;
    if (pb_a == NULL)
        return -1;
    pb_b = make_pixel_buffer(b, w, h);
    if (pb_b == NULL) {
        CFRelease(pb_a);
        return -1;
    }

    @autoreleasepool {
        VNGenerateOpticalFlowRequest *req =
            [[VNGenerateOpticalFlowRequest alloc]
                initWithTargetedCVPixelBuffer:pb_b options:@{}];
        VNImageRequestHandler *handler = NULL;
        double ms = 0.0;
        if (req == NULL) {
            fprintf(stderr, "flowtest: VNGenerateOpticalFlowRequest creation failed\n");
            goto done;
        }
        /* Handler = A (FROM), target = B (TO) (see file header). */
        req.revision = revision;
        req.computationAccuracy = accuracy;
        req.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float;
        handler = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:pb_a options:@{}];
        if (handler == NULL) {
            fprintf(stderr, "flowtest: VNImageRequestHandler creation failed\n");
            goto done;
        }
        {
            struct timespec t0, t1;
            NSError *err = nil;
            BOOL ok;
            clock_gettime(CLOCK_MONOTONIC, &t0);
            ok = [handler performRequests:@[req] error:&err];
            clock_gettime(CLOCK_MONOTONIC, &t1);
            ms = (double)(t1.tv_sec - t0.tv_sec) * 1000.0 +
                 (double)(t1.tv_nsec - t0.tv_nsec) / 1e6;
            if (!ok || err != nil) {
                fprintf(stderr, "flowtest: Vision performRequests failed: %s\n",
                        err != nil ? [[err localizedDescription] UTF8String]
                                   : "unknown error");
                goto done;
            }
        }
        {
            NSArray<VNPixelBufferObservation *> *results = req.results;
            CVPixelBufferRef flow = NULL;
            int fw, fh;
            size_t rowBytes;
            const float *base = NULL;
            double *dx_arr = NULL, *dy_arr = NULL;
            double still_sum = 0.0, moved_sum = 0.0;
            size_t moved_count = 0;
            int x, y;
            if (results.count == 0 || results[0] == nil ||
                results[0].pixelBuffer == NULL) {
                fprintf(stderr, "flowtest: Vision returned no optical flow\n");
                goto done;
            }
            flow = results[0].pixelBuffer; /* not retained */
            if (CVPixelBufferGetPixelFormatType(flow) !=
                kCVPixelFormatType_TwoComponent32Float) {
                fprintf(stderr, "flowtest: unsupported flow format %u\n",
                        (unsigned)CVPixelBufferGetPixelFormatType(flow));
                goto done;
            }
            fw = (int)CVPixelBufferGetWidth(flow);
            fh = (int)CVPixelBufferGetHeight(flow);
            rowBytes = (size_t)CVPixelBufferGetBytesPerRow(flow);
            if (fw <= 0 || fh <= 0 || rowBytes < (size_t)fw * 2u * sizeof(float) ||
                CVPixelBufferLockBaseAddress(flow, kCVPixelBufferLock_ReadOnly) != 0) {
                fprintf(stderr, "flowtest: flow buffer lock failed\n");
                goto done;
            }
            dx_arr = (double *)malloc((size_t)w * (size_t)h * sizeof(double));
            dy_arr = (double *)malloc((size_t)w * (size_t)h * sizeof(double));
            if (dx_arr == NULL || dy_arr == NULL) {
                fprintf(stderr, "flowtest: out of memory\n");
                free(dx_arr); free(dy_arr);
                CVPixelBufferUnlockBaseAddress(flow, 0);
                goto done;
            }
            double *block_dx = NULL, *block_dy = NULL;
            if (dump_out != NULL) {
                block_dx = (double *)calloc((size_t)(w / 4) * (size_t)(h / 4),
                                            sizeof(double));
                block_dy = (double *)calloc((size_t)(w / 4) * (size_t)(h / 4),
                                            sizeof(double));
                if (block_dx == NULL || block_dy == NULL) {
                    fprintf(stderr, "flowtest: out of memory\n");
                    free(block_dx); free(block_dy);
                    free(dx_arr); free(dy_arr);
                    CVPixelBufferUnlockBaseAddress(flow, 0);
                    goto done;
                }
            }
            base = (const float *)CVPixelBufferGetBaseAddress(flow);
            for (y = 0; y < h; y++) {
                /* Scale the lookup position into flow-buffer pixels; the
                 * movement below is scaled back into picture pixels. */
                double fy = (fh == 1) ? 0.0 : (double)y * (double)fh / (double)h;
                int fy0, fy1;
                double wy;
                if (fy > (double)(fh - 1)) fy = (double)(fh - 1);
                fy0 = (int)floor(fy);
                fy1 = (fy0 + 1 < fh) ? fy0 + 1 : fh - 1;
                wy = fy - (double)fy0;
                for (x = 0; x < w; x++) {
                    double fx = (fw == 1) ? 0.0 : (double)x * (double)fw / (double)w;
                    int fx0, fx1;
                    double wx, dx_raw, dy_raw, dx_px, dy_px;
                    double sampled;
                    if (fx > (double)(fw - 1)) fx = (double)(fw - 1);
                    fx0 = (int)floor(fx);
                    fx1 = (fx0 + 1 < fw) ? fx0 + 1 : fw - 1;
                    wx = fx - (double)fx0;
                    {
                        const float *p00 = base + ((size_t)fy0 * rowBytes / sizeof(float) +
                                                   (size_t)fx0 * 2u);
                        const float *p10 = base + ((size_t)fy0 * rowBytes / sizeof(float) +
                                                   (size_t)fx1 * 2u);
                        const float *p01 = base + ((size_t)fy1 * rowBytes / sizeof(float) +
                                                   (size_t)fx0 * 2u);
                        const float *p11 = base + ((size_t)fy1 * rowBytes / sizeof(float) +
                                                   (size_t)fx1 * 2u);
                        dx_raw = p00[0] * (1.0 - wx) * (1.0 - wy) +
                                 p10[0] * wx * (1.0 - wy) +
                                 p01[0] * (1.0 - wx) * wy +
                                 p11[0] * wx * wy;
                        dy_raw = p00[1] * (1.0 - wx) * (1.0 - wy) +
                                 p10[1] * wx * (1.0 - wy) +
                                 p01[1] * (1.0 - wx) * wy +
                                 p11[1] * wx * wy;
                    }
                    /* Raw vector points A -> B (see file header); use
                     * it as-is. */
                    dx_px = dx_raw * ((double)w / (double)fw);
                    dy_px = dy_raw * ((double)h / (double)fh);
                    dx_arr[(size_t)y * (size_t)w + (size_t)x] = dx_px;
                    dy_arr[(size_t)y * (size_t)w + (size_t)x] = dy_px;
                    if (dump_out != NULL) {
                        size_t bi = (size_t)(y / 4) * (size_t)(w / 4) + (size_t)(x / 4);
                        block_dx[bi] += dx_px;
                        block_dy[bi] += dy_px;
                    }
                    if (sample_brightness(b, w, h, (double)x + dx_px,
                                          (double)y + dy_px, &sampled)) {
                        moved_sum += fabs(brightness_at(a +
                            ((size_t)y * (size_t)w + (size_t)x) * 3u) - sampled);
                        moved_count++;
                    }
                    still_sum += fabs(brightness_at(a +
                        ((size_t)y * (size_t)w + (size_t)x) * 3u) -
                        brightness_at(b + ((size_t)y * (size_t)w + (size_t)x) * 3u));
                }
            }
            CVPixelBufferUnlockBaseAddress(flow, 0);
            *ms_out = ms;
            *still_out = still_sum / ((double)w * (double)h);
            *moved_out = (moved_count > 0) ? moved_sum / (double)moved_count : 0.0;
            qsort(dx_arr, (size_t)w * (size_t)h, sizeof(double), cmp_double);
            qsort(dy_arr, (size_t)w * (size_t)h, sizeof(double), cmp_double);
            *dx_out = median_sorted(dx_arr, (size_t)w * (size_t)h);
            *dy_out = median_sorted(dy_arr, (size_t)w * (size_t)h);
            *fw_out = fw;
            *fh_out = fh;
            if (dump_out != NULL) {
                size_t bi;
                for (bi = 0; bi < (size_t)(w / 4) * (size_t)(h / 4); bi++) {
                    dump_out[2u * bi] = (float)(block_dx[bi] / 16.0);
                    dump_out[2u * bi + 1u] = (float)(block_dy[bi] / 16.0);
                }
                free(block_dx); free(block_dy);
            }
            free(dx_arr); free(dy_arr);
            rc = 0;
        }
    done:
        [handler release];
        [req release];
    }
    CFRelease(pb_a);
    CFRelease(pb_b);
    return rc;
}

static int parse_positive(const char *s, int *out)
{
    char *end = NULL;
    long v;
    errno = 0;
    v = strtol(s, &end, 10);
    if (errno != 0 || end == s || *end != '\0' || v <= 0 || v > 100000)
        return -1;
    *out = (int)v;
    return 0;
}

/* ---- self-test: smooth random blobs, second shifted 5 right, 3 down ---- */
/* A coarse random grid bilinearly interpolated to full size: smooth
 * blobs with a gradient at (nearly) every pixel, so the median flow is
 * measured on textured pixels, not on flat background. */

static uint32_t rng_state = 0x12345678u;
static uint32_t rng_next(void)
{
    rng_state = rng_state * 1664525u + 1013904223u;
    return rng_state;
}
static double rng_unit(void) /* [0, 1) */
{
    return (double)(rng_next() >> 8) / 16777216.0;
}

static double grid_value(const double *grid, int gw, int gh, int w, int h,
                         double x, double y)
{
    double gx, gy;
    int ix0, iy0, ix1, iy1;
    double fx, fy;
    if (x < 0.0) x = 0.0;
    if (x > (double)(w - 1)) x = (double)(w - 1);
    if (y < 0.0) y = 0.0;
    if (y > (double)(h - 1)) y = (double)(h - 1);
    gx = (gw > 1) ? x * (double)(gw - 1) / (double)(w - 1) : 0.0;
    gy = (gh > 1) ? y * (double)(gh - 1) / (double)(h - 1) : 0.0;
    ix0 = (int)floor(gx); iy0 = (int)floor(gy);
    ix1 = (ix0 + 1 < gw) ? ix0 + 1 : gw - 1;
    iy1 = (iy0 + 1 < gh) ? iy0 + 1 : gh - 1;
    fx = gx - (double)ix0;
    fy = gy - (double)iy0;
    return grid[(size_t)iy0 * (size_t)gw + (size_t)ix0] * (1.0 - fx) * (1.0 - fy) +
           grid[(size_t)iy0 * (size_t)gw + (size_t)ix1] * fx * (1.0 - fy) +
           grid[(size_t)iy1 * (size_t)gw + (size_t)ix0] * (1.0 - fx) * fy +
           grid[(size_t)iy1 * (size_t)gw + (size_t)ix1] * fx * fy;
}

static void fill_image(uint8_t *img, int w, int h, const double *grid,
                       int gw, int gh, int shift_x, int shift_y)
{
    int x, y;
    for (y = 0; y < h; y++) {
        for (x = 0; x < w; x++) {
            double v = grid_value(grid, gw, gh, w, h,
                                  (double)(x - shift_x), (double)(y - shift_y));
            uint8_t c = (uint8_t)(v < 0.0 ? 0 : (v > 255.0 ? 255 : v + 0.5));
            uint8_t *px = img + ((size_t)y * (size_t)w + (size_t)x) * 3u;
            px[0] = c; px[1] = c; px[2] = c;
        }
    }
}

static int run_selftest(void)
{
    const int w = 720, h = 1280, gw = 23, gh = 41;
    const size_t nblocks = (size_t)(w / 4) * (size_t)(h / 4);
    double *grid = NULL;
    double *dump_dx_arr = NULL, *dump_dy_arr = NULL;
    float *dump_buf = NULL;
    uint8_t *a = NULL, *b = NULL;
    double ms = 0.0, still = 0.0, moved = 0.0, dx = 0.0, dy = 0.0;
    double dump_dx = 0.0, dump_dy = 0.0;
    int i, run, rc = 1, fw = 0, fh = 0, ok = 1;
    grid = (double *)malloc((size_t)gw * (size_t)gh * sizeof(double));
    a = (uint8_t *)malloc((size_t)w * (size_t)h * 3u);
    b = (uint8_t *)malloc((size_t)w * (size_t)h * 3u);
    dump_buf = (float *)malloc(nblocks * 2u * sizeof(float));
    dump_dx_arr = (double *)malloc(nblocks * sizeof(double));
    dump_dy_arr = (double *)malloc(nblocks * sizeof(double));
    if (grid == NULL || a == NULL || b == NULL || dump_buf == NULL ||
        dump_dx_arr == NULL || dump_dy_arr == NULL) {
        fprintf(stderr, "flowtest: out of memory\n");
        goto done;
    }
    for (i = 0; i < gw * gh; i++)
        grid[i] = rng_unit() * 255.0;
    fill_image(a, w, h, grid, gw, gh, 0, 0);
    fill_image(b, w, h, grid, gw, gh, 5, 3);
    for (run = 0; run < 3; run++) {
        size_t bi;
        dump_dx = 0.0;
        dump_dy = 0.0;
        if (process_pair(a, b, w, h, VNGenerateOpticalFlowRequestRevision1,
                         VNGenerateOpticalFlowRequestComputationAccuracyMedium,
                         &ms, &still, &moved, &dx, &dy, &fw, &fh,
                         dump_buf) != 0) {
            ok = 0;
            break;
        }
        for (bi = 0; bi < nblocks; bi++) {
            dump_dx_arr[bi] = (double)dump_buf[2u * bi];
            dump_dy_arr[bi] = (double)dump_buf[2u * bi + 1u];
        }
        qsort(dump_dx_arr, nblocks, sizeof(double), cmp_double);
        qsort(dump_dy_arr, nblocks, sizeof(double), cmp_double);
        dump_dx = median_sorted(dump_dx_arr, nblocks);
        dump_dy = median_sorted(dump_dy_arr, nblocks);
        if (fabs(dx - 5.0) > 0.5 || fabs(dy - 3.0) > 0.5 ||
            !(moved < 0.5 * still) || fabs(dump_dx - 5.0) > 0.5 ||
            fabs(dump_dy - 3.0) > 0.5)
            ok = 0;
    }
    if (ok) {
        printf("PASS: selftest ms=%.3f still=%.2f moved=%.2f dx=%.2f dy=%.2f "
               "dump_dx=%.2f dump_dy=%.2f\n",
               ms, still, moved, dx, dy, dump_dx, dump_dy);
        rc = 0;
    } else {
        printf("FAIL: selftest ms=%.3f still=%.2f moved=%.2f dx=%.2f dy=%.2f "
               "dump_dx=%.2f dump_dy=%.2f\n",
               ms, still, moved, dx, dy, dump_dx, dump_dy);
    }
done:
    free(grid); free(a); free(b);
    free(dump_buf); free(dump_dx_arr); free(dump_dy_arr);
    return rc;
}

/* Write src shifted shift_x right and shift_y down into dst (same
 * size); pixels that would come from outside repeat the edge. */
static void make_shifted(const uint8_t *src, uint8_t *dst, int w, int h,
                         int shift_x, int shift_y)
{
    int x, y;
    for (y = 0; y < h; y++) {
        int sy = y - shift_y;
        if (sy < 0) sy = 0;
        if (sy > h - 1) sy = h - 1;
        for (x = 0; x < w; x++) {
            int sx = x - shift_x;
            const uint8_t *s;
            uint8_t *d;
            if (sx < 0) sx = 0;
            if (sx > w - 1) sx = w - 1;
            s = src + ((size_t)sy * (size_t)w + (size_t)sx) * 3u;
            d = dst + ((size_t)y * (size_t)w + (size_t)x) * 3u;
            d[0] = s[0]; d[1] = s[1]; d[2] = s[2];
        }
    }
}

static int run_probe(const char *w_str, const char *h_str)
{
    int w, h;
    size_t frame_size;
    uint8_t *a = NULL, *b = NULL;
    const int shifts[2][2] = { { 5, 3 }, { 20, 12 } };
    const NSUInteger revisions[2] = {
        VNGenerateOpticalFlowRequestRevision1,
        VNGenerateOpticalFlowRequestRevision2 };
    const char *rev_names[2] = { "1", "2" };
    const VNGenerateOpticalFlowRequestComputationAccuracy accuracies[4] = {
        VNGenerateOpticalFlowRequestComputationAccuracyLow,
        VNGenerateOpticalFlowRequestComputationAccuracyMedium,
        VNGenerateOpticalFlowRequestComputationAccuracyHigh,
        VNGenerateOpticalFlowRequestComputationAccuracyVeryHigh };
    const char *acc_names[4] = { "Low", "Medium", "High", "VeryHigh" };
    int any_fail = 0, rc = 1, si, ri, ai;
    if (parse_positive(w_str, &w) != 0 || parse_positive(h_str, &h) != 0) {
        fprintf(stderr, "flowtest: --probe needs positive <width> <height>\n");
        return 1;
    }
    frame_size = (size_t)w * (size_t)h * 3u;
    a = (uint8_t *)malloc(frame_size);
    b = (uint8_t *)malloc(frame_size);
    if (a == NULL || b == NULL) {
        fprintf(stderr, "flowtest: out of memory\n");
        goto done;
    }
    {
        size_t n = fread(a, 1, frame_size, stdin);
        if (n < frame_size) {
            fprintf(stderr, "flowtest: partial frame\n");
            goto done;
        }
    }
    for (si = 0; si < 2; si++) {
        printf("shift=%d,%d\n", shifts[si][0], shifts[si][1]);
        fflush(stdout);
        make_shifted(a, b, w, h, shifts[si][0], shifts[si][1]);
        for (ri = 0; ri < 2; ri++) {
            for (ai = 0; ai < 4; ai++) {
                double ms, still, moved, dx, dy;
                double ms1, still1, moved1, dx1, dy1;
                int fw, fh, fw1, fh1, rc1, rc2;
                rc1 = process_pair(a, b, w, h, revisions[ri], accuracies[ai],
                                   &ms1, &still1, &moved1, &dx1, &dy1,
                                   &fw1, &fh1, NULL);
                rc2 = process_pair(a, b, w, h, revisions[ri], accuracies[ai],
                                   &ms, &still, &moved, &dx, &dy, &fw, &fh,
                                   NULL);
                if (rc1 != 0 || rc2 != 0) {
                    printf("rev=%s acc=%s failed\n",
                           rev_names[ri], acc_names[ai]);
                    any_fail = 1;
                } else {
                    printf("rev=%s acc=%s buffer=%dx%d ms=%.3f still=%.2f "
                           "moved=%.2f dx=%.2f dy=%.2f\n",
                           rev_names[ri], acc_names[ai], fw, fh,
                           ms, still, moved, dx, dy);
                }
            }
        }
    }
    rc = any_fail ? 1 : 0;
done:
    free(a); free(b);
    return rc;
}

int main(int argc, char **argv)
{
    int w, h;
    size_t frame_size, cap = 0, count = 0;
    double *ms_arr = NULL, *still_arr = NULL, *moved_arr = NULL;
    double slowest_ms = 0.0;
    uint8_t *prev = NULL, *cur = NULL;
    int dump_requested = 0, pairs = 0, rc = 1, i;
    FILE *dump_fp = NULL;
    float *dump_buf = NULL;
    size_t dump_floats = 0;

    if (argc == 2 && strcmp(argv[1], "--selftest") == 0)
        return run_selftest();
    if (argc == 4 && strcmp(argv[1], "--probe") == 0)
        return run_probe(argv[2], argv[3]);
    if (argc == 5 && strcmp(argv[3], "--dump") == 0) {
        if (parse_positive(argv[1], &w) != 0 ||
            parse_positive(argv[2], &h) != 0) {
            fprintf(stderr, "usage: %s <width> <height> [--dump <file>] | "
                            "--selftest | --probe <width> <height>\n",
                    (argc > 0) ? argv[0] : "flowtest");
            return 1;
        }
        if (w % 4 != 0 || h % 4 != 0) {
            fprintf(stderr, "flowtest: --dump needs width and height "
                            "multiples of 4\n");
            return 1;
        }
        dump_requested = 1;
    } else if (argc != 3 ||
               parse_positive(argv[1], &w) != 0 ||
               parse_positive(argv[2], &h) != 0) {
        fprintf(stderr, "usage: %s <width> <height> [--dump <file>] | "
                        "--selftest | --probe <width> <height>\n",
                (argc > 0) ? argv[0] : "flowtest");
        return 1;
    }
    if (dump_requested) {
        dump_fp = fopen(argv[4], "wb");
        if (dump_fp == NULL) {
            fprintf(stderr, "flowtest: cannot open dump file '%s': %s\n",
                    argv[4], strerror(errno));
            return 1;
        }
        dump_floats = (size_t)(w / 4) * (size_t)(h / 4) * 2u;
        dump_buf = (float *)malloc(dump_floats * sizeof(float));
        if (dump_buf == NULL) {
            fprintf(stderr, "flowtest: out of memory\n");
            goto done;
        }
    }
    frame_size = (size_t)w * (size_t)h * 3u;
    prev = (uint8_t *)malloc(frame_size);
    cur = (uint8_t *)malloc(frame_size);
    if (prev == NULL || cur == NULL) {
        fprintf(stderr, "flowtest: out of memory\n");
        goto done;
    }
    {
        size_t n = fread(prev, 1, frame_size, stdin);
        if (n == 0) {
            fprintf(stderr, "flowtest: fewer than two frames\n");
            goto done;
        }
        if (n < frame_size) {
            fprintf(stderr, "flowtest: partial frame\n");
            goto done;
        }
    }
    for (i = 0; ; i++) {
        size_t n = fread(cur, 1, frame_size, stdin);
        double ms, still, moved, dx, dy;
        int fw = 0, fh = 0;
        uint8_t *tmp;
        if (n == 0)
            break;
        if (n < frame_size) {
            fprintf(stderr, "flowtest: partial frame\n");
            goto done;
        }
        if (process_pair(prev, cur, w, h, VNGenerateOpticalFlowRequestRevision1,
                         VNGenerateOpticalFlowRequestComputationAccuracyMedium,
                         &ms, &still, &moved, &dx, &dy, &fw, &fh,
                         dump_requested ? dump_buf : NULL) != 0)
            goto done;
        printf("f=%d ms=%.3f still=%.2f moved=%.2f dx=%.2f dy=%.2f\n",
               i, ms, still, moved, dx, dy);
        if (dump_requested &&
            fwrite(dump_buf, sizeof(float), dump_floats, dump_fp) != dump_floats) {
            fprintf(stderr, "flowtest: dump write failed: %s\n", strerror(errno));
            goto done;
        }
        if (count == cap) {
            size_t ncap = (cap == 0) ? 16u : cap * 2u;
            double *p;
            p = (double *)realloc(ms_arr, ncap * sizeof(double));
            if (p == NULL) { fprintf(stderr, "flowtest: out of memory\n"); goto done; }
            ms_arr = p;
            p = (double *)realloc(still_arr, ncap * sizeof(double));
            if (p == NULL) { fprintf(stderr, "flowtest: out of memory\n"); goto done; }
            still_arr = p;
            p = (double *)realloc(moved_arr, ncap * sizeof(double));
            if (p == NULL) { fprintf(stderr, "flowtest: out of memory\n"); goto done; }
            moved_arr = p;
            cap = ncap;
        }
        ms_arr[count] = ms;
        still_arr[count] = still;
        moved_arr[count] = moved;
        if (ms > slowest_ms) slowest_ms = ms;
        count++;
        pairs++;
        tmp = prev; prev = cur; cur = tmp; /* read next frame into old prev */
    }
    if (pairs == 0) {
        fprintf(stderr, "flowtest: fewer than two frames\n");
        goto done;
    }
    qsort(ms_arr, count, sizeof(double), cmp_double);
    qsort(still_arr, count, sizeof(double), cmp_double);
    qsort(moved_arr, count, sizeof(double), cmp_double);
    printf("summary median_ms=%.3f slowest_ms=%.3f median_still=%.2f median_moved=%.2f\n",
           median_sorted(ms_arr, count), slowest_ms,
           median_sorted(still_arr, count), median_sorted(moved_arr, count));
    rc = 0;
done:
    if (dump_fp != NULL && fclose(dump_fp) != 0 && rc == 0) {
        fprintf(stderr, "flowtest: dump close failed: %s\n", strerror(errno));
        rc = 1;
    }
    free(prev); free(cur);
    free(ms_arr); free(still_arr); free(moved_arr);
    free(dump_buf);
    return rc;
}
