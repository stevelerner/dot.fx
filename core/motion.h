#ifndef MOTION_H
#define MOTION_H

/* Per-block motion (dx, dy) between two w*h luma planes, by full-search
 * block matching (minimum sum of absolute differences) over displacements
 * in [-range, range] in both axes. Blocks are `block` x `block` pixels
 * (leftover right/bottom pixels ignored); out_dx/out_dy hold
 * (w / block) * (h / block) ints, row-major by block. Returns 0, or -1 on
 * bad arguments (NULL, block < 1, range < 0, w/h < block). */
int motion_field(const float *prev, const float *cur, int w, int h, int block, int range, int *out_dx, int *out_dy);

#endif /* MOTION_H */
