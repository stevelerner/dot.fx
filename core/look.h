/* look.h — dotpipe --look: Metal-only AE-style effect stacks (v3 plan).
 *
 * No CPU twin and no dual for --look (see AGENTS.md): determinism is
 * checked by repeat-run byte equality. Stages run on float4 frame
 * buffers between 8-bit upload and download.
 */

#ifndef LOOK_H
#define LOOK_H

#include "look_params.h"

/* Stage ids (MSL switch in core/metal_fx.m). New stages are appended. */
enum {
    LOOK_STAGE_IDENTITY = 0,
    LOOK_STAGE_CURVES = 1,
    LOOK_STAGE_EXPOSURE = 2,
    LOOK_STAGE_TRANSFORM = 3,
    LOOK_STAGE_CCBALL = 4,
    LOOK_STAGE_TINT = 5,
    LOOK_STAGE_GLOW = 6,
    LOOK_STAGE_QCA = 7,
    LOOK_STAGE_DIFFUSE = 8,
    LOOK_STAGE_EDGES = 9,
    LOOK_STAGE_RADIALBLUR = 10,
    LOOK_STAGE_COMPOSITE = 11,
    LOOK_STAGE_HUESHIFT = 12,
    LOOK_STAGE_BANDS = 13,
    LOOK_STAGE_GRADMAP = 14,
    LOOK_STAGE_PULSE = 15,
    LOOK_STAGE_ROWTEAR = 16,
    LOOK_STAGE_RGBDOTS = 17,
    LOOK_STAGE_SCAN = 18,
    LOOK_STAGE_SPARKLE = 19,
    LOOK_STAGE_MATTE = 20,
    LOOK_STAGE_DASHES = 21,
    LOOK_STAGE_COUNT
};

typedef struct {
    int stage;   /* LOOK_STAGE_* */
    float p[LOOK_NPARAMS];  /* float parameters, in stage order (see each step) */
    int i[4];    /* int parameters */
} look_stage_t;

/* Run a stack on rgb (in place). 0 = success, -1 = Metal unavailable /
 * bad arguments / unknown stage. Never falls back to CPU. */
int metal_look(uint8_t *rgb, int width, int height, int stride,
               const look_stage_t *stages, int nstages, int frame);

#endif /* LOOK_H */
