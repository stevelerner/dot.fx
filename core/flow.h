#ifndef FLOW_H
#define FLOW_H

/* Contour direction (radians in [0, pi), from +x toward +y, y down) and
 * coherence in [0, 1] per pixel of a w*h luma plane, from Sobel gradients and
 * a box-smoothed structure tensor of half-width `radius` (0 = unsmoothed).
 * Returns 0, or -1 on bad arguments (NULL, w/h < 3, radius < 0) or OOM. */
/* In-place box blur of a w*h float plane, half-width `radius` (window
 * 2*radius+1), separable running sums, edges clamped; radius 0 = no-op.
 * Returns 0, or -1 on bad arguments (NULL, w/h < 1, radius < 0) or OOM. */
int flow_box_blur(float *plane, int w, int h, int radius);

int flow_field(const float *luma, int w, int h, int radius, float *out_angle, float *out_coh);

#endif /* FLOW_H */
