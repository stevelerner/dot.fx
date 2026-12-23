#include <math.h>
#include <stdlib.h>

#include "motion.h"

static int better(int dx, int dy, int bdx, int bdy)
{
    int cand = abs(dx) + abs(dy);
    int best = abs(bdx) + abs(bdy);
    if (cand != best) return cand < best;
    if (dy != bdy) return dy < bdy;
    return dx < bdx;
}

int motion_field(const float *prev, const float *cur, int w, int h, int block, int range, int *out_dx, int *out_dy)
{
    int nbx, nby;
    int bx, by;

    if (prev == NULL || cur == NULL || out_dx == NULL || out_dy == NULL ||
        block < 1 || range < 0 || w < block || h < block) {
        return -1;
    }

    nbx = w / block;
    nby = h / block;

    for (by = 0; by < nby; by++) {
        for (bx = 0; bx < nbx; bx++) {
            int x0 = bx * block;
            int y0 = by * block;
            int best_dx = 0;
            int best_dy = 0;
            double best_sad = 0.0;
            int have_best = 0;
            int dy, dx;

            for (dy = -range; dy <= range; dy++) {
                for (dx = -range; dx <= range; dx++) {
                    double sad = 0.0;
                    int yy, xx;

                    for (yy = 0; yy < block; yy++) {
                        int y = y0 + yy;
                        int py = y - dy;
                        if (py < 0) py = 0;
                        else if (py >= h) py = h - 1;
                        for (xx = 0; xx < block; xx++) {
                            int x = x0 + xx;
                            int px = x - dx;
                            if (px < 0) px = 0;
                            else if (px >= w) px = w - 1;
                            double diff = (double)cur[y * w + x] - (double)prev[py * w + px];
                            sad += fabs(diff);
                        }
                    }

                    if (!have_best || sad < best_sad ||
                        (sad == best_sad && better(dx, dy, best_dx, best_dy))) {
                        best_sad = sad;
                        best_dx = dx;
                        best_dy = dy;
                        have_best = 1;
                    }
                }
            }

            out_dx[by * nbx + bx] = best_dx;
            out_dy[by * nbx + bx] = best_dy;
        }
    }

    return 0;
}
