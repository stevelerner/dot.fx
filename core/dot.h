/* dot.h — dot family parameter structs. Metal-only: implementations in
 * core/metal_fx.m (see metal_fx.h). */

#ifndef DOT_H
#define DOT_H

#include <stdint.h>

/* dot.gate — the static dot map: subject-gated dot field with a slow
 * per-dot wobble. */
typedef struct {
    int size;   /* >= 1, dot pitch in px (grid step = size/2, disc r = step*0.8) */
    int speed;  /* >= 0, wobble amplitude in px (0 = static) */
    int gate;   /* 1..100, subject-gate knee x100 (binary threshold on local contrast, inside the subject region) */
} dotgate_params_t;

/* dot.portal — the subject turned INTO dots (contrast dot.gate, which
 * renders the subject BEHIND a gap-free dot screen). Dots are separated
 * (fill < 50), sized by local tone, and displaced along the local luma
 * gradient, so the subject reads as a population of discrete particles
 * describing a 3D form. Time-invariant: the field moves because the
 * subject does. */
typedef struct {
    int size;      /* >= 1, dot pitch in px (grid step = size/2) */
    int fill;      /* 0..100, dot radius as % of step (80 = dot.gate's radius) */
    int gate;      /* 1..100, subject-gate knee x100 (binary threshold on local contrast, inside the subject region) */
    int halftone;  /* 0..100, how strongly radius tracks tone */
    int relief;    /* 0..200, gradient displacement as % of step */
    int level;     /* 0..200, brightness gain x100 (100 = 1x, 200 = 2x) */
    int color;     /* 0..360, dot hue in degrees (125 = green; 360 = white, no tint) */
    int color2;    /* 0..360, highlight hue (360 = white); blended in by shade — shadow-leaning dots pull toward `color`, lit-leaning toward `color2`; == color (the default) = flat hue, byte-identical */
    int crisp;     /* 0..100, silhouette sharpening: high local-contrast dots shrink by up to crisp% of their radius; 0 = off = byte-identical */
    int glow;      /* 0..100, aura around each dot (radius x(1+g/100), colour x g/400); 0 = off */
    int shape;     /* 0..3: 0 round (today), 1 dash, 2 ring, 3 cross, oriented along the local contour */
    int aspect;    /* 100..500, dash/cross arm length as % of the dot radius; 0 = 300 */
    int layout;    /* 0 grid (today), 1 stipple: blue-noise sites, tone sets how many dots (not how big); 0 = byte-identical */
    int depth;     /* 0..100, second under-layer at pitch*1.6, relief negated/scaled by this, colours x0.6; 0 = off (no layer unless split > 0) */
    int split;     /* >= 0 px, anaglyph offset: layer 1 flat `color` at x+split, layer 2 flat `color2` at x-split, shift after the subject test; 0 = off */
} dotportal_params_t;

/* dot.spacengrave — engraved scanline overlay (plan/spacengrave.md):
 * a line-screen of additive near-white ink over a dimmed source (dim:
 * 0 = photo fully visible, 100 = pure black behind, as in dot.gate /
 * dot.portal). Vertical period only (pitch = size px); per-pixel
 * coverage = `line` bias - `grain` * local contrast (texture breaks the
 * line into irregular dashes) + `halftone` tone shading (darker = more
 * break-up), dithered per (x, y) pixel (fx_hash), so partial coverage
 * renders as dashes, not a dimmer line (the per-y dither keeps the
 * dashes from correlating into vertical bars). Ink brightness tracks
 * local tone, so the lines themselves carry the shading. `gate`
 * restricts the ink to the subject region (portal_split + the same
 * contrast knee dot.gate / dot.portal use): 0 = full-frame ink, 1..100
 * = subject only — the engraved subject on black, dots-for-lines.
 * Off-stroke pixels pass the (dimmed) source through. Time-invariant;
 * size = 0 = identity. */
typedef struct {
    int size;      /* 0 = off (identity), else >= 2, scanline pitch in px */
    int fill;      /* 0..100, stroke width as % of the pitch */
    int halftone;  /* 0..100, how strongly coverage tracks tone (engraved shading) */
    int line;      /* 0..100, baseline coverage — how solid the lines are everywhere */
    int level;     /* 0..200, ink brightness x100 (100 = 1x, 200 = 2x) */
    int grain;     /* 0..100, how strongly local texture breaks the line into dashes */
    int color;     /* 0..360, hue in degrees (360 = white, no tint) */
    int dim;       /* 0..100, source dimming (0 = photo visible, 100 = black behind) */
    int gate;      /* 0 = full-frame ink; 1..100 = subject-gated knee x100 (dot.portal's gate) */
    int texture;   /* 0..100, second dash layer: half-pitch/half-width strokes with baseline coverage = this %; 0 = off = byte-identical to the single layer */
    int contour;   /* 0..100, blend the stroke coordinate from rows toward level sets of the smoothed luma (lines follow the form, never break); 0 = off = rows, byte-identical */
    int density;   /* 0..100, with contour > 0: level-set lines pack tighter in the shadows (up to 3x at black); 0 = even */
} dot_spacengrave_params_t;

#endif /* DOT_H */
