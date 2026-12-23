/* tests/07a-motion.c: core/motion.c motion_field() — per-block motion by
 * full-search SAD block matching. Build + run:
 *   cc -std=c99 -O2 -Wall -Wextra -Werror -Icore -o /tmp/motiontest tests/07a-motion.c core/motion.c -lm && /tmp/motiontest
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "motion.h"

static int fails = 0;
#define CHECK(cond, ...) do { if (!(cond)) { fails++; printf("FAIL: " __VA_ARGS__); printf("\n"); } } while (0)

static int clampi(int v, int lo, int hi) { return v < lo ? lo : (v > hi ? hi : v); }

int main(void)
{
    const int W = 128, H = 96, B = 16, R = 4;
    const int NBX = W / B, NBY = H / B;
    float *prev = malloc(sizeof(float) * W * H), *cur = malloc(sizeof(float) * W * H);
    int dx[64], dy[64];

    /* random texture, smooth enough to have a unique SAD minimum */
    srand(11);
    for (int i = 0; i < W * H; i++) prev[i] = (float)(rand() % 1000) / 1000.0f;

    /* 1. content moved right 3, up 2: cur(x, y) = prev(x - 3, y + 2) -> (dx, dy) = (3, -2) */
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            cur[y * W + x] = prev[clampi(y + 2, 0, H - 1) * W + clampi(x - 3, 0, W - 1)];
    CHECK(motion_field(prev, cur, W, H, B, R, dx, dy) == 0, "shift: returned non-zero");
    int bad = 0;
    for (int by = 1; by < NBY - 1; by++)          /* interior blocks: no edge clamping inside the search */
        for (int bx = 1; bx < NBX - 1; bx++)
            if (dx[by * NBX + bx] != 3 || dy[by * NBX + bx] != -2) bad++;
    CHECK(bad == 0, "shift (3,-2): %d interior blocks wrong (first: %d,%d)", bad, dx[NBX + 1], dy[NBX + 1]);

    /* 2. identical frames -> every block (0, 0) */
    motion_field(prev, prev, W, H, B, R, dx, dy);
    bad = 0;
    for (int i = 0; i < NBX * NBY; i++) if (dx[i] != 0 || dy[i] != 0) bad++;
    CHECK(bad == 0, "identical: %d blocks not (0,0)", bad);

    /* 3. flat frames: every candidate ties at SAD 0 -> tie-break picks (0, 0) */
    for (int i = 0; i < W * H; i++) { prev[i] = 0.4f; cur[i] = 0.4f; }
    motion_field(prev, cur, W, H, B, R, dx, dy);
    bad = 0;
    for (int i = 0; i < NBX * NBY; i++) if (dx[i] != 0 || dy[i] != 0) bad++;
    CHECK(bad == 0, "flat: %d blocks not (0,0)", bad);

    /* 4. period-4 vertical stripes moved right 1: SAD 0 at dx = 1 and dx = -3 (any dy);
     * smallest |dx|+|dy| wins -> (1, 0) */
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            prev[y * W + x] = (float)(x % 4);
            cur[y * W + x] = (float)(((x - 1) % 4 + 4) % 4);
        }
    motion_field(prev, cur, W, H, B, R, dx, dy);
    bad = 0;
    for (int by = 1; by < NBY - 1; by++)
        for (int bx = 1; bx < NBX - 1; bx++)
            if (dx[by * NBX + bx] != 1 || dy[by * NBX + bx] != 0) bad++;
    CHECK(bad == 0, "stripes tie-break: %d interior blocks not (1,0)", bad);

    /* 5. tie order: an inverted checkerboard matches every (dx, dy) with dx + dy odd; the
     * |dx|+|dy| = 1 candidates (1,0), (-1,0), (0,1), (0,-1) tie, smallest dy wins -> (0, -1) */
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            prev[y * W + x] = (float)((x + y) % 2);
            cur[y * W + x] = (float)((x + y + 1) % 2);
        }
    motion_field(prev, cur, W, H, B, R, dx, dy);
    bad = 0;
    for (int by = 1; by < NBY - 1; by++)
        for (int bx = 1; bx < NBX - 1; bx++)
            if (dx[by * NBX + bx] != 0 || dy[by * NBX + bx] != -1) bad++;
    CHECK(bad == 0, "tie order: %d interior blocks not (0,-1) (first %d,%d)", bad, dx[NBX + 1], dy[NBX + 1]);

    /* 6. output bounded by range; remainder pixels ignored (W, H not multiples of B) */
    const int W2 = 70, H2 = 50;    /* 4 x 3 blocks of 16 */
    float *p2 = malloc(sizeof(float) * W2 * H2), *c2 = malloc(sizeof(float) * W2 * H2);
    for (int i = 0; i < W2 * H2; i++) { p2[i] = (float)(rand() % 1000); c2[i] = (float)(rand() % 1000); }
    int dx2[12], dy2[12];
    for (int i = 0; i < 12; i++) dx2[i] = dy2[i] = 99;
    CHECK(motion_field(p2, c2, W2, H2, B, 2, dx2, dy2) == 0, "70x50: returned non-zero");
    bad = 0;
    for (int i = 0; i < 12; i++) if (dx2[i] < -2 || dx2[i] > 2 || dy2[i] < -2 || dy2[i] > 2) bad++;
    CHECK(bad == 0, "70x50: %d blocks outside range 2 or unwritten", bad);

    /* 7. deterministic */
    int ex[12], ey[12];
    motion_field(p2, c2, W2, H2, B, 2, ex, ey);
    CHECK(memcmp(dx2, ex, sizeof ex) == 0 && memcmp(dy2, ey, sizeof ey) == 0, "not deterministic");

    /* 8. bad arguments */
    CHECK(motion_field(NULL, cur, W, H, B, R, dx, dy) == -1, "NULL prev accepted");
    CHECK(motion_field(prev, NULL, W, H, B, R, dx, dy) == -1, "NULL cur accepted");
    CHECK(motion_field(prev, cur, W, H, B, R, NULL, dy) == -1, "NULL out_dx accepted");
    CHECK(motion_field(prev, cur, W, H, B, R, dx, NULL) == -1, "NULL out_dy accepted");
    CHECK(motion_field(prev, cur, W, H, 0, R, dx, dy) == -1, "block 0 accepted");
    CHECK(motion_field(prev, cur, 8, H, B, R, dx, dy) == -1, "w < block accepted");
    CHECK(motion_field(prev, cur, W, 8, B, R, dx, dy) == -1, "h < block accepted");
    CHECK(motion_field(prev, cur, W, H, B, -1, dx, dy) == -1, "range < 0 accepted");

    /* 9. range 0 -> all (0, 0) */
    motion_field(p2, c2, W2, H2, B, 0, dx2, dy2);
    bad = 0;
    for (int i = 0; i < 12; i++) if (dx2[i] != 0 || dy2[i] != 0) bad++;
    CHECK(bad == 0, "range 0: %d blocks not (0,0)", bad);

    /* 10. per-frame cost at the swarm's working size (360x640 luma, block 8, range 6) */
    const int FW = 360, FH = 640;
    float *fp = malloc(sizeof(float) * FW * FH), *fc = malloc(sizeof(float) * FW * FH);
    for (int i = 0; i < FW * FH; i++) { fp[i] = (float)(rand() % 1000); fc[i] = (float)(rand() % 1000); }
    int *fdx = malloc(sizeof(int) * (FW / 8) * (FH / 8)), *fdy = malloc(sizeof(int) * (FW / 8) * (FH / 8));
    clock_t t0 = clock();
    CHECK(motion_field(fp, fc, FW, FH, 8, 6, fdx, fdy) == 0, "360x640: returned non-zero");
    double secs = (double)(clock() - t0) / CLOCKS_PER_SEC;
    CHECK(secs < 0.5, "360x640 block 8 range 6 took %.3f s", secs);

    free(prev); free(cur); free(p2); free(c2); free(fp); free(fc); free(fdx); free(fdy);
    if (fails == 0) printf("PASS: motion_field (10 groups)\n");
    return fails == 0 ? 0 : 1;
}
