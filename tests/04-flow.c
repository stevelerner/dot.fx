/* tests/04-flow.c: core/flow.c flow_field() — contour orientation from the
 * smoothed structure tensor. Build + run:
 *   cc -std=c99 -O2 -Wall -Wextra -Werror -Icore -o /tmp/flowtest tests/04-flow.c core/flow.c -lm && /tmp/flowtest
 */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "flow.h"

#define PI 3.14159265358979f

static int fails = 0;
#define CHECK(cond, ...) do { if (!(cond)) { fails++; printf("FAIL: " __VA_ARGS__); printf("\n"); } } while (0)

/* angular distance between two orientations (mod pi) */
static float adist(float a, float b)
{
    float d = fmodf(fabsf(a - b), PI);
    return d < PI - d ? d : PI - d;
}

static float *img(int w, int h) { return calloc((size_t)w * (size_t)h, sizeof(float)); }

int main(void)
{
    const int W = 96, H = 80;
    float *L = img(W, H), *A = img(W, H), *C = img(W, H);

    /* 1. vertical stripes (luma varies along x) -> contour runs along y: pi/2 */
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            L[y * W + x] = 0.5f + 0.5f * sinf((float)x * 0.4f);
    CHECK(flow_field(L, W, H, 3, A, C) == 0, "vertical stripes: returned non-zero");
    int bad = 0;
    for (int y = 10; y < H - 10; y++)
        for (int x = 10; x < W - 10; x++) {
            float a = A[y * W + x], c = C[y * W + x];
            if (!(a >= 0.0f && a < PI)) bad++;
            else if (adist(a, PI / 2) > 0.05f || c < 0.9f) bad++;
        }
    CHECK(bad == 0, "vertical stripes: %d interior pixels not at pi/2 with coherence >= 0.9", bad);

    /* 2. horizontal stripes -> contour along x: 0 */
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            L[y * W + x] = 0.5f + 0.5f * sinf((float)y * 0.4f);
    flow_field(L, W, H, 3, A, C);
    bad = 0;
    for (int y = 10; y < H - 10; y++)
        for (int x = 10; x < W - 10; x++)
            if (adist(A[y * W + x], 0.0f) > 0.05f || C[y * W + x] < 0.9f) bad++;
    CHECK(bad == 0, "horizontal stripes: %d interior pixels not at 0", bad);

    /* 3. diagonal stripes f(x + y): gradient along (1,1), contour along (1,-1) = 3pi/4
     * (angle measured from +x toward +y, image y pointing down) */
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            L[y * W + x] = 0.5f + 0.5f * sinf((float)(x + y) * 0.3f);
    flow_field(L, W, H, 3, A, C);
    bad = 0;
    for (int y = 10; y < H - 10; y++)
        for (int x = 10; x < W - 10; x++)
            if (adist(A[y * W + x], 0.75f * PI) > 0.05f) bad++;
    CHECK(bad == 0, "diagonal stripes: %d interior pixels not at 3pi/4", bad);

    /* 4. concentric rings: contour is tangent to the circle */
    const float cx = W / 2.0f, cy = H / 2.0f;
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            float r = sqrtf(((float)x - cx) * ((float)x - cx) + ((float)y - cy) * ((float)y - cy));
            L[y * W + x] = 0.5f + 0.5f * sinf(r * 0.5f);
        }
    flow_field(L, W, H, 3, A, C);
    for (int k = 0; k < 8; k++) {
        float th = (float)k * PI / 4.0f;
        int x = (int)lroundf(cx + 25.0f * cosf(th)), y = (int)lroundf(cy + 25.0f * sinf(th));
        float tangent = atan2f((float)x - cx, -((float)y - cy)); /* perpendicular to the radius */
        if (tangent < 0.0f) tangent += PI;
        if (tangent >= PI) tangent -= PI;
        CHECK(adist(A[y * W + x], tangent) < 0.1f,
              "rings: at (%d,%d) angle %.3f, tangent %.3f", x, y, A[y * W + x], tangent);
    }

    /* 5. flat image: coherence 0, angle in range */
    for (int i = 0; i < W * H; i++) L[i] = 0.3f;
    flow_field(L, W, H, 2, A, C);
    bad = 0;
    for (int i = 0; i < W * H; i++)
        if (C[i] != 0.0f || !(A[i] >= 0.0f && A[i] < PI)) bad++;
    CHECK(bad == 0, "flat: %d pixels with coherence != 0 or angle out of [0, pi)", bad);

    /* 6. noise: every output finite and in range; radius 0 accepted; deterministic */
    srand(7);
    for (int i = 0; i < W * H; i++) L[i] = (float)rand() / (float)RAND_MAX;
    float *A2 = img(W, H), *C2 = img(W, H);
    for (int r = 0; r <= 4; r += 4) {
        CHECK(flow_field(L, W, H, r, A, C) == 0, "noise r=%d: returned non-zero", r);
        flow_field(L, W, H, r, A2, C2);
        CHECK(memcmp(A, A2, sizeof(float) * (size_t)(W * H)) == 0 &&
              memcmp(C, C2, sizeof(float) * (size_t)(W * H)) == 0, "noise r=%d: not deterministic", r);
        bad = 0;
        for (int i = 0; i < W * H; i++)
            if (!(A[i] >= 0.0f && A[i] < PI) || !(C[i] >= 0.0f && C[i] <= 1.0f)) bad++;
        CHECK(bad == 0, "noise r=%d: %d outputs out of range or NaN", r, bad);
    }

    /* 7. smoothing raises coherence on noisy stripes (r=1 vs r=6: at r=0 a
     * single-pixel tensor is rank-1, so coherence is trivially 1) */
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            L[y * W + x] = 0.5f + 0.4f * sinf((float)x * 0.4f) + 0.2f * ((float)rand() / (float)RAND_MAX - 0.5f);
    flow_field(L, W, H, 1, A, C);
    double c0 = 0, c6 = 0;
    for (int i = 0; i < W * H; i++) c0 += C[i];
    flow_field(L, W, H, 6, A, C);
    for (int i = 0; i < W * H; i++) c6 += C[i];
    CHECK(c6 > c0, "smoothing: mean coherence r=6 (%.3f) not above r=1 (%.3f)", c6 / (W * H), c0 / (W * H));

    /* 8. bad arguments */
    CHECK(flow_field(NULL, W, H, 1, A, C) == -1, "NULL luma accepted");
    CHECK(flow_field(L, W, H, 1, NULL, C) == -1, "NULL angle accepted");
    CHECK(flow_field(L, W, H, 1, A, NULL) == -1, "NULL coherence accepted");
    CHECK(flow_field(L, 2, H, 1, A, C) == -1, "w < 3 accepted");
    CHECK(flow_field(L, W, 2, 1, A, C) == -1, "h < 3 accepted");
    CHECK(flow_field(L, W, H, -1, A, C) == -1, "radius < 0 accepted");

    /* 9. a full frame at a large radius in reasonable time (per-frame use) */
    const int FW = 720, FH = 1280;
    float *FL = img(FW, FH), *FA = img(FW, FH), *FC = img(FW, FH);
    for (int i = 0; i < FW * FH; i++) FL[i] = (float)(i % 251) / 251.0f;
    clock_t t0 = clock();
    CHECK(flow_field(FL, FW, FH, 16, FA, FC) == 0, "720x1280: returned non-zero");
    double secs = (double)(clock() - t0) / CLOCKS_PER_SEC;
    CHECK(secs < 0.5, "720x1280 radius 16 took %.3f s (box blur must not depend on radius)", secs);

    free(L); free(A); free(C); free(A2); free(C2); free(FL); free(FA); free(FC);
    if (fails == 0) printf("PASS: flow_field (9 groups)\n");
    return fails == 0 ? 0 : 1;
}
