/* look.h — dotpipe --look: Metal-only AE-style effect stacks (v3 plan).
 *
 * No CPU twin and no dual for --look (see AGENTS.md): determinism is
 * checked by repeat-run byte equality. Stages run on float4 frame
 * buffers between 8-bit upload and download.
 */

#ifndef LOOK_H
#define LOOK_H

#include "look_params.h"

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
