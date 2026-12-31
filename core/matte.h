/* matte.h — `matte` look stage: Vision person segmentation (own file).
 *
 * The Vision front-end lives in core/matte.m, and the MSL for
 * the separate `look_matte` Metal kernel is in core/matte.metal. metal_fx.m only compiles the
 * kernel, uploads the mask, and dispatches it; it never touches Vision.
 * No CPU twin: --look is Metal only.
 */

#ifndef MATTE_H
#define MATTE_H

#include <stdint.h>

enum { MATTE_PERSON = 0, MATTE_ANY = 1 };
void matte_set_subject(int subject);  /* default MATTE_PERSON */
int matte_get_subject(void);
void matte_begin_frame(int frame);    /* frame 0 clears all tracking memory */

/* MSL source for the `look_matte` kernel (see matte.metal). */
const char *matte_msl(void);

/* Segment `rgb` (w*h RGB24, row stride `stride`) with
 * VNGeneratePersonSegmentationRequest and return a caller-owned
 * w*h float array of person probability (1 = person, 0 = background),
 * sampled nearest from the mask Vision returns. Returns 0 on success.
 * On any Vision failure (request creation, perform, missing result)
 * prints to stderr and returns -1: matte fails loudly, never falls
 * back to an unmasked frame. The caller frees the array. */

int matte_mask(const uint8_t *rgb, int w, int h, int stride,
               float **mask_out);

/* Largest face in the frame: centre and box height in px, y down.
 * Returns 1 found, 0 no face, -1 Vision failed (message on stderr). */
int matte_face(const uint8_t *rgb, int w, int h, int stride,
               float *cx, float *cy, float *size);

/* Face for the current subject: person uses matte_face; any tries
 * matte_face first, then the animal head. Same arguments and results. */
int matte_head(const uint8_t *rgb, int w, int h, int stride,
               float *cx, float *cy, float *size);

/* Movement of the chosen subject since the last frame, px, y down.
 * 1 tracked, 0 no movement known (dx = dy = 0), -1 Vision failed. */
int matte_track(const uint8_t *rgb, int w, int h, int stride,
                const float *mask, float *dx, float *dy);

/* Rounded height from a subject mask. out holds
 * ((w + 7) / 8) * ((h + 7) / 8) floats, 0..1. 0 ok, -1 out of memory. */
int matte_height(const float *mask, int w, int h, float *out);

#endif /* MATTE_H */
