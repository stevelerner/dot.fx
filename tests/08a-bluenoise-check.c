/* tests/08a-bluenoise-check.c: properties of the generated blue-noise rank
 * tile. Compiled by tests/08a-bluenoise.sh against the header the tool wrote
 * (-include <generated header>), never against a hand-written copy. */
#include <math.h>
#include <stdint.h>
#include <stdio.h>

/* provided by the generated header: static const uint16_t bluenoise64[64 * 64]; */

static int fails = 0;
#define CHECK(cond, ...) do { if (!(cond)) { fails++; printf("FAIL: " __VA_ARGS__); printf("\n"); } } while (0)

/* min toroidal distance among the cells with rank < n */
static double min_dist(int n)
{
    int xs[4096], ys[4096], k = 0;
    for (int i = 0; i < 4096; i++)
        if (bluenoise64[i] < n) { xs[k] = i % 64; ys[k] = i / 64; k++; }
    double best = 1e9;
    for (int a = 0; a < k; a++)
        for (int b = a + 1; b < k; b++) {
            int dx = abs(xs[a] - xs[b]), dy = abs(ys[a] - ys[b]);
            if (dx > 32) dx = 64 - dx;
            if (dy > 32) dy = 64 - dy;
            double d = sqrt((double)(dx * dx + dy * dy));
            if (d < best) best = d;
        }
    return best;
}

int main(void)
{
    /* 1. a permutation of 0..4095 */
    static int seen[4096];
    int dup = 0;
    for (int i = 0; i < 4096; i++) {
        if (bluenoise64[i] >= 4096 || seen[bluenoise64[i]]++) dup++;
    }
    CHECK(dup == 0, "not a permutation of 0..4095 (%d bad entries)", dup);

    /* 2. sparse prefixes are well spread: min toroidal distance >= 0.5 x the hex-packing
     * spacing sqrt(2*4096 / (sqrt(3)*n)). Not checked at 1024 (quarter density): on a
     * 64x64 grid only a lattice avoids distance-1 neighbours there; group 3 covers it. */
    int ns[] = {16, 64, 256};
    for (int t = 0; t < 3; t++) {
        int n = ns[t];
        double ideal = sqrt(2.0 * 4096.0 / (sqrt(3.0) * n));
        double d = min_dist(n);
        CHECK(d >= 0.5 * ideal, "prefix %d: min distance %.2f < 0.5 x %.2f", n, d, ideal);
    }

    /* 3. no clumping: among the first 1024 ranks, every 8x8 window (64 windows) holds 16 +- 6 */
    int bad = 0;
    for (int wy = 0; wy < 8; wy++)
        for (int wx = 0; wx < 8; wx++) {
            int c = 0;
            for (int y = 0; y < 8; y++)
                for (int x = 0; x < 8; x++)
                    if (bluenoise64[(wy * 8 + y) * 64 + wx * 8 + x] < 1024) c++;
            if (c < 10 || c > 22) bad++;
        }
    CHECK(bad == 0, "first 1024 ranks: %d of 64 8x8 windows outside 16 +- 6", bad);

    /* 4. not a regular lattice: the first 256 ranks do not all share one x and one y residue mod 4 */
    int rx[4] = {0}, ry[4] = {0};
    for (int i = 0; i < 4096; i++)
        if (bluenoise64[i] < 256) { rx[(i % 64) % 4]++; ry[(i / 64) % 4]++; }
    int used_x = 0, used_y = 0;
    for (int r = 0; r < 4; r++) { used_x += rx[r] > 0; used_y += ry[r] > 0; }
    CHECK(used_x == 4 && used_y == 4, "first 256 ranks sit on a mod-4 lattice (x residues %d, y residues %d)", used_x, used_y);

    if (fails == 0) printf("PASS: bluenoise64 properties (4 groups)\n");
    return fails == 0 ? 0 : 1;
}
