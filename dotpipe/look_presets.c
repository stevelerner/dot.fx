/* dotpipe --look presets: stage names -> ids, stage defaults,
 * the preset tables and their builders, and the preset
 * animations. Moved unchanged from dotpipe.c (C3); die() and
 * look_anim_parse() live in dotpipe.c. */

#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "look.h"
#include "look_presets.h"

/* --look stage names -> ids. Stages not yet built return -1 (Step 0:
 * only the identity stage exists). */
static int look_stage_id(const char *name)
{
    if (strcmp(name, "identity") == 0) return LOOK_STAGE_IDENTITY;
    if (strcmp(name, "curves") == 0) return LOOK_STAGE_CURVES;
    if (strcmp(name, "exposure") == 0) return LOOK_STAGE_EXPOSURE;
    if (strcmp(name, "transform") == 0) return LOOK_STAGE_TRANSFORM;
    if (strcmp(name, "ccball") == 0) return LOOK_STAGE_CCBALL;
    if (strcmp(name, "tint") == 0) return LOOK_STAGE_TINT;
    if (strcmp(name, "glow") == 0) return LOOK_STAGE_GLOW;
    if (strcmp(name, "qca") == 0) return LOOK_STAGE_QCA;
    if (strcmp(name, "diffuse") == 0) return LOOK_STAGE_DIFFUSE;
    if (strcmp(name, "edges") == 0) return LOOK_STAGE_EDGES;
    if (strcmp(name, "radialblur") == 0) return LOOK_STAGE_RADIALBLUR;
    if (strcmp(name, "composite") == 0) return LOOK_STAGE_COMPOSITE;
    if (strcmp(name, "hueshift") == 0) return LOOK_STAGE_HUESHIFT;
    if (strcmp(name, "bands") == 0) return LOOK_STAGE_BANDS;
    if (strcmp(name, "gradmap") == 0) return LOOK_STAGE_GRADMAP;
    if (strcmp(name, "pulse") == 0) return LOOK_STAGE_PULSE;
    if (strcmp(name, "rowtear") == 0) return LOOK_STAGE_ROWTEAR;
    if (strcmp(name, "rgbdots") == 0) return LOOK_STAGE_RGBDOTS;
    if (strcmp(name, "scan") == 0) return LOOK_STAGE_SCAN;
    if (strcmp(name, "sparkle") == 0) return LOOK_STAGE_SPARKLE;
    if (strcmp(name, "matte") == 0) return LOOK_STAGE_MATTE;
    if (strcmp(name, "dashes") == 0) return LOOK_STAGE_DASHES;
    if (strcmp(name, "behind") == 0) return LOOK_STAGE_BEHIND;
    return -1;
}

void look_set_stage(look_stage_t *stages, char names[][24], int *n,
                           const char *name)
{
    int id = look_stage_id(name);
    if (id < 0)
        die("--look: unknown stage");
    if (*n >= 32) die("--look: too many stages");
    memset(&stages[*n], 0, sizeof(stages[*n]));
    stages[*n].stage = id;
    /* Defaults: AE values from ref/AE-STACKS.md (calibrated in Steps 3-8). */
    switch (id) {
    case LOOK_STAGE_CURVES:
        stages[*n].p[CU_PT0X] = 0.0f;  stages[*n].p[CU_PT0Y] = 0.0f;
        stages[*n].p[CU_PT1X] = 0.31f; stages[*n].p[CU_PT1Y] = 0.31f;
        stages[*n].p[CU_PT2X] = 0.69f; stages[*n].p[CU_PT2Y] = 0.84f;
        stages[*n].p[CU_PT3X] = 1.0f;  stages[*n].p[CU_PT3Y] = 1.0f;
        stages[*n].i[0] = 6; /* blue mid bump +0.06 */
        break;
    case LOOK_STAGE_EXPOSURE:
        stages[*n].p[EX_EXPOSURE] = 0.0f; stages[*n].p[EX_OFFSET] = 0.0f; stages[*n].p[EX_GAMMA] = 1.0f;
        break;
    case LOOK_STAGE_TRANSFORM:
        stages[*n].p[TF_SCALE] = 100.0f;
        break;
    case LOOK_STAGE_TINT:
        stages[*n].p[TI_WHITE_R] = 255.0f; stages[*n].p[TI_WHITE_G] = 255.0f; stages[*n].p[TI_WHITE_B] = 255.0f;
        stages[*n].p[TI_AMOUNT] = 1.0f;
        break;
    case LOOK_STAGE_QCA:
        stages[*n].p[QC_SCALE] = 100.0f;
        break;
    case LOOK_STAGE_CCBALL:
        stages[*n].p[CC_PITCH_PX] = 3.6f;   /* pitch_px */
        stages[*n].p[CC_SIZE] = 29.0f;  /* size % */
        stages[*n].p[CC_SHADING] = -100.0f; /* shading */
        stages[*n].p[CC_DISPLACE] = 58.0f;  /* displace */
        stages[*n].p[CC_PROPERTY] = 0.0f;   /* property: brightness */
        stages[*n].p[CC_SCATTER] = 0.0f;   /* scatter */
        stages[*n].p[CC_COLORING] = 0.0f;   /* coloring: Crisp */
        stages[*n].p[CC_KEY_LO] = 0.0f;  /* key_lo (0 with key_hi 0 = off) */
        stages[*n].p[CC_KEY_HI] = 0.0f;  /* key_hi */
        stages[*n].p[CC_RELIEF_R] = 0.0f;  /* relief_r px @720 (0 with relief_amp 0 = off) */
        stages[*n].p[CC_RELIEF_AMP] = 0.0f;  /* relief_amp */
        stages[*n].p[CC_SWAY_DEG] = 0.0f;  /* sway_deg (0 with sway_period 0 = off) */
        stages[*n].p[CC_SWAY_PERIOD] = 0.0f;  /* sway_period s */
        stages[*n].p[CC_ROWS] = 0.0f;  /* rows ratio (0 = off; row pitch = pitch_px * rows) */
        stages[*n].p[CC_SHIMMER] = 0.0f;  /* shimmer amplitude 0..1 (0 = off) */
        stages[*n].p[CC_SIZE_MIN] = 15.0f; /* size_min % */
        stages[*n].p[CC_SIZE_MAX] = 0.0f;  /* size_max % (0 = off) */
        stages[*n].p[CC_SIZE_GAMMA] = 0.5f;  /* size_gamma */
        stages[*n].p[CC_INK_FLOOR] = 0.55f; /* ink_floor */
        stages[*n].p[CC_CELL_AVG] = 1.0f;  /* cell_avg */
        stages[*n].p[CC_DETAIL] = 0.0f;  /* detail (0 or 1) */
        stages[*n].p[CC_FOLLOW] = 0.0f;  /* follow (0 or 1) */
        stages[*n].p[CC_BODY] = 0.0f;  /* body (0..1) */
        break;
    case LOOK_STAGE_DIFFUSE:
        stages[*n].p[DF_ERROR_ACROSS] = 0.7f; /* error_across */
        stages[*n].p[DF_COUNT] = 4.0f; /* palette colour count */
        stages[*n].i[0] = 0x000000; stages[*n].i[1] = 0x0E3A12;
        stages[*n].i[2] = 0x2E9E4A; stages[*n].i[3] = 0xB8FFC8;
        break;
    case LOOK_STAGE_EDGES:
        stages[*n].p[ED_AMOUNT] = 0.7f; /* amount */
        break;
    case LOOK_STAGE_RADIALBLUR:
        stages[*n].p[RB_AMOUNT] = 0.0f; /* amount (0 = off) */
        stages[*n].p[RB_TAPS] = 12.0f; /* taps */
        break;
    case LOOK_STAGE_COMPOSITE:
        stages[*n].p[CO_OPACITY] = 1.0f; /* opacity */
        stages[*n].p[CO_MODE] = 0.0f; /* mode: 0 Normal, 1 Add */
        break;
    case LOOK_STAGE_HUESHIFT:
        stages[*n].p[HU_ANGLE] = 0.0f; /* angle degrees */
        break;
    case LOOK_STAGE_BANDS:
        stages[*n].p[BA_PERIOD] = 64.0f; /* period px @1920 */
        stages[*n].p[BA_WIDTH] = 0.25f; /* width, fraction of period */
        stages[*n].p[BA_SPEED] = 0.0f;  /* speed px/frame */
        stages[*n].p[BA_GAIN] = 0.0f;  /* gain (0 = off) */
        stages[*n].p[BA_MODE] = 0.0f;  /* mode: 0 add, 1 multiply */
        break;
    case LOOK_STAGE_GRADMAP:
        stages[*n].p[GM_STOPS] = 0; stages[*n].p[GM_STOPS + 1] = 0; stages[*n].p[GM_STOPS + 2] = 0;
        stages[*n].p[GM_STOPS + 3] = 64; stages[*n].p[GM_STOPS + 4] = 64; stages[*n].p[GM_STOPS + 5] = 64;
        stages[*n].p[GM_STOPS + 6] = 128; stages[*n].p[GM_STOPS + 7] = 128; stages[*n].p[GM_STOPS + 8] = 128;
        stages[*n].p[GM_STOPS + 9] = 192; stages[*n].p[GM_STOPS + 10] = 192; stages[*n].p[GM_STOPS + 11] = 192;
        stages[*n].p[GM_STOPS + 12] = 255; stages[*n].p[GM_STOPS + 13] = 255; stages[*n].p[GM_STOPS + 14] = 255;
        stages[*n].p[GM_AMOUNT] = 1.0f;
        break;
    case LOOK_STAGE_PULSE:
        stages[*n].p[PU_PERIOD] = 2.0f; stages[*n].p[PU_DEPTH] = 0.0f; stages[*n].p[PU_POSTERIZE] = 0.0f; stages[*n].p[PU_LIFT] = 0.0f;
        break;
    case LOOK_STAGE_ROWTEAR:
        stages[*n].p[RT_AMOUNT] = 0.0f; stages[*n].p[RT_DUTY] = 0.5f; stages[*n].p[RT_BURSTS] = 6.0f; stages[*n].p[RT_BAND] = 24.0f;
        break;
    case LOOK_STAGE_RGBDOTS:
        stages[*n].p[RD_SPLIT] = 0.0f; stages[*n].p[RD_PITCH] = 8.0f; stages[*n].p[RD_STRENGTH] = 0.0f;
        break;
    case LOOK_STAGE_SCAN:
        stages[*n].p[SC_SPEED] = 0.2f; stages[*n].p[SC_THICKNESS] = 24.0f; stages[*n].p[SC_INTENSITY] = 0.5f;
        stages[*n].p[SC_MODE] = 0.0f; stages[*n].p[SC_WIDTH] = 0.15f;
        break;
    case LOOK_STAGE_SPARKLE:
        stages[*n].p[SP_PITCH] = 8.0f; stages[*n].p[SP_PROB] = 0.0f; stages[*n].p[SP_GAIN] = 1.0f;
        break;
    case LOOK_STAGE_MATTE:
        stages[*n].p[MA_LEVEL] = 0.0f; /* level 0..1; 0 = off, start 0.08 */
        break;
    case LOOK_STAGE_DASHES:
        stages[*n].p[DA_CARRY] = 0.9f;  /* carry 0..1 */
        stages[*n].p[DA_CELL_W] = 4.0f;  /* cell_w px @720 */
        stages[*n].p[DA_CELL_H] = 4.0f;  /* cell_h px @720 */
        stages[*n].p[DA_DASH_H] = 1.0f;  /* dash_h px @720 */
        stages[*n].p[DA_WAVE_AMP] = 0.0f;  /* wave_amp px @720 */
        stages[*n].p[DA_WAVE_PERIOD] = 40.0f; /* wave_period px @720 */
        stages[*n].p[DA_WAVE_SPEED] = 0.0f;  /* wave_speed bends/s */
        break;
    case LOOK_STAGE_GLOW:
        stages[*n].p[GL_THRESHOLD] = 20.0f; stages[*n].p[GL_RADIUS] = 10.0f; stages[*n].p[GL_INTENSITY] = 0.7f;
        break;
    case LOOK_STAGE_BEHIND:
        stages[*n].p[BH_GAIN] = 1.1f;     /* person brightness */
        stages[*n].p[BH_LEVEL] = 0.6f;    /* background brightness */
        stages[*n].p[BH_HALO] = 1.1f;     /* halo strength */
        stages[*n].p[BH_HALO_R] = 28.0f;  /* halo radius, px at 720 wide */
        stages[*n].p[BH_INSIDE] = 0.7f;   /* halo share on the person */
        stages[*n].p[BH_MASK_LO] = 0.5f;  /* cutout lo */
        stages[*n].p[BH_MASK_HI] = 0.85f; /* cutout hi */
        break;
    default: break;
    }
    strncpy(names[*n], name, 23);
    names[*n][23] = '\0';
    (*n)++;
}

/* ---- v5 presets: gradmap + new stages. Locked v4 presets above stay
 * untouched; these return 1 only for new names. ---- */
static void new_gradmap(look_stage_t *g, const float stops[15])
{
    for (int i = 0; i < 15; i++) g->p[i] = stops[i];
    g->p[GM_AMOUNT] = 1.0f;
}
static void new_glow_colour(look_stage_t *g, float r, float gg, float b, float amount)
{
    g->p[GL_COLOR_R] = r; g->p[GL_COLOR_G] = gg; g->p[GL_COLOR_B] = b; g->p[GL_AMOUNT] = amount;
}
static void new_contour(look_stage_t *cc, float amp, float period, float speed, float dir, float weight)
{
    cc->p[CC_CONTOUR_AMP] = amp; cc->p[CC_CONTOUR_PERIOD] = period; cc->p[CC_CONTOUR_SPEED] = speed; cc->p[CC_CONTOUR_DIR] = dir; cc->p[CC_CONTOUR_WEIGHT] = weight;
}
/* curves -> exposure 0.5 -> ccball -> gradmap -> glow x3 -> qca 101.5 */
static void new_base(look_stage_t *stages, char names[][24], int *n)
{
    look_set_stage(stages, names, n, "curves");
    look_set_stage(stages, names, n, "exposure");
    look_set_stage(stages, names, n, "ccball");
    look_set_stage(stages, names, n, "gradmap");
    look_set_stage(stages, names, n, "glow");
    look_set_stage(stages, names, n, "glow");
    look_set_stage(stages, names, n, "glow");
    look_set_stage(stages, names, n, "qca");
    stages[1].p[EX_EXPOSURE] = 0.5f;
    look_stage_t *cc = &stages[2];
    cc->p[CC_PITCH_PX] = 3.6f; cc->p[CC_SIZE] = 110.0f; cc->p[CC_SHADING] = -50.0f;
    cc->p[CC_DISPLACE] = 58.0f; cc->p[CC_PROPERTY] = 0.0f; cc->p[CC_SCATTER] = 0.0f; cc->p[CC_COLORING] = 0.0f;
    stages[4].p[GL_THRESHOLD] = 20.0f; stages[4].p[GL_RADIUS] = 10.0f;  stages[4].p[GL_INTENSITY] = 0.7f;
    stages[5].p[GL_THRESHOLD] = 40.0f; stages[5].p[GL_RADIUS] = 300.0f; stages[5].p[GL_INTENSITY] = 1.0f;
    stages[6].p[GL_THRESHOLD] = 60.0f; stages[6].p[GL_RADIUS] = 600.0f; stages[6].p[GL_INTENSITY] = 1.3f;
    stages[7].p[QC_SCALE] = 101.5f;
}
/* Like new_base but diffuse sits between ccball and gradmap. */
static void new_base_diffuse(look_stage_t *stages, char names[][24], int *n,
                             float error_across, const int palette[4])
{
    look_set_stage(stages, names, n, "curves");
    look_set_stage(stages, names, n, "exposure");
    look_set_stage(stages, names, n, "ccball");
    look_set_stage(stages, names, n, "diffuse");
    look_set_stage(stages, names, n, "gradmap");
    look_set_stage(stages, names, n, "glow");
    look_set_stage(stages, names, n, "glow");
    look_set_stage(stages, names, n, "glow");
    look_set_stage(stages, names, n, "qca");
    stages[1].p[EX_EXPOSURE] = 0.5f;
    look_stage_t *cc = &stages[2];
    cc->p[CC_PITCH_PX] = 3.6f; cc->p[CC_SIZE] = 110.0f; cc->p[CC_SHADING] = -50.0f;
    cc->p[CC_DISPLACE] = 58.0f; cc->p[CC_PROPERTY] = 0.0f; cc->p[CC_SCATTER] = 0.0f; cc->p[CC_COLORING] = 0.0f;
    stages[3].p[DF_ERROR_ACROSS] = error_across; stages[3].p[DF_COUNT] = 4.0f;
    for (int i = 0; i < 4; i++) stages[3].i[i] = palette[i];
    stages[5].p[GL_THRESHOLD] = 20.0f; stages[5].p[GL_RADIUS] = 10.0f;  stages[5].p[GL_INTENSITY] = 0.7f;
    stages[6].p[GL_THRESHOLD] = 40.0f; stages[6].p[GL_RADIUS] = 300.0f; stages[6].p[GL_INTENSITY] = 1.0f;
    stages[7].p[GL_THRESHOLD] = 60.0f; stages[7].p[GL_RADIUS] = 600.0f; stages[7].p[GL_INTENSITY] = 1.3f;
    stages[8].p[QC_SCALE] = 101.5f;
}
/* Post stages appended after the base stack. */
static void new_rowtear(look_stage_t *stages, char names[][24], int *n,
                        float amount, float duty, float bursts, float band)
{
    look_set_stage(stages, names, n, "rowtear");
    stages[*n - 1].p[RT_AMOUNT] = amount; stages[*n - 1].p[RT_DUTY] = duty;
    stages[*n - 1].p[RT_BURSTS] = bursts; stages[*n - 1].p[RT_BAND] = band;
}
static void new_pulse(look_stage_t *stages, char names[][24], int *n,
                      float period, float depth, float posterize)
{
    look_set_stage(stages, names, n, "pulse");
    stages[*n - 1].p[PU_PERIOD] = period; stages[*n - 1].p[PU_DEPTH] = depth; stages[*n - 1].p[PU_POSTERIZE] = posterize;
}
static void new_scan(look_stage_t *stages, char names[][24], int *n,
                     float speed, float thickness, float intensity, float mode, float width)
{
    look_set_stage(stages, names, n, "scan");
    stages[*n - 1].p[SC_SPEED] = speed; stages[*n - 1].p[SC_THICKNESS] = thickness;
    stages[*n - 1].p[SC_INTENSITY] = intensity; stages[*n - 1].p[SC_MODE] = mode; stages[*n - 1].p[SC_WIDTH] = width;
}
static void new_rgbdots(look_stage_t *stages, char names[][24], int *n,
                        float split, float pitch, float strength)
{
    look_set_stage(stages, names, n, "rgbdots");
    stages[*n - 1].p[RD_SPLIT] = split; stages[*n - 1].p[RD_PITCH] = pitch; stages[*n - 1].p[RD_STRENGTH] = strength;
}

/* Step 6, hologram type (Gate 2, ref/RECIPE.md SS4): the 36 buildable
 * hologram -x presets. Each is its base preset's existing stack exactly
 * (tint/gradmap, glow, qca, post stages, anims below), plus only the
 * Step 1 controls and a last matte stage. Texture comes only from the
 * ccball lattice / relief / sway: lines keep the base pitch/size with
 * rows 2.0; dots use pitch 8, size 60, rows 1. key 0.12/0.35,
 * relief 10px/150, sway 6deg/4s, shimmer 0.25, matte 0.08; the two
 * static presets have sway and shimmer off. Base post stages are kept
 * verbatim (scan for depthscan, sparkle for glitter, radialblur for
 * radialglitch, rowtear/pulse/hueshift where the base had them);
 * the contour ccball fields are zeroed -- only the mono base
 * had them, and texture must come from relief/sway only. No new
 * stage, no split, no bands. Originals untouched. */
void look_load_preset(const char *name, look_stage_t *stages,
                             char names[][24], int *n);
static const struct { const char *name; int dots; int no_sway_shimmer; } HOLO_X[] = {
    { "PFX-bluehologram-x", 0, 0 }, { "PFX-chromatic-x", 0, 0 },
    { "PFX-cyber-x", 0, 0 }, { "PFX-heatwave-x", 0, 0 },
    { "PFX-lava-x", 0, 0 }, { "PFX-magma-x", 0, 0 },
    { "PFX-matrixscan-x", 0, 0 }, { "PFX-mono-x", 0, 0 },
    { "PFX-orange-x", 0, 0 }, { "PFX-particle-x", 0, 0 },
    { "PFX-particle-static-x", 0, 1 }, { "PFX-phantom-x", 0, 0 },
    { "PFX-pink-x", 0, 0 }, { "PFX-pink-static-x", 0, 1 },
    { "PFX-purple-x", 0, 0 }, { "PFX-rawmono-x", 0, 0 },
    { "PFX-red-x", 0, 0 }, { "PFX-trippy-v1-x", 0, 0 },
    { "PFX-trippy-v2-x", 0, 0 }, { "PFX-trippy-v3-x", 0, 0 },
    { "PFX-ultraviolet-x", 0, 0 }, { "PFX-blue-depthscan-x", 0, 0 },
    { "PFX-matrix-depthscan-x", 0, 0 }, { "PFX-bluehologram-v2-x", 0, 0 },
    { "PFX-blueparticle-v1-x", 1, 0 }, { "PFX-blueparticle-v2-x", 1, 0 },
    { "PFX-matrixparticleholo-v1-x", 1, 0 },
    { "PFX-matrixparticleholo-v2-x", 1, 0 },
    { "PFX-chromatic-glitchholo-x", 0, 0 }, { "PFX-corrupt-holo-x", 0, 0 },
    { "PFX-matrix-corrupt-x", 0, 0 }, { "PFX-glitchy-holo-x", 0, 0 },
    { "PFX-radialglitch-x", 0, 0 }, { "PFX-radialglitch-v2-x", 0, 0 },
    { "PFX-glitter-x", 1, 0 }, { "PFX-thermal-x", 0, 0 },
};
static int holo_x_lookup(const char *name, int *dots, int *no_sway_shimmer)
{
    for (unsigned i = 0; i < sizeof HOLO_X / sizeof HOLO_X[0]; i++)
        if (strcmp(name, HOLO_X[i].name) == 0) {
            *dots = HOLO_X[i].dots; *no_sway_shimmer = HOLO_X[i].no_sway_shimmer;
            return 1;
        }
    return 0;
}
static int holo_x_build(const char *name, look_stage_t *stages,
                        char names[][24], int *n)
{
    int dots, no_sway_shimmer;
    if (!holo_x_lookup(name, &dots, &no_sway_shimmer)) return 0;
    size_t len = strlen(name);
    if (len <= 2 || strcmp(name + len - 2, "-x") != 0) return 0;
    char base[64];
    if (len - 2 >= sizeof base) return 0;
    memcpy(base, name, len - 2); base[len - 2] = '\0';
    look_stage_t tmp[32]; char tnames[32][24]; int tn = 0;
    look_load_preset(base, tmp, tnames, &tn);
    int ci = -1;
    for (int i = 0; i < tn; i++)
        if (strcmp(tnames[i], "ccball") == 0) { ci = i; break; }
    if (ci < 0) return 0;
    tmp[ci].p[CC_CONTOUR_AMP] = 0.0f; tmp[ci].p[CC_CONTOUR_PERIOD] = 0.0f; tmp[ci].p[CC_CONTOUR_SPEED] = 0.0f;
    tmp[ci].p[CC_CONTOUR_DIR] = 0.0f; tmp[ci].p[CC_CONTOUR_WEIGHT] = 0.0f; /* contour off */
    tmp[ci].p[CC_KEY_LO] = 0.12f; tmp[ci].p[CC_KEY_HI] = 0.35f; /* key */
    tmp[ci].p[CC_RELIEF_R] = 10.0f; tmp[ci].p[CC_RELIEF_AMP] = 150.0f; /* relief */
    if (dots) { tmp[ci].p[CC_PITCH_PX] = 8.0f; tmp[ci].p[CC_SIZE] = 60.0f; tmp[ci].p[CC_ROWS] = 1.0f; }
    else tmp[ci].p[CC_ROWS] = 2.0f; /* rows: base pitch/size kept */
    if (!no_sway_shimmer) {
        tmp[ci].p[CC_SWAY_DEG] = 6.0f; tmp[ci].p[CC_SWAY_PERIOD] = 4.0f; /* sway */
        tmp[ci].p[CC_SHIMMER] = 0.25f; /* shimmer */
    } else {
        tmp[ci].p[CC_SWAY_DEG] = 0.0f; tmp[ci].p[CC_SWAY_PERIOD] = 0.0f; /* sway off */
        tmp[ci].p[CC_SHIMMER] = 0.0f; /* shimmer off */
    }
    memcpy(stages, tmp, sizeof(look_stage_t) * (size_t)tn);
    memcpy(names, tnames, sizeof(char) * 24 * (size_t)tn);
    *n = tn;
    look_set_stage(stages, names, n, "matte");
    stages[*n - 1].p[MA_LEVEL] = 0.08f; /* matte last */
    return 1;
}

/* Step 6, modulation type (Gate 2, ref/RECIPE.md SS4): the 9 buildable
 * modulation -x presets. Each is its base preset's existing stack exactly
 * (tint/gradmap, glow, qca, diffuse where the base had it, post stages,
 * anims below), plus only the Step 1 controls and a last matte stage.
 * Waves (8): key 0.12/0.35, relief 14px/220, sway 8deg/4s, rows 2.5,
 * shimmer 0.25, matte 0.08, base pitch/size; bands stages and the
 * contour ccball fields are omitted/dropped, as in
 * PFX-modulation-waves -- texture from relief depth + sway only.
 * Diffuse stages are kept (flow + diffuse + qca / heavy diffuse).
 * Lines (1, PFX-chromaticmod-b-x): base stack verbatim as
 * PFX-modulation-x did (contour and rgbdots kept), with key
 * 0.12/0.35, relief 10px/150, sway 6deg/4s, rows 2.0, shimmer 0.25,
 * matte 0.08, base pitch/size. No new stage, no split. Originals
 * untouched. */
static const struct { const char *name; int waves; } MOD_X[] = {
    { "PFX-chromaticmod-x", 1 }, { "PFX-chromaticmod-b-x", 0 },
    { "PFX-corrupt-x", 1 }, { "PFX-data-x", 1 },
    { "PFX-glitchycolor-x", 1 }, { "PFX-matrixparticle-x", 1 },
    { "PFX-chromatic-diffmod-v1-x", 1 },
    { "PFX-chromatic-diffmod-v2-x", 1 }, { "PFX-hyperdiffused-x", 1 },
};
static int mod_x_lookup(const char *name, int *waves)
{
    for (unsigned i = 0; i < sizeof MOD_X / sizeof MOD_X[0]; i++)
        if (strcmp(name, MOD_X[i].name) == 0) {
            *waves = MOD_X[i].waves; return 1;
        }
    return 0;
}
static int mod_x_build(const char *name, look_stage_t *stages,
                       char names[][24], int *n)
{
    int waves;
    if (!mod_x_lookup(name, &waves)) return 0;
    size_t len = strlen(name);
    if (len <= 2 || strcmp(name + len - 2, "-x") != 0) return 0;
    char base[64];
    if (len - 2 >= sizeof base) return 0;
    memcpy(base, name, len - 2); base[len - 2] = '\0';
    look_stage_t tmp[32]; char tnames[32][24]; int tn = 0;
    look_load_preset(base, tmp, tnames, &tn);
    int ci = -1;
    for (int i = 0; i < tn; i++)
        if (strcmp(tnames[i], "ccball") == 0) { ci = i; break; }
    if (ci < 0) return 0;
    if (waves) {
        tmp[ci].p[CC_CONTOUR_AMP] = 0.0f; tmp[ci].p[CC_CONTOUR_PERIOD] = 0.0f; tmp[ci].p[CC_CONTOUR_SPEED] = 0.0f;
        tmp[ci].p[CC_CONTOUR_DIR] = 0.0f; tmp[ci].p[CC_CONTOUR_WEIGHT] = 0.0f; /* contour off */
        tmp[ci].p[CC_RELIEF_R] = 14.0f; tmp[ci].p[CC_RELIEF_AMP] = 220.0f; /* relief */
        tmp[ci].p[CC_SWAY_DEG] = 8.0f; tmp[ci].p[CC_SWAY_PERIOD] = 4.0f;    /* sway */
        tmp[ci].p[CC_ROWS] = 2.5f;                         /* rows */
    } else {
        tmp[ci].p[CC_RELIEF_R] = 10.0f; tmp[ci].p[CC_RELIEF_AMP] = 150.0f; /* relief */
        tmp[ci].p[CC_SWAY_DEG] = 6.0f; tmp[ci].p[CC_SWAY_PERIOD] = 4.0f;    /* sway */
        tmp[ci].p[CC_ROWS] = 2.0f;                         /* rows */
    }
    tmp[ci].p[CC_KEY_LO] = 0.12f; tmp[ci].p[CC_KEY_HI] = 0.35f; /* key */
    tmp[ci].p[CC_SHIMMER] = 0.25f;                        /* shimmer */
    int outn = 0;
    for (int i = 0; i < tn; i++) {
        if (waves && strcmp(tnames[i], "bands") == 0) continue;
        stages[outn] = tmp[i];
        memcpy(names[outn], tnames[i], 24);
        outn++;
    }
    *n = outn;
    look_set_stage(stages, names, n, "matte");
    stages[*n - 1].p[MA_LEVEL] = 0.08f; /* matte last */
    return 1;
}

/* Step 6, glitch-displace type (Gate 2, ref/RECIPE.md SS4): the 9
 * buildable glitch-displace -x presets. Each is its base preset's
 * existing stack exactly (gradmap/tint, glow, qca, rowtear and
 * displace-wiggle/posterize burst anims below kept verbatim), plus
 * only the Step 1 controls and a last matte stage. All 9 are lines:
 * key 0.12/0.35, relief 10px/150, sway 6deg/4s, rows 2.0,
 * shimmer 0.25, matte 0.08, base pitch/size. Tearing/bursts are
 * the base's existing rowtear stage and displace wiggle/posterize
 * anims, kept at their existing values; no new stage, no split,
 * no sine/bands screen patterns. A base bands/rgbdots stage is
 * omitted (and its anims dropped) and contour ccball fields
 * zeroed -- PFX-bluehologram-glitch's base falls through
 * to the bands branch; no other of the 9 bases has bands, contour
 * or rgbdots. No name-only fallback was needed: every base is an
 * existing stack. Originals untouched. */
static const char *GLITCH_X[] = {
    "PFX-bluehologram-glitch-x", "PFX-bluedisplace-x",
    "PFX-classicdisplace-v2-x", "PFX-matrixglitch-x",
    "PFX-brightness-glitchdisplace-x", "PFX-classic-glitchdisplace-x",
    "PFX-chromatic-displace-x", "PFX-chromatic-glitchdisplace-x",
    "PFX-classicdisplace-addon-x",
};
static int glitch_x_lookup(const char *name)
{
    for (unsigned i = 0; i < sizeof GLITCH_X / sizeof GLITCH_X[0]; i++)
        if (strcmp(name, GLITCH_X[i]) == 0) return 1;
    return 0;
}
static int glitch_x_build(const char *name, look_stage_t *stages,
                          char names[][24], int *n)
{
    if (!glitch_x_lookup(name)) return 0;
    size_t len = strlen(name);
    if (len <= 2 || strcmp(name + len - 2, "-x") != 0) return 0;
    char base[64];
    if (len - 2 >= sizeof base) return 0;
    memcpy(base, name, len - 2); base[len - 2] = '\0';
    look_stage_t tmp[32]; char tnames[32][24]; int tn = 0;
    look_load_preset(base, tmp, tnames, &tn);
    int ci = -1;
    for (int i = 0; i < tn; i++)
        if (strcmp(tnames[i], "ccball") == 0) { ci = i; break; }
    if (ci < 0) return 0;
    tmp[ci].p[CC_CONTOUR_AMP] = 0.0f; tmp[ci].p[CC_CONTOUR_PERIOD] = 0.0f; tmp[ci].p[CC_CONTOUR_SPEED] = 0.0f;
    tmp[ci].p[CC_CONTOUR_DIR] = 0.0f; tmp[ci].p[CC_CONTOUR_WEIGHT] = 0.0f; /* contour off */
    tmp[ci].p[CC_KEY_LO] = 0.12f; tmp[ci].p[CC_KEY_HI] = 0.35f; /* key */
    tmp[ci].p[CC_RELIEF_R] = 10.0f; tmp[ci].p[CC_RELIEF_AMP] = 150.0f; /* relief */
    tmp[ci].p[CC_SWAY_DEG] = 6.0f; tmp[ci].p[CC_SWAY_PERIOD] = 4.0f;    /* sway */
    tmp[ci].p[CC_ROWS] = 2.0f;                         /* rows */
    tmp[ci].p[CC_SHIMMER] = 0.25f;                        /* shimmer */
    int outn = 0;
    for (int i = 0; i < tn; i++) {
        if (strcmp(tnames[i], "bands") == 0 ||
            strcmp(tnames[i], "rgbdots") == 0) continue;
        stages[outn] = tmp[i];
        memcpy(names[outn], tnames[i], 24);
        outn++;
    }
    *n = outn;
    look_set_stage(stages, names, n, "matte");
    stages[*n - 1].p[MA_LEVEL] = 0.08f; /* matte last */
    return 1;
}

static int look_load_new_preset(const char *name, look_stage_t *stages,
                                char names[][24], int *n)
{
    *n = 0;
    if (holo_x_build(name, stages, names, n)) return 1;
    if (mod_x_build(name, stages, names, n)) return 1;
    if (glitch_x_build(name, stages, names, n)) return 1;
    float stops[15];
    if (strcmp(name, "PFX-chromatic-v2") == 0) {
        /* reference: neutral white/grey, warm/magenta fringes, black bg */
        float s[15] = {0,0,0, 48,44,40, 110,108,112, 200,196,196, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[7].p[QC_SCALE] = 104.0f; new_rgbdots(stages, names, n, 2.0f, 8.0f, 0.25f);
        return 1;
    }
    if (strcmp(name, "PFX-cyber") == 0) {
        float s[15] = {0,10,20, 10,60,90, 30,170,190, 140,255,230, 230,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_glow_colour(&stages[5], 0, 255, 120, 0.8f);
        new_glow_colour(&stages[6], 0, 255, 120, 0.8f);
        new_pulse(stages, names, n, 3.0f, 0.12f, 0.0f);
        return 1;
    }
    if (strcmp(name, "PFX-heatwave") == 0) {
        float s[15] = {20,8,0, 90,40,10, 200,120,30, 255,220,160, 240,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_DISPLACE] = 42.0f;
        return 1;
    }
    if (strcmp(name, "PFX-lava") == 0) {
        float s[15] = {10,0,0, 80,10,0, 180,40,10, 255,150,40, 255,240,200};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_glow_colour(&stages[5], 255, 30, 0, 0.8f);
        new_glow_colour(&stages[6], 255, 30, 0, 0.8f);
        new_pulse(stages, names, n, 2.5f, 0.15f, 0.0f);
        return 1;
    }
    if (strcmp(name, "PFX-magma") == 0) {
        float s[15] = {0,0,0, 24,20,8, 80,70,30, 190,180,110, 250,245,210};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[4].p[GL_INTENSITY] = 0.3f; stages[5].p[GL_INTENSITY] = 0.4f; stages[6].p[GL_INTENSITY] = 0.5f;
        new_glow_colour(&stages[6], 150, 150, 60, 0.6f);
        return 1;
    }
    if (strcmp(name, "PFX-matrix") == 0) {
        float s[15] = {0,10,0, 10,50,10, 40,140,40, 140,240,110, 220,255,190};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_pulse(stages, names, n, 2.0f, 0.2f, 0.0f);
        return 1;
    }
    if (strcmp(name, "PFX-matrix-x") == 0) {
        /* PFX-matrix exactly (same gradmap, pulse, ccball base, anim
         * below), plus all Step 1 controls at PLAN start values:
         * key 0.12/0.35, relief 10px/150, sway 6deg/4s, rows 2.0,
         * shimmer 0.25, matte 0.08. Matte goes last (after glow/qca)
         * so new_base indices stay valid and the background is cut
         * after glow bleed; mask is still from the entry source frame. */
        float s[15] = {0,10,0, 10,50,10, 40,140,40, 140,240,110, 220,255,190};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_pulse(stages, names, n, 2.0f, 0.2f, 0.0f);
        look_stage_t *cc = &stages[2];
        cc->p[CC_KEY_LO] = 0.12f; cc->p[CC_KEY_HI] = 0.35f;   /* key */
        cc->p[CC_RELIEF_R] = 10.0f; cc->p[CC_RELIEF_AMP] = 150.0f;  /* relief */
        cc->p[CC_SWAY_DEG] = 6.0f;  cc->p[CC_SWAY_PERIOD] = 4.0f;    /* sway */
        cc->p[CC_ROWS] = 2.0f;                        /* rows */
        cc->p[CC_SHIMMER] = 0.25f;                       /* shimmer */
        look_set_stage(stages, names, n, "matte");
        stages[*n - 1].p[MA_LEVEL] = 0.08f;             /* matte */
        return 1;
    }
    if (strcmp(name, "PFX-matrix-dots") == 0) {
        /* PFX-matrix-x exactly (same gradmap, pulse, ccball base, anim
         * below, key 0.12/0.35, relief 10px/150, sway 6deg/4s,
         * shimmer 0.25, matte 0.08), except the lattice: pitch
         * 3.6 -> 8, size 110 -> 60, rows 2.0 -> 1 (square, no row
         * banding). rad = pitch * size / 200 = 2.4px, so dots are
         * 4.8px discs on an 8px lattice: 3.2px gaps. 6/70 gave only
         * a 1.8px gap and glow filled it (torso <60: 0.4% vs 3.1%).
         * Shape is the existing ccball circular disc (Crisp), driven
         * by relief/sway as in PFX-matrix-x; no new stage. */
        float s[15] = {0,10,0, 10,50,10, 40,140,40, 140,240,110, 220,255,190};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_pulse(stages, names, n, 2.0f, 0.2f, 0.0f);
        look_stage_t *cc = &stages[2];
        cc->p[CC_PITCH_PX] = 8.0f;  cc->p[CC_SIZE] = 60.0f;   /* pitch, size */
        cc->p[CC_KEY_LO] = 0.12f; cc->p[CC_KEY_HI] = 0.35f;   /* key */
        cc->p[CC_RELIEF_R] = 10.0f; cc->p[CC_RELIEF_AMP] = 150.0f;  /* relief */
        cc->p[CC_SWAY_DEG] = 6.0f;  cc->p[CC_SWAY_PERIOD] = 4.0f;    /* sway */
        cc->p[CC_ROWS] = 1.0f;                        /* rows: square */
        cc->p[CC_SHIMMER] = 0.25f;                       /* shimmer */
        look_set_stage(stages, names, n, "matte");
        stages[*n - 1].p[MA_LEVEL] = 0.08f;             /* matte */
        return 1;
    }
    if (strcmp(name, "PFX-halftone") == 0) {
        /* PFX-matrix-dots with dot size following tone. */
        float s[15] = {0,10,0, 10,50,10, 40,140,40, 140,240,110, 220,255,190};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_pulse(stages, names, n, 2.0f, 0.2f, 0.0f);
        look_stage_t *cc = &stages[2];
        cc->p[CC_PITCH_PX] = 8.0f;  cc->p[CC_SIZE] = 60.0f;   /* pitch, size */
        cc->p[CC_KEY_LO] = 0.12f; cc->p[CC_KEY_HI] = 0.35f;   /* key */
        cc->p[CC_RELIEF_R] = 10.0f; cc->p[CC_RELIEF_AMP] = 150.0f;  /* relief */
        cc->p[CC_SWAY_DEG] = 6.0f;  cc->p[CC_SWAY_PERIOD] = 4.0f;    /* sway */
        cc->p[CC_ROWS] = 1.0f;                        /* rows: square */
        cc->p[CC_SHIMMER] = 0.25f;                       /* shimmer */
        cc->p[CC_SIZE_MIN] = 15.0f; cc->p[CC_SIZE_MAX] = 95.0f;   /* size_min, size_max */
        cc->p[CC_SIZE_GAMMA] = 0.5f;  cc->p[CC_INK_FLOOR] = 0.55f;   /* size_gamma, ink_floor */
        cc->p[CC_CELL_AVG] = 1.0f;                       /* cell_avg */
        stages[7].p[QC_SCALE] = 100.3f;                /* qca: less colour fringe */
        look_set_stage(stages, names, n, "matte");
        stages[*n - 1].p[MA_LEVEL] = 0.08f;             /* matte */
        return 1;
    }
    if (strcmp(name, "PFX-dots-large") == 0 || strcmp(name, "PFX-dots-medium") == 0 ||
        strcmp(name, "PFX-dots-small") == 0) {
        /* User picks 2026-12-31: PFX-halftone in three sizes, full scene
         * (matte level 0), no pulse, softer wide glow, grid follows head. */
        look_load_new_preset("PFX-halftone", stages, names, n);
        stages[1].p[EX_GAMMA] = 1.5f;                   /* exposure gamma */
        stages[2].p[CC_PITCH_PX] = strcmp(name, "PFX-dots-large") == 0 ? 8.0f
                       : strcmp(name, "PFX-dots-medium") == 0 ? 6.0f : 4.0f;
        stages[2].p[CC_FOLLOW] = 1.0f;                  /* follow */
        stages[5].p[GL_INTENSITY] = 0.5f; stages[6].p[GL_INTENSITY] = 0.6f; /* glow 2, 3 */
        for (int k = 0; k < *n; k++) {
            if (strcmp(names[k], "pulse") == 0) stages[k].p[PU_DEPTH] = 0.0f;
            if (strcmp(names[k], "matte") == 0) stages[k].p[MA_LEVEL] = 0.0f;
        }
        return 1;
    }
    if (strcmp(name, "PFX-glow-strings") == 0) {
        /* PFX-dots-small exactly, with a behind stage last: the person
         * in dots, the scene behind them in PFX-strings. */
        look_load_new_preset("PFX-dots-small", stages, names, n);
        look_set_stage(stages, names, n, "behind");
        return 1;
    }
    if (strcmp(name, "PFX-lines-fine") == 0) {
        /* User pick 2026-12-31: PFX-matrix-x, rows 4 px apart, 2 px so the lines fit the pixel grid (no moire), full scene. */
        look_load_new_preset("PFX-matrix-x", stages, names, n);
        stages[2].p[CC_PITCH_PX] = 2.0f;
        stages[*n - 1].p[MA_LEVEL] = 0.0f;              /* matte */
        return 1;
    }
    if (strcmp(name, "PFX-matrix-soft") == 0) {
        /* v16 centre: PFX-matrix exactly (same gradmap, pulse, ccball
         * base, anim below) with only the --look-set values baked in:
         * key 0.12/0.35, relief 10px/150, shimmer 0.25, rows 1.5,
         * glow#2 0.75, glow#3 1.0 (glow#1 0.7 unchanged). No sway,
         * no matte. Original PFX-matrix untouched. */
        float s[15] = {0,10,0, 10,50,10, 40,140,40, 140,240,110, 220,255,190};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_pulse(stages, names, n, 2.0f, 0.2f, 0.0f);
        look_stage_t *cc = &stages[2];
        cc->p[CC_KEY_LO] = 0.12f; cc->p[CC_KEY_HI] = 0.35f;   /* key */
        cc->p[CC_RELIEF_R] = 10.0f; cc->p[CC_RELIEF_AMP] = 150.0f;  /* relief */
        cc->p[CC_ROWS] = 1.5f;                        /* rows */
        cc->p[CC_SHIMMER] = 0.25f;                       /* shimmer */
        stages[5].p[GL_INTENSITY] = 0.75f;                  /* glow#2 intensity */
        stages[6].p[GL_INTENSITY] = 1.0f;                   /* glow#3 intensity */
        return 1;
    }
    if (strcmp(name, "PFX-modulation-x") == 0) {
        /* PFX-modulation exactly (old v4 stack below: curves, exposure,
         * ccball, tint, glow x3, qca, bands; bands anims below), plus
         * all Step 1 controls at PLAN start values: key 0.12/0.35,
         * relief 10px/150, sway 6deg/4s, rows 2.0, shimmer 0.25,
         * matte 0.08. Matte goes last (after glow/qca/bands) so the
         * background is cut after glow bleed; mask is still from the
         * entry source frame. Original PFX-modulation untouched. */
        look_set_stage(stages, names, n, "curves");
        look_set_stage(stages, names, n, "exposure");
        look_set_stage(stages, names, n, "ccball");
        look_set_stage(stages, names, n, "tint");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "qca");
        stages[1].p[EX_EXPOSURE] = 0.5f;
        look_stage_t *cc = &stages[2];
        cc->p[CC_PITCH_PX] = 3.6f; cc->p[CC_SIZE] = 110.0f; cc->p[CC_SHADING] = -50.0f;
        cc->p[CC_DISPLACE] = 58.0f; cc->p[CC_PROPERTY] = 0.0f; cc->p[CC_SCATTER] = 0.0f; cc->p[CC_COLORING] = 0.0f;
        look_stage_t *ti = &stages[3];
        ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
        ti->p[TI_WHITE_R] = 140.0f; ti->p[TI_WHITE_G] = 220.0f; ti->p[TI_WHITE_B] = 255.0f;
        ti->p[TI_AMOUNT] = 1.0f;
        stages[4].p[GL_THRESHOLD] = 20.0f; stages[4].p[GL_RADIUS] = 10.0f;  stages[4].p[GL_INTENSITY] = 0.7f;
        stages[5].p[GL_THRESHOLD] = 40.0f; stages[5].p[GL_RADIUS] = 300.0f; stages[5].p[GL_INTENSITY] = 1.0f;
        stages[6].p[GL_THRESHOLD] = 60.0f; stages[6].p[GL_RADIUS] = 600.0f; stages[6].p[GL_INTENSITY] = 1.3f;
        stages[7].p[QC_SCALE] = 101.5f;
        look_set_stage(stages, names, n, "bands");
        cc->p[CC_KEY_LO] = 0.12f; cc->p[CC_KEY_HI] = 0.35f;   /* key */
        cc->p[CC_RELIEF_R] = 10.0f; cc->p[CC_RELIEF_AMP] = 150.0f;  /* relief */
        cc->p[CC_SWAY_DEG] = 6.0f;  cc->p[CC_SWAY_PERIOD] = 4.0f;    /* sway */
        cc->p[CC_ROWS] = 2.0f;                        /* rows */
        cc->p[CC_SHIMMER] = 0.25f;                       /* shimmer */
        look_set_stage(stages, names, n, "matte");
        stages[*n - 1].p[MA_LEVEL] = 0.08f;             /* matte */
        return 1;
    }
    if (strcmp(name, "PFX-modulation-waves") == 0) {
        /* PFX-modulation-x exactly (curves, exposure, ccball, tint,
         * glow x3, qca, matte; key 0.12/0.35, shimmer 0.25, matte
         * 0.08, pitch 3.6, size 110, shading -50, displace 58
         * brightness, Crisp, tint (0,15,30)->(140,220,255)), except
         * stronger/smoother relief and sway and wider rows:
         * relief 10px/150 -> 14px/220, sway 6deg/4s -> 8deg/4s,
         * rows 2.0 -> 2.5. No bands (and no sine term): waves come
         * from the image only, rows bent by relief depth + sway.
         * Matte goes last, as in PFX-modulation-x. No new stage,
         * no split. Originals untouched. */
        look_set_stage(stages, names, n, "curves");
        look_set_stage(stages, names, n, "exposure");
        look_set_stage(stages, names, n, "ccball");
        look_set_stage(stages, names, n, "tint");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "qca");
        stages[1].p[EX_EXPOSURE] = 0.5f;
        look_stage_t *cc = &stages[2];
        cc->p[CC_PITCH_PX] = 3.6f; cc->p[CC_SIZE] = 110.0f; cc->p[CC_SHADING] = -50.0f;
        cc->p[CC_DISPLACE] = 58.0f; cc->p[CC_PROPERTY] = 0.0f; cc->p[CC_SCATTER] = 0.0f; cc->p[CC_COLORING] = 0.0f;
        look_stage_t *ti = &stages[3];
        ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
        ti->p[TI_WHITE_R] = 140.0f; ti->p[TI_WHITE_G] = 220.0f; ti->p[TI_WHITE_B] = 255.0f;
        ti->p[TI_AMOUNT] = 1.0f;
        stages[4].p[GL_THRESHOLD] = 20.0f; stages[4].p[GL_RADIUS] = 10.0f;  stages[4].p[GL_INTENSITY] = 0.7f;
        stages[5].p[GL_THRESHOLD] = 40.0f; stages[5].p[GL_RADIUS] = 300.0f; stages[5].p[GL_INTENSITY] = 1.0f;
        stages[6].p[GL_THRESHOLD] = 60.0f; stages[6].p[GL_RADIUS] = 600.0f; stages[6].p[GL_INTENSITY] = 1.3f;
        stages[7].p[QC_SCALE] = 101.5f;
        cc->p[CC_KEY_LO] = 0.12f; cc->p[CC_KEY_HI] = 0.35f;   /* key */
        cc->p[CC_RELIEF_R] = 14.0f; cc->p[CC_RELIEF_AMP] = 220.0f;  /* relief */
        cc->p[CC_SWAY_DEG] = 8.0f;  cc->p[CC_SWAY_PERIOD] = 4.0f;    /* sway */
        cc->p[CC_ROWS] = 2.5f;                        /* rows */
        cc->p[CC_SHIMMER] = 0.25f;                       /* shimmer */
        look_set_stage(stages, names, n, "matte");
        stages[*n - 1].p[MA_LEVEL] = 0.08f;             /* matte */
        return 1;
    }
    if (strcmp(name, "PFX-modulation-soft") == 0) {
        /* v18 centre: PFX-modulation exactly (old v4 stack below:
         * curves, exposure, ccball, tint, glow x3, qca, bands;
         * bands anims below) with only glow#2 1.0 -> 0.6 and
         * glow#3 1.3 -> 0.8 baked in (glow#1 0.7 unchanged). No
         * other controls. Original PFX-modulation untouched. */
        look_set_stage(stages, names, n, "curves");
        look_set_stage(stages, names, n, "exposure");
        look_set_stage(stages, names, n, "ccball");
        look_set_stage(stages, names, n, "tint");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "qca");
        stages[1].p[EX_EXPOSURE] = 0.5f;
        look_stage_t *cc = &stages[2];
        cc->p[CC_PITCH_PX] = 3.6f; cc->p[CC_SIZE] = 110.0f; cc->p[CC_SHADING] = -50.0f;
        cc->p[CC_DISPLACE] = 58.0f; cc->p[CC_PROPERTY] = 0.0f; cc->p[CC_SCATTER] = 0.0f; cc->p[CC_COLORING] = 0.0f;
        look_stage_t *ti = &stages[3];
        ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
        ti->p[TI_WHITE_R] = 140.0f; ti->p[TI_WHITE_G] = 220.0f; ti->p[TI_WHITE_B] = 255.0f;
        ti->p[TI_AMOUNT] = 1.0f;
        stages[4].p[GL_THRESHOLD] = 20.0f; stages[4].p[GL_RADIUS] = 10.0f;  stages[4].p[GL_INTENSITY] = 0.7f;
        stages[5].p[GL_THRESHOLD] = 40.0f; stages[5].p[GL_RADIUS] = 300.0f; stages[5].p[GL_INTENSITY] = 0.6f;
        stages[6].p[GL_THRESHOLD] = 60.0f; stages[6].p[GL_RADIUS] = 600.0f; stages[6].p[GL_INTENSITY] = 0.8f;
        stages[7].p[QC_SCALE] = 101.5f;
        look_set_stage(stages, names, n, "bands");
        return 1;
    }
    if (strcmp(name, "PFX-strings") == 0 || strcmp(name, "PFX-strings-hot") == 0) {
        /* User picks 2026-12-31: green, and a hotter one with more glow. */
        int hot = strcmp(name, "PFX-strings-hot") == 0;
        look_set_stage(stages, names, n, "exposure");
        look_set_stage(stages, names, n, "dashes");
        look_set_stage(stages, names, n, "tint");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "qca");
        stages[0].p[EX_EXPOSURE] = 0.5f; /* exposure */
        stages[1].p[DA_CELL_W] = 3.0f; stages[1].p[DA_CELL_H] = 3.0f; /* dashes cell_w, cell_h */
        stages[1].p[DA_DASH_H] = 2.0f; stages[1].p[DA_WAVE_AMP] = 6.0f; /* dash_h, wave_amp */
        look_stage_t *ti = &stages[2];
        ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 10.0f; ti->p[TI_BLACK_B] = 0.0f;
        ti->p[TI_WHITE_R] = hot ? 130.0f : 90.0f; ti->p[TI_WHITE_G] = 255.0f; ti->p[TI_WHITE_B] = hot ? 90.0f : 60.0f;
        ti->p[TI_AMOUNT] = 1.0f;
        stages[3].p[GL_THRESHOLD] = 10.0f; stages[3].p[GL_RADIUS] = 10.0f;  stages[3].p[GL_INTENSITY] = hot ? 0.4f : 0.2f;
        stages[4].p[GL_THRESHOLD] = 20.0f; stages[4].p[GL_RADIUS] = 250.0f; stages[4].p[GL_INTENSITY] = hot ? 0.7f : 0.6f;
        stages[5].p[GL_THRESHOLD] = 30.0f; stages[5].p[GL_RADIUS] = 500.0f; stages[5].p[GL_INTENSITY] = 1.0f;
        stages[6].p[QC_SCALE] = 100.3f; /* qca scale */
        return 1;
    }
    if (strcmp(name, "PFX-matrixscan") == 0) {
        float s[15] = {0,30,50, 10,80,90, 40,180,140, 180,255,200, 240,255,220};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_scan(stages, names, n, 0.3f, 36.0f, 0.6f, 0.0f, 0.15f);
        return 1;
    }
    if (strcmp(name, "PFX-mono") == 0) {
        float s[15] = {0,0,0, 40,40,40, 110,110,110, 200,200,200, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[7].p[QC_SCALE] = 100.0f;
        new_contour(&stages[2], 6.0f, 80.0f, 0.3f, 1.0f, 0.8f); /* rows displaced sideways */
        return 1;
    }
    if (strcmp(name, "PFX-orange") == 0) {
        float s[15] = {10,4,0, 60,30,5, 150,90,20, 240,170,60, 255,235,180};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_glow_colour(&stages[5], 255, 140, 0, 0.7f);
        new_glow_colour(&stages[6], 255, 140, 0, 0.7f);
        return 1;
    }
    if (strcmp(name, "PFX-particle") == 0) {
        float s[15] = {10,0,30, 60,10,90, 140,40,180, 230,120,220, 255,240,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_glow_colour(&stages[5], 60, 80, 255, 0.8f);
        new_glow_colour(&stages[6], 60, 80, 255, 0.8f);
        return 1;
    }
    if (strcmp(name, "PFX-particle-static") == 0) {
        float s[15] = {10,0,30, 60,10,90, 140,40,180, 230,120,220, 255,240,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[7].p[QC_SCALE] = 100.0f; /* no motion, no pulse, no qca fringe */
        return 1;
    }
    if (strcmp(name, "PFX-pink-static") == 0) {
        float s[15] = {25,0,20, 90,10,70, 200,50,140, 255,140,210, 255,240,250};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[7].p[QC_SCALE] = 100.0f;
        return 1;
    }
    if (strcmp(name, "PFX-phantom") == 0) {
        float s[15] = {0,0,0, 20,40,50, 90,150,170, 200,240,250, 250,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_SHADING] = -20.0f;
        stages[4].p[GL_INTENSITY] = 0.3f; stages[5].p[GL_INTENSITY] = 0.4f; stages[6].p[GL_INTENSITY] = 0.5f;
        return 1;
    }
    if (strcmp(name, "PFX-purple") == 0) {
        float s[15] = {10,0,25, 50,15,100, 120,50,190, 210,150,240, 250,240,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_glow_colour(&stages[5], 140, 60, 255, 0.8f);
        new_glow_colour(&stages[6], 140, 60, 255, 0.8f);
        return 1;
    }
    if (strcmp(name, "PFX-rawmono") == 0) {
        float s[15] = {10,10,10, 60,60,60, 130,130,130, 210,210,210, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_SIZE] = 90.0f; stages[2].p[CC_SHADING] = -30.0f; stages[2].p[CC_DISPLACE] = 42.0f;
        stages[4].p[GL_INTENSITY] = 0.4f; stages[5].p[GL_INTENSITY] = 0.6f; stages[6].p[GL_INTENSITY] = 0.8f;
        stages[7].p[QC_SCALE] = 100.0f;
        return 1;
    }
    if (strcmp(name, "PFX-trippy-v1") == 0) {
        float s[15] = {20,60,0, 80,120,10, 160,60,160, 240,120,220, 255,200,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_glow_colour(&stages[6], 120, 220, 0, 0.7f);
        look_set_stage(stages, names, n, "hueshift"); /* angle animated in K[] */
        return 1;
    }
    if (strcmp(name, "PFX-trippy-v2") == 0) {
        /* inferred: tile after V1 is blue with a red-violet glow */
        float s[15] = {5,0,25, 30,20,110, 90,60,210, 190,120,250, 240,230,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_glow_colour(&stages[5], 200, 30, 160, 0.8f);
        new_glow_colour(&stages[6], 200, 30, 160, 0.8f);
        new_pulse(stages, names, n, 2.5f, 0.18f, 4.0f);
        return 1;
    }
    if (strcmp(name, "PFX-trippy-v3") == 0) {
        float s[15] = {0,10,20, 40,90,110, 140,210,220, 220,250,250, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_glow_colour(&stages[6], 150, 170, 60, 0.7f);
        return 1;
    }
    if (strcmp(name, "PFX-ultraviolet") == 0) {
        float s[15] = {10,0,40, 50,0,110, 140,30,180, 230,80,200, 255,220,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_glow_colour(&stages[5], 40, 40, 220, 0.8f);
        new_glow_colour(&stages[6], 40, 40, 220, 0.8f);
        return 1;
    }
    if (strcmp(name, "PFX-modulation-v2") == 0) {
        /* contour geometry, not bands: wavy lines rippling around the
         * subject (reference: Blue Particle Modulation tile). Dark map
         * + restrained glow so the contour lines read on a dark field. */
        float s[15] = {0,5,20, 5,25,70, 15,70,140, 60,160,220, 220,245,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_DISPLACE] = 42.0f;
        stages[4].p[GL_INTENSITY] = 0.5f; stages[5].p[GL_INTENSITY] = 0.7f; stages[6].p[GL_INTENSITY] = 0.9f;
        new_contour(&stages[2], 12.0f, 120.0f, 0.45f, 0.0f, 1.0f);
        new_pulse(stages, names, n, 3.0f, 0.10f, 0.0f);
        return 1;
    }
    if (strcmp(name, "PFX-chromaticmod-v2") == 0) {
        float s[15] = {0,0,30, 20,20,120, 80,60,200, 200,120,230, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[7].p[QC_SCALE] = 104.0f;
        new_contour(&stages[2], 12.0f, 96.0f, 0.5f, 0.0f, 1.0f);
        new_rgbdots(stages, names, n, 2.0f, 8.0f, 0.35f);
        return 1;
    }
    if (strcmp(name, "PFX-chromaticmod-b") == 0) {
        /* Chromatic Blue V2: white core, magenta/violet streaks, dashes */
        float s[15] = {20,0,40, 90,10,110, 210,80,200, 255,220,250, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_SIZE] = 90.0f; stages[2].p[CC_COLORING] = 1.0f;
        stages[7].p[QC_SCALE] = 104.0f;
        new_contour(&stages[2], 13.0f, 90.0f, 0.55f, 1.0f, 1.1f);
        new_rgbdots(stages, names, n, 3.0f, 8.0f, 0.5f);
        return 1;
    }
    if (strcmp(name, "PFX-corrupt-v2") == 0) {
        float s[15] = {30,40,55, 70,85,100, 120,135,150, 200,210,220, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_COLORING] = 1.0f;
        new_contour(&stages[2], 11.0f, 84.0f, 0.6f, 2.0f, 0.9f);
        new_rowtear(stages, names, n, 10.0f, 0.5f, 5.0f, 28.0f);
        return 1;
    }
    if (strcmp(name, "PFX-data-v2") == 0) {
        float s[15] = {10,15,35, 60,70,50, 130,140,90, 210,205,140, 255,250,220};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_glow_colour(&stages[6], 120, 80, 220, 0.7f);
        new_contour(&stages[2], 12.0f, 80.0f, 0.65f, 0.0f, 1.0f);
        return 1;
    }
    if (strcmp(name, "PFX-glitchycolor-v2") == 0) {
        float s[15] = {0,10,35, 30,60,130, 110,140,210, 220,190,240, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_contour(&stages[2], 13.0f, 100.0f, 0.5f, 0.0f, 1.1f);
        look_set_stage(stages, names, n, "hueshift"); /* posterized wiggle in K[] */
        return 1;
    }
    if (strcmp(name, "PFX-matrixparticle-v2") == 0) {
        float s[15] = {0,10,0, 10,60,15, 50,160,50, 150,240,120, 230,255,200};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_contour(&stages[2], 12.0f, 96.0f, 0.5f, 0.0f, 1.0f);
        new_pulse(stages, names, n, 2.0f, 0.15f, 0.0f);
        return 1;
    }
    if (strcmp(name, "PFX-classicdisplace-v2") == 0) {
        /* thermal: red core, white edges, blue-to-cyan background */
        float s[15] = {0,20,90, 20,80,180, 200,40,20, 255,180,120, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_SHADING] = -75.0f; stages[2].p[CC_DISPLACE] = -58.0f; stages[2].p[CC_COLORING] = 1.0f;
        return 1;
    }
    if (strcmp(name, "PFX-blue-glitchdisplace") == 0) {
        float s[15] = {0,10,30, 10,60,110, 40,150,210, 130,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_SHADING] = -75.0f; stages[2].p[CC_DISPLACE] = -58.0f; stages[2].p[CC_COLORING] = 1.0f;
        new_rowtear(stages, names, n, 14.0f, 0.55f, 6.0f, 24.0f);
        return 1;
    }
    if (strcmp(name, "PFX-glitch-x") == 0) {
        /* PFX-blue-glitchdisplace exactly (same gradmap, ccball
         * shading -75 / displace -58 / coloring 1, rowtear 14/0.55/6/24,
         * and the displace posterize(6,wiggle(1.5,30,109)) burst anim
         * below), plus all Step 1 controls at PLAN start values:
         * key 0.12/0.35, relief 10px/150, sway 6deg/4s, rows 2.0,
         * shimmer 0.25, matte 0.08. Tearing/bursts are the base's
         * existing rowtear stage and displace-wiggle anim, kept at
         * their existing values; no new stage, no sparkle, no split.
         * Matte goes last (after glow/qca/rowtear) so new_base indices
         * stay valid and the background is cut after glow bleed; mask
         * is still from the entry source frame. Original untouched. */
        float s[15] = {0,10,30, 10,60,110, 40,150,210, 130,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_SHADING] = -75.0f; stages[2].p[CC_DISPLACE] = -58.0f; stages[2].p[CC_COLORING] = 1.0f;
        new_rowtear(stages, names, n, 14.0f, 0.55f, 6.0f, 24.0f);
        look_stage_t *cc = &stages[2];
        cc->p[CC_KEY_LO] = 0.12f; cc->p[CC_KEY_HI] = 0.35f;   /* key */
        cc->p[CC_RELIEF_R] = 10.0f; cc->p[CC_RELIEF_AMP] = 150.0f;  /* relief */
        cc->p[CC_SWAY_DEG] = 6.0f;  cc->p[CC_SWAY_PERIOD] = 4.0f;    /* sway */
        cc->p[CC_ROWS] = 2.0f;                        /* rows */
        cc->p[CC_SHIMMER] = 0.25f;                       /* shimmer */
        look_set_stage(stages, names, n, "matte");
        stages[*n - 1].p[MA_LEVEL] = 0.08f;             /* matte */
        return 1;
    }
    if (strcmp(name, "PFX-brightness-glitchdisplace") == 0) {
        float s[15] = {10,10,10, 60,60,60, 130,130,130, 210,210,210, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_DISPLACE] = -58.0f; stages[7].p[QC_SCALE] = 100.0f;
        new_rowtear(stages, names, n, 16.0f, 0.6f, 6.0f, 20.0f);
        return 1;
    }
    if (strcmp(name, "PFX-classic-glitchdisplace") == 0) {
        float s[15] = {0,20,90, 20,80,180, 200,40,20, 255,180,120, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_SHADING] = -75.0f; stages[2].p[CC_DISPLACE] = -58.0f; stages[2].p[CC_COLORING] = 1.0f;
        new_rowtear(stages, names, n, 14.0f, 0.55f, 6.0f, 24.0f);
        return 1;
    }
    if (strcmp(name, "PFX-chromatic-displace") == 0) {
        float s[15] = {0,0,0, 48,44,40, 110,108,112, 200,196,196, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_DISPLACE] = -42.0f; stages[7].p[QC_SCALE] = 106.0f;
        return 1;
    }
    if (strcmp(name, "PFX-chromatic-glitchdisplace") == 0) {
        float s[15] = {0,0,0, 48,44,40, 110,108,112, 200,196,196, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_DISPLACE] = -42.0f; stages[7].p[QC_SCALE] = 106.0f;
        new_rowtear(stages, names, n, 14.0f, 0.55f, 6.0f, 24.0f);
        return 1;
    }
    if (strcmp(name, "PFX-chromatic-glitchholo") == 0) {
        float s[15] = {0,0,0, 48,44,40, 110,108,112, 200,196,196, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[7].p[QC_SCALE] = 104.0f;
        new_rowtear(stages, names, n, 12.0f, 0.5f, 5.0f, 28.0f);
        new_pulse(stages, names, n, 2.0f, 0.15f, 3.0f);
        return 1;
    }
    if (strcmp(name, "PFX-classicdisplace-addon") == 0) {
        float s[15] = {5,25,110, 25,95,200, 190,35,15, 255,165,110, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_SIZE] = 90.0f; stages[2].p[CC_SHADING] = -75.0f;
        stages[2].p[CC_DISPLACE] = -70.0f; stages[2].p[CC_COLORING] = 1.0f;
        return 1;
    }
    if (strcmp(name, "PFX-chromatic-diffmod-v1") == 0) {
        static const int pal[4] = {0x000010, 0x50008C, 0xC850C8, 0xFFFFFF};
        float s[15] = {0,0,10, 60,10,90, 150,50,190, 230,130,240, 255,255,255};
        new_base_diffuse(stages, names, n, 0.7f, pal); new_gradmap(&stages[4], s);
        stages[5].p[GL_INTENSITY] = 0.5f; stages[6].p[GL_INTENSITY] = 0.7f; stages[7].p[GL_INTENSITY] = 0.9f;
        new_contour(&stages[2], 11.0f, 92.0f, 0.45f, 0.0f, 1.0f);
        stages[8].p[QC_SCALE] = 104.0f;
        return 1;
    }
    if (strcmp(name, "PFX-chromatic-diffmod-v2") == 0) {
        static const int pal[4] = {0x000010, 0x50008C, 0xC850C8, 0xFFFFFF};
        float s[15] = {0,0,10, 60,10,90, 150,50,190, 230,130,240, 255,255,255};
        new_base_diffuse(stages, names, n, 0.9f, pal); new_gradmap(&stages[4], s);
        stages[5].p[GL_INTENSITY] = 0.5f; stages[6].p[GL_INTENSITY] = 0.7f; stages[7].p[GL_INTENSITY] = 0.9f;
        new_contour(&stages[2], 13.0f, 84.0f, 0.55f, 1.0f, 1.1f);
        stages[8].p[QC_SCALE] = 105.0f; new_rgbdots(stages, names, n, 2.0f, 8.0f, 0.3f);
        return 1;
    }
    if (strcmp(name, "PFX-hyperdiffused") == 0) {
        static const int pal[4] = {0x000000, 0x2E4A2E, 0x7AA05A, 0xE8FFC8};
        float s[15] = {0,10,15, 40,70,60, 110,150,110, 210,230,180, 255,255,230};
        new_base_diffuse(stages, names, n, 0.9f, pal); new_gradmap(&stages[4], s);
        new_contour(&stages[2], 14.0f, 88.0f, 0.6f, 0.0f, 1.0f);
        return 1;
    }
    if (strcmp(name, "PFX-glitchdiffusion") == 0) {
        static const int pal[4] = {0x000000, 0x0E3A12, 0x2E9E4A, 0xB8FFC8};
        float s[15] = {0,10,0, 10,50,10, 40,140,40, 140,240,110, 220,255,190};
        new_base_diffuse(stages, names, n, 0.7f, pal); new_gradmap(&stages[4], s);
        new_rowtear(stages, names, n, 12.0f, 0.5f, 5.0f, 28.0f);
        return 1;
    }
    if (strcmp(name, "PFX-glitchdiffusion-extreme") == 0) {
        static const int pal[4] = {0x000000, 0x0E3A12, 0x2E9E4A, 0xB8FFC8};
        float s[15] = {0,10,0, 10,50,10, 40,140,40, 140,240,110, 220,255,190};
        new_base_diffuse(stages, names, n, 0.9f, pal); new_gradmap(&stages[4], s);
        stages[2].p[CC_SCATTER] = 4.0f;
        new_rowtear(stages, names, n, 24.0f, 0.7f, 8.0f, 16.0f);
        return 1;
    }
    if (strcmp(name, "PFX-blue-depthscan") == 0) {
        float s[15] = {0,10,35, 10,50,110, 30,130,200, 110,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_scan(stages, names, n, 0.25f, 36.0f, 0.6f, 0.0f, 0.15f);
        return 1;
    }
    if (strcmp(name, "PFX-matrix-depthscan") == 0) {
        float s[15] = {0,10,0, 10,50,10, 40,140,40, 140,240,110, 220,255,190};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_scan(stages, names, n, 0.25f, 36.0f, 0.6f, 1.0f, 0.15f);
        return 1;
    }
    if (strcmp(name, "PFX-bluehologram-v2") == 0) {
        float s[15] = {0,10,35, 10,50,110, 30,130,200, 110,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_SIZE] = 90.0f; stages[2].p[CC_DISPLACE] = 42.0f;
        new_pulse(stages, names, n, 2.0f, 0.2f, 0.0f);
        return 1;
    }
    if (strcmp(name, "PFX-blueparticle-v1") == 0) {
        float s[15] = {0,10,35, 10,50,110, 30,130,200, 110,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_PITCH_PX] = 5.2f; stages[2].p[CC_SIZE] = 85.0f; stages[2].p[CC_COLORING] = 1.0f;
        return 1;
    }
    if (strcmp(name, "PFX-blueparticle-v2") == 0) {
        float s[15] = {0,10,35, 10,50,110, 30,130,200, 110,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_PITCH_PX] = 6.4f; stages[2].p[CC_SIZE] = 75.0f; stages[2].p[CC_COLORING] = 1.0f;
        new_pulse(stages, names, n, 2.5f, 0.15f, 0.0f);
        return 1;
    }
    if (strcmp(name, "PFX-matrixparticleholo-v1") == 0) {
        float s[15] = {0,10,0, 10,50,10, 40,140,40, 140,240,110, 220,255,190};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_PITCH_PX] = 5.2f; stages[2].p[CC_SIZE] = 85.0f; stages[2].p[CC_COLORING] = 1.0f;
        return 1;
    }
    if (strcmp(name, "PFX-matrixparticleholo-v2") == 0) {
        float s[15] = {0,10,0, 10,50,10, 40,140,40, 140,240,110, 220,255,190};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_PITCH_PX] = 6.4f; stages[2].p[CC_SIZE] = 75.0f; stages[2].p[CC_COLORING] = 1.0f;
        new_pulse(stages, names, n, 2.0f, 0.2f, 0.0f);
        return 1;
    }
    if (strcmp(name, "PFX-corrupt-holo") == 0) {
        float s[15] = {30,40,55, 70,85,100, 120,135,150, 200,210,220, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_COLORING] = 1.0f;
        new_rowtear(stages, names, n, 10.0f, 0.45f, 5.0f, 28.0f);
        return 1;
    }
    if (strcmp(name, "PFX-matrix-corrupt") == 0) {
        float s[15] = {10,25,15, 40,80,45, 90,150,90, 180,230,170, 250,255,240};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_COLORING] = 1.0f;
        new_rowtear(stages, names, n, 12.0f, 0.5f, 5.0f, 24.0f);
        return 1;
    }
    if (strcmp(name, "PFX-glitchy-holo") == 0) {
        float s[15] = {0,10,35, 10,50,110, 30,130,200, 110,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_rowtear(stages, names, n, 14.0f, 0.55f, 6.0f, 24.0f);
        return 1;
    }
    if (strcmp(name, "PFX-radialglitch") == 0 || strcmp(name, "PFX-radialglitch-v2") == 0) {
        float s[15] = {0,10,35, 10,50,110, 30,130,200, 110,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        look_set_stage(stages, names, n, "radialblur"); /* amount animated in K[] */
        new_rowtear(stages, names, n, strcmp(name, "PFX-radialglitch-v2") == 0 ? 20.0f : 12.0f, 0.55f, 6.0f, 24.0f);
        return 1;
    }
    if (strcmp(name, "PFX-crazyrgb") == 0) {
        float s[15] = {0,0,0, 20,40,120, 90,140,240, 200,230,255, 255,255,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[4].p[GL_INTENSITY] = 0.3f; stages[5].p[GL_INTENSITY] = 0.4f; stages[6].p[GL_INTENSITY] = 0.5f;
        new_rgbdots(stages, names, n, 6.0f, 6.0f, 0.9f);
        return 1;
    }
    if (strcmp(name, "PFX-rgb") == 0) {
        float s[15] = {0,10,35, 10,50,110, 30,130,200, 110,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_rgbdots(stages, names, n, 2.0f, 8.0f, 0.35f);
        return 1;
    }
    if (strcmp(name, "PFX-extremergb") == 0) {
        float s[15] = {0,10,35, 10,50,110, 30,130,200, 110,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_rgbdots(stages, names, n, 8.0f, 6.0f, 1.0f);
        return 1;
    }
    if (strcmp(name, "PFX-glitchyrgb-v2") == 0) {
        float s[15] = {0,10,35, 10,50,110, 30,130,200, 110,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        new_rgbdots(stages, names, n, 3.0f, 8.0f, 0.5f);
        new_rowtear(stages, names, n, 12.0f, 0.5f, 5.0f, 28.0f);
        return 1;
    }
    if (strcmp(name, "PFX-crispyrgb") == 0) {
        float s[15] = {0,10,35, 10,50,110, 30,130,200, 110,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_SHADING] = -100.0f;
        stages[4].p[GL_THRESHOLD] = 20.0f; stages[4].p[GL_RADIUS] = 10.0f; stages[4].p[GL_INTENSITY] = 0.2f;
        stages[5].p[GL_THRESHOLD] = 40.0f; stages[5].p[GL_RADIUS] = 20.0f; stages[5].p[GL_INTENSITY] = 0.2f;
        stages[6].p[GL_THRESHOLD] = 60.0f; stages[6].p[GL_RADIUS] = 30.0f; stages[6].p[GL_INTENSITY] = 0.2f;
        new_rgbdots(stages, names, n, 3.0f, 8.0f, 0.6f);
        return 1;
    }
    if (strcmp(name, "PFX-crispyrgb-mod") == 0) {
        float s[15] = {0,10,35, 10,50,110, 30,130,200, 110,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[2].p[CC_SHADING] = -100.0f;
        stages[4].p[GL_THRESHOLD] = 20.0f; stages[4].p[GL_RADIUS] = 10.0f; stages[4].p[GL_INTENSITY] = 0.2f;
        stages[5].p[GL_THRESHOLD] = 40.0f; stages[5].p[GL_RADIUS] = 20.0f; stages[5].p[GL_INTENSITY] = 0.2f;
        stages[6].p[GL_THRESHOLD] = 60.0f; stages[6].p[GL_RADIUS] = 30.0f; stages[6].p[GL_INTENSITY] = 0.2f;
        new_contour(&stages[2], 12.0f, 96.0f, 0.5f, 0.0f, 1.0f);
        new_rgbdots(stages, names, n, 3.0f, 8.0f, 0.6f);
        return 1;
    }
    if (strcmp(name, "PFX-glitter") == 0) {
        float s[15] = {0,10,35, 10,50,110, 30,130,200, 110,210,250, 230,250,255};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        look_set_stage(stages, names, n, "sparkle");
        stages[*n - 1].p[SP_PITCH] = 8.0f; stages[*n - 1].p[SP_PROB] = 0.15f; stages[*n - 1].p[SP_GAIN] = 1.2f;
        return 1;
    }
    if (strcmp(name, "PFX-thermal") == 0) {
        float s[15] = {0,0,10, 20,0,90, 120,10,160, 255,90,20, 255,230,120};
        new_base(stages, names, n); new_gradmap(&stages[3], s);
        stages[7].p[QC_SCALE] = 100.0f;
        new_pulse(stages, names, n, 2.5f, 0.15f, 0.0f);
        return 1;
    }
    (void)stops;
    return 0;
}

void look_load_preset(const char *name, look_stage_t *stages,
                             char names[][24], int *n)
{
    *n = 0;
    if (strcmp(name, "none") == 0) return; /* empty stack: identity */
    if (strncmp(name, "PFX-", 4) == 0 && look_load_new_preset(name, stages, names, n))
        return;
    if (strcmp(name, "PFX-transition") == 0) {
        /* Hand-built transition stack (tutorial 2), 20-frame burst
         * centred at frame 90. Keyframes attached by
         * look_load_transition_anims() after this returns. */
        look_set_stage(stages, names, n, "curves");
        look_set_stage(stages, names, n, "exposure");
        look_set_stage(stages, names, n, "ccball");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "qca");
        look_set_stage(stages, names, n, "radialblur");
        look_set_stage(stages, names, n, "composite");
        stages[1].p[EX_EXPOSURE] = 0.0f; stages[1].p[EX_OFFSET] = 0.0f; stages[1].p[EX_GAMMA] = 1.0f;
        look_stage_t *cc = &stages[2];
        cc->p[CC_PITCH_PX] = 3.6f; cc->p[CC_SIZE] = 30.0f; cc->p[CC_SHADING] = -75.0f;
        cc->p[CC_DISPLACE] = 0.0f; cc->p[CC_PROPERTY] = 0.0f; cc->p[CC_SCATTER] = 0.0f; cc->p[CC_COLORING] = 1.0f;
        stages[3].p[GL_THRESHOLD] = 20.0f; stages[3].p[GL_RADIUS] = 10.0f;  stages[3].p[GL_INTENSITY] = 0.7f;
        stages[4].p[GL_THRESHOLD] = 40.0f; stages[4].p[GL_RADIUS] = 300.0f; stages[4].p[GL_INTENSITY] = 1.0f;
        stages[5].p[GL_THRESHOLD] = 60.0f; stages[5].p[GL_RADIUS] = 600.0f; stages[5].p[GL_INTENSITY] = 1.3f;
        stages[6].p[QC_SCALE] = 100.0f;
        stages[7].p[RB_AMOUNT] = 0.0f; stages[7].p[RB_TAPS] = 12.0f;
        stages[8].p[CO_OPACITY] = 0.0f; stages[8].p[CO_MODE] = 1.0f; /* Add */
        return;
    }
    if (strcmp(name, "PFX-red") == 0 || strcmp(name, "PFX-pink") == 0 ||
        strcmp(name, "PFX-chromatic") == 0 || strcmp(name, "PFX-trippy") == 0 ||
        strcmp(name, "PFX-bluehologram") == 0 ||
        strcmp(name, "PFX-bluehologram-glitch") == 0 ||
        strcmp(name, "PFX-bluedisplace") == 0 ||
        strcmp(name, "PFX-classicdisplace") == 0 ||
        strcmp(name, "PFX-matrixglitch") == 0 ||
        strcmp(name, "PFX-corrupt") == 0 ||
        strcmp(name, "PFX-modulation") == 0 ||
        strcmp(name, "PFX-chromaticmod") == 0 ||
        strcmp(name, "PFX-hyperdrive") == 0 ||
        strcmp(name, "PFX-matrixparticle") == 0 ||
        strcmp(name, "PFX-glitchycolor") == 0 ||
        strcmp(name, "PFX-data") == 0) {
        /* T2 recipe; only tint/qca differ (colour presets), plus anims
         * attached by look_load_preset_anims() for the animated ones. */
        look_set_stage(stages, names, n, "curves");
        look_set_stage(stages, names, n, "exposure");
        look_set_stage(stages, names, n, "ccball");
        look_set_stage(stages, names, n, "tint");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "qca");
        stages[1].p[EX_EXPOSURE] = 0.5f;
        look_stage_t *cc = &stages[2];
        cc->p[CC_PITCH_PX] = 3.6f; cc->p[CC_SIZE] = 110.0f; cc->p[CC_SHADING] = -50.0f;
        cc->p[CC_DISPLACE] = 58.0f; cc->p[CC_PROPERTY] = 0.0f; cc->p[CC_SCATTER] = 0.0f; cc->p[CC_COLORING] = 0.0f;
        look_stage_t *ti = &stages[3];
        ti->p[TI_AMOUNT] = 1.0f;
        stages[4].p[GL_THRESHOLD] = 20.0f; stages[4].p[GL_RADIUS] = 10.0f;  stages[4].p[GL_INTENSITY] = 0.7f;
        stages[5].p[GL_THRESHOLD] = 40.0f; stages[5].p[GL_RADIUS] = 300.0f; stages[5].p[GL_INTENSITY] = 1.0f;
        stages[6].p[GL_THRESHOLD] = 60.0f; stages[6].p[GL_RADIUS] = 600.0f; stages[6].p[GL_INTENSITY] = 1.3f;
        stages[7].p[QC_SCALE] = 101.5f;
        if (strcmp(name, "PFX-red") == 0) {
            ti->p[TI_BLACK_R] = 20.0f; ti->p[TI_BLACK_G] = 0.0f; ti->p[TI_BLACK_B] = 0.0f;
            ti->p[TI_WHITE_R] = 255.0f; ti->p[TI_WHITE_G] = 60.0f; ti->p[TI_WHITE_B] = 60.0f;
        } else if (strcmp(name, "PFX-pink") == 0) {
            ti->p[TI_BLACK_R] = 25.0f; ti->p[TI_BLACK_G] = 0.0f; ti->p[TI_BLACK_B] = 20.0f;
            ti->p[TI_WHITE_R] = 255.0f; ti->p[TI_WHITE_G] = 120.0f; ti->p[TI_WHITE_B] = 200.0f;
        } else if (strcmp(name, "PFX-chromatic") == 0) {
            ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
            ti->p[TI_WHITE_R] = 168.0f; ti->p[TI_WHITE_G] = 240.0f; ti->p[TI_WHITE_B] = 255.0f;
            stages[7].p[QC_SCALE] = 103.0f; /* stronger fringe */
        } else if (strcmp(name, "PFX-trippy") == 0) {
            ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
            ti->p[TI_WHITE_R] = 168.0f; ti->p[TI_WHITE_G] = 240.0f; ti->p[TI_WHITE_B] = 255.0f;
            look_set_stage(stages, names, n, "hueshift");
        } else if (strcmp(name, "PFX-bluedisplace") == 0) {
            /* evidence: BLUE PARTICLE DISPLACE (tutorial1 280-336s),
             * mild displacement (-58) instead of the plugin's -127 */
            cc->p[CC_SHADING] = -75.0f; cc->p[CC_DISPLACE] = -58.0f; cc->p[CC_COLORING] = 1.0f;
            ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
            ti->p[TI_WHITE_R] = 140.0f; ti->p[TI_WHITE_G] = 200.0f; ti->p[TI_WHITE_B] = 255.0f;
        } else if (strcmp(name, "PFX-classicdisplace") == 0) {
            /* no reference: T2 recipe, white tint, mild negative displace */
            cc->p[CC_DISPLACE] = -58.0f;
            ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
            ti->p[TI_WHITE_R] = 200.0f; ti->p[TI_WHITE_G] = 230.0f; ti->p[TI_WHITE_B] = 225.0f;
        } else if (strcmp(name, "PFX-matrixglitch") == 0) {
            /* no reference: green tint, posterized bursts via anims */
            ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 0.0f;
            ti->p[TI_WHITE_R] = 170.0f; ti->p[TI_WHITE_G] = 255.0f; ti->p[TI_WHITE_B] = 170.0f;
        } else if (strcmp(name, "PFX-corrupt") == 0) {
            /* no reference: bands + scatter/hue wiggle bursts via anims */
            ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
            ti->p[TI_WHITE_R] = 168.0f; ti->p[TI_WHITE_G] = 240.0f; ti->p[TI_WHITE_B] = 255.0f;
            look_set_stage(stages, names, n, "bands");
        } else if (strcmp(name, "PFX-modulation") == 0 ||
                   strcmp(name, "PFX-chromaticmod") == 0) {
            /* evidence: BLUE PARTICLE MODULATION (tutorial1 366-434s) */
            ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
            ti->p[TI_WHITE_R] = 140.0f; ti->p[TI_WHITE_G] = 220.0f; ti->p[TI_WHITE_B] = 255.0f;
            if (strcmp(name, "PFX-chromaticmod") == 0) stages[7].p[QC_SCALE] = 103.0f;
            look_set_stage(stages, names, n, "bands");
            if (strcmp(name, "PFX-chromaticmod") == 0)
                look_set_stage(stages, names, n, "hueshift");
        } else if (strcmp(name, "PFX-hyperdrive") == 0) {
            /* no reference */
            ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
            ti->p[TI_WHITE_R] = 140.0f; ti->p[TI_WHITE_G] = 220.0f; ti->p[TI_WHITE_B] = 255.0f;
            look_set_stage(stages, names, n, "bands");
        } else if (strcmp(name, "PFX-matrixparticle") == 0) {
            /* no reference: green tint + bands */
            ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 0.0f;
            ti->p[TI_WHITE_R] = 170.0f; ti->p[TI_WHITE_G] = 255.0f; ti->p[TI_WHITE_B] = 170.0f;
            look_set_stage(stages, names, n, "bands");
        } else if (strcmp(name, "PFX-glitchycolor") == 0) {
            /* no reference */
            ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
            ti->p[TI_WHITE_R] = 168.0f; ti->p[TI_WHITE_G] = 240.0f; ti->p[TI_WHITE_B] = 255.0f;
            look_set_stage(stages, names, n, "hueshift");
            look_set_stage(stages, names, n, "bands");
        } else { /* PFX-data: no reference */
            ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
            ti->p[TI_WHITE_R] = 168.0f; ti->p[TI_WHITE_G] = 240.0f; ti->p[TI_WHITE_B] = 255.0f;
            look_set_stage(stages, names, n, "bands");
        }
        return;
    }
    if (strcmp(name, "T6") == 0 || strcmp(name, "T6diffuse") == 0) {
        /* Approved T2 recipe + green tint, no qca. T6 = diffuse OFF,
         * T6diffuse = same stack with diffuse (error 0.7, green palette)
         * before tint. */
        int with_diffuse = strcmp(name, "T6diffuse") == 0;
        look_set_stage(stages, names, n, "curves");
        look_set_stage(stages, names, n, "exposure");
        look_set_stage(stages, names, n, "ccball");
        if (with_diffuse) look_set_stage(stages, names, n, "diffuse");
        look_set_stage(stages, names, n, "tint");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        stages[1].p[EX_EXPOSURE] = 0.5f; /* exposure */
        look_stage_t *cc = &stages[2];
        cc->p[CC_PITCH_PX] = 3.6f; cc->p[CC_SIZE] = 110.0f; cc->p[CC_SHADING] = -50.0f;
        cc->p[CC_DISPLACE] = 58.0f; cc->p[CC_PROPERTY] = 0.0f; cc->p[CC_SCATTER] = 0.0f; cc->p[CC_COLORING] = 0.0f;
        look_stage_t *ti = &stages[3 + (with_diffuse ? 1 : 0)];
        ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 0.0f;
        ti->p[TI_WHITE_R] = 170.0f; ti->p[TI_WHITE_G] = 255.0f; ti->p[TI_WHITE_B] = 170.0f;
        ti->p[TI_AMOUNT] = 1.0f;
        int g0 = 4 + (with_diffuse ? 1 : 0);
        stages[g0].p[GL_THRESHOLD] = 20.0f; stages[g0].p[GL_RADIUS] = 10.0f;  stages[g0].p[GL_INTENSITY] = 0.7f;
        stages[g0 + 1].p[GL_THRESHOLD] = 40.0f; stages[g0 + 1].p[GL_RADIUS] = 300.0f; stages[g0 + 1].p[GL_INTENSITY] = 1.0f;
        stages[g0 + 2].p[GL_THRESHOLD] = 60.0f; stages[g0 + 2].p[GL_RADIUS] = 600.0f; stages[g0 + 2].p[GL_INTENSITY] = 1.3f;
        return;
    }
    if (strcmp(name, "T6dash") == 0 || strcmp(name, "T6dim") == 0) {
        int dim = strcmp(name, "T6dim") == 0;
        /* Original dash field: ccball(displace ~100 saturation) -> diffuse
         * -> tint green -> glow 20%/50, 40%/300/0.7, 60%/600/0.4; no qca. */
        look_set_stage(stages, names, n, "exposure");
        look_set_stage(stages, names, n, "ccball");
        look_set_stage(stages, names, n, "diffuse");
        look_set_stage(stages, names, n, "tint");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        look_set_stage(stages, names, n, "glow");
        stages[0].p[EX_EXPOSURE] = 0.5f; /* exposure: lift dark model.mp4 */
        look_stage_t *cc = &stages[1];
        cc->p[CC_PITCH_PX] = 3.6f; cc->p[CC_SIZE] = 110.0f; cc->p[CC_SHADING] = -50.0f;
        cc->p[CC_DISPLACE] = 100.0f; cc->p[CC_PROPERTY] = 1.0f; cc->p[CC_SCATTER] = 0.0f; cc->p[CC_COLORING] = 1.0f;
        look_stage_t *ti = &stages[3];
        ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = dim ? 8.0f : 15.0f; ti->p[TI_BLACK_B] = 0.0f;
        ti->p[TI_WHITE_R] = dim ? 140.0f : 170.0f;
        ti->p[TI_WHITE_G] = dim ? 230.0f : 255.0f;
        ti->p[TI_WHITE_B] = dim ? 150.0f : 170.0f;
        ti->p[TI_AMOUNT] = 1.0f;
        stages[4].p[GL_THRESHOLD] = 20.0f; stages[4].p[GL_RADIUS] = 50.0f;  stages[4].p[GL_INTENSITY] = 0.7f;
        stages[5].p[GL_THRESHOLD] = 40.0f; stages[5].p[GL_RADIUS] = 300.0f; stages[5].p[GL_INTENSITY] = 0.7f;
        stages[6].p[GL_THRESHOLD] = 60.0f; stages[6].p[GL_RADIUS] = 600.0f; stages[6].p[GL_INTENSITY] = 0.4f;
        return;
    }
    int is_t2 = strcmp(name, "T2") == 0, is_t3 = strcmp(name, "T3") == 0;
    int is_t4 = strcmp(name, "T4") == 0, is_t5 = strcmp(name, "T5") == 0;
    int is_t7 = strcmp(name, "T7") == 0;
    if (!is_t2 && !is_t3 && !is_t4 && !is_t5 && !is_t7 &&
        strcmp(name, "T1") != 0)
        die("--look: unknown preset");
    /* curves -> exposure -> [edges] -> ccball -> tint -> glow x3 -> qca.
     * AE values from ref/AE-STACKS.md; size/exposure/tint calibrated on
     * model.mp4 (see QA.md). --look-set tunes after this. */
    look_set_stage(stages, names, n, "curves");
    look_set_stage(stages, names, n, "exposure");
    if (is_t3) look_set_stage(stages, names, n, "edges");
    look_set_stage(stages, names, n, "ccball");
    look_set_stage(stages, names, n, "tint");
    look_set_stage(stages, names, n, "glow");
    look_set_stage(stages, names, n, "glow");
    look_set_stage(stages, names, n, "glow");
    look_set_stage(stages, names, n, "qca");
    int off = is_t3 ? 1 : 0; /* edges inserted before ccball */
    look_stage_t *ex = &stages[1];
    look_stage_t *cc = &stages[2 + off];
    look_stage_t *ti = &stages[3 + off];
    ex->p[EX_EXPOSURE] = 0.6f; ex->p[EX_OFFSET] = 0.0f; ex->p[EX_GAMMA] = 1.0f; /* exposure, offset, gamma */
    cc->p[CC_PITCH_PX] = 3.6f; cc->p[CC_SIZE] = 110.0f; cc->p[CC_SHADING] = -50.0f;
    cc->p[CC_DISPLACE] = 58.0f; cc->p[CC_PROPERTY] = 0.0f; cc->p[CC_SCATTER] = 0.0f; cc->p[CC_COLORING] = 0.0f;
    stages[4 + off].p[GL_THRESHOLD] = 20.0f; stages[4 + off].p[GL_RADIUS] = 10.0f;  stages[4 + off].p[GL_INTENSITY] = 0.7f;
    stages[5 + off].p[GL_THRESHOLD] = 40.0f; stages[5 + off].p[GL_RADIUS] = 300.0f; stages[5 + off].p[GL_INTENSITY] = 1.0f;
    stages[6 + off].p[GL_THRESHOLD] = 60.0f; stages[6 + off].p[GL_RADIUS] = 600.0f; stages[6 + off].p[GL_INTENSITY] = 1.3f;
    stages[7 + off].p[QC_SCALE] = 100.3f;
    ti->p[TI_AMOUNT] = 1.0f;
    if (is_t2) { /* white/ice: approved 04-T2 (f4c74d8) */
        ex->p[EX_EXPOSURE] = 0.5f;
        ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
        ti->p[TI_WHITE_R] = 168.0f; ti->p[TI_WHITE_G] = 240.0f; ti->p[TI_WHITE_B] = 255.0f;
        stages[7 + off].p[QC_SCALE] = 101.5f;
    } else if (is_t3) { /* T2 recipe + edges stage before ccball */
        ex->p[EX_EXPOSURE] = 0.5f;
        ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
        ti->p[TI_WHITE_R] = 168.0f; ti->p[TI_WHITE_G] = 240.0f; ti->p[TI_WHITE_B] = 255.0f;
        stages[7 + off].p[QC_SCALE] = 101.5f;
    } else if (is_t4) { /* blue grain: T2-style mild displacement, Crisp (1fcc85b) */
        ex->p[EX_EXPOSURE] = 0.5f;
        cc->p[CC_SHADING] = -50.0f; cc->p[CC_DISPLACE] = 58.0f; cc->p[CC_COLORING] = 0.0f;
        ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 30.0f;
        ti->p[TI_WHITE_R] = 140.0f; ti->p[TI_WHITE_G] = 200.0f; ti->p[TI_WHITE_B] = 255.0f;
        stages[7 + off].p[QC_SCALE] = 100.8f;
    } else if (is_t5) { /* T2 recipe + cyan tint, navy floor, threshold offset */
        ex->p[EX_EXPOSURE] = 0.5f; ex->p[EX_OFFSET] = -0.1f;
        ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 0.0f; ti->p[TI_BLACK_B] = 60.0f;
        ti->p[TI_WHITE_R] = 140.0f; ti->p[TI_WHITE_G] = 220.0f; ti->p[TI_WHITE_B] = 255.0f;
    } else if (is_t7) { /* T2 recipe + olive tint, lower saturation */
        ex->p[EX_EXPOSURE] = 0.5f;
        ti->p[TI_BLACK_R] = 25.0f; ti->p[TI_BLACK_G] = 30.0f; ti->p[TI_BLACK_B] = 10.0f;
        ti->p[TI_WHITE_R] = 170.0f; ti->p[TI_WHITE_G] = 200.0f; ti->p[TI_WHITE_B] = 140.0f;
        stages[7 + off].p[QC_SCALE] = 101.5f;
    } else { /* T1 green: 04-T2 recipe, green tint */
        ex->p[EX_EXPOSURE] = 0.5f;
        ti->p[TI_BLACK_R] = 0.0f; ti->p[TI_BLACK_G] = 15.0f; ti->p[TI_BLACK_B] = 0.0f;
        ti->p[TI_WHITE_R] = 170.0f; ti->p[TI_WHITE_G] = 255.0f; ti->p[TI_WHITE_B] = 170.0f;
        stages[7 + off].p[QC_SCALE] = 101.5f;
    }
    if (is_t3) stages[2].p[ED_AMOUNT] = 0.4f; /* edges amount */
}

/* Attach preset keyframes/wiggles (PFX-transition burst, trippy hue
 * cycle, bluehologram displace wiggle, glitch bursts). */
void look_load_preset_anims(const char *name, look_anim_t *anims, int *nanim)
{
    /* Step 6 hologram -x presets reuse their base preset's anims
     * exactly (mono-x's contour_amp anim is dropped with contour). */
    char lookup_name[64];
    const char *lookup = name;
    if (strcmp(name, "PFX-glow-strings") == 0)
        lookup = "PFX-dots-small"; /* same stack, so same animations */
    int dots, no_sway_shimmer;
    if (holo_x_lookup(name, &dots, &no_sway_shimmer)) {
        size_t len = strlen(name);
        memcpy(lookup_name, name, len - 2); lookup_name[len - 2] = '\0';
        lookup = lookup_name;
    }
    int mod_waves = 0;
    if (mod_x_lookup(name, &mod_waves)) {
        size_t len = strlen(name);
        memcpy(lookup_name, name, len - 2); lookup_name[len - 2] = '\0';
        lookup = lookup_name;
    }
    int glitch_x = 0;
    if (glitch_x_lookup(name)) {
        size_t len = strlen(name);
        memcpy(lookup_name, name, len - 2); lookup_name[len - 2] = '\0';
        lookup = lookup_name;
        glitch_x = 1;
    }
    static const struct { const char *preset; const char *stage; const char *key; const char *spec; } K[] = {
        { "PFX-transition", "ccball", "displace", "80:0,90:-331,100:0" },
        { "PFX-transition", "qca", "scale", "80:100,90:110,100:100" },
        { "PFX-transition", "exposure", "exposure", "80:0,90:4,100:0" },
        { "PFX-transition", "composite", "opacity", "80:0,90:1,100:0" },
        { "PFX-trippy", "hueshift", "angle", "0:0,60:360" },
        { "PFX-bluehologram", "ccball", "displace", "wiggle(0.3,8,42)" },
        { "PFX-bluehologram-glitch", "ccball", "displace", "posterize(6,wiggle(1.5,40,7))" },
        { "PFX-bluehologram-glitch", "ccball", "scatter", "posterize(6,wiggle(2,3,11))" },
        { "PFX-bluehologram-glitch", "qca", "scale", "posterize(6,wiggle(1.5,1.5,13))" },
        { "PFX-bluedisplace", "ccball", "displace", "wiggle(0.5,8,21)" },
        { "PFX-classicdisplace", "ccball", "displace", "wiggle(0.5,8,23)" },
        { "PFX-classicdisplace", "ccball", "scatter", "wiggle(1,1.5,25)" },
        { "PFX-matrixglitch", "ccball", "displace", "posterize(6,wiggle(1.5,30,27))" },
        { "PFX-matrixglitch", "ccball", "scatter", "posterize(6,wiggle(2,3,29))" },
        { "PFX-matrixglitch", "qca", "scale", "posterize(6,wiggle(1.5,1.5,31))" },
        { "PFX-corrupt", "ccball", "displace", "posterize(6,wiggle(2,25,33))" },
        { "PFX-corrupt", "ccball", "scatter", "posterize(6,wiggle(2.5,4,35))" },
        { "PFX-corrupt", "bands", "period", "posterize(6,wiggle(0.5,16,37))" },
        { "PFX-modulation", "bands", "period", "64" },
        { "PFX-modulation", "bands", "width", "0.7" },
        { "PFX-modulation", "bands", "speed", "2" },
        { "PFX-modulation", "bands", "gain", "0.08" },
        { "PFX-modulation", "bands", "mode", "1" },
        { "PFX-modulation", "bands", "slant", "0.35" },
        { "PFX-modulation-x", "bands", "period", "64" },
        { "PFX-modulation-x", "bands", "width", "0.7" },
        { "PFX-modulation-x", "bands", "speed", "2" },
        { "PFX-modulation-x", "bands", "gain", "0.08" },
        { "PFX-modulation-x", "bands", "mode", "1" },
        { "PFX-modulation-x", "bands", "slant", "0.35" },
        { "PFX-modulation-soft", "bands", "period", "64" },
        { "PFX-modulation-soft", "bands", "width", "0.7" },
        { "PFX-modulation-soft", "bands", "speed", "2" },
        { "PFX-modulation-soft", "bands", "gain", "0.08" },
        { "PFX-modulation-soft", "bands", "mode", "1" },
        { "PFX-modulation-soft", "bands", "slant", "0.35" },
        { "PFX-chromaticmod", "bands", "period", "64" },
        { "PFX-chromaticmod", "bands", "width", "0.7" },
        { "PFX-chromaticmod", "bands", "speed", "2" },
        { "PFX-chromaticmod", "bands", "gain", "0.08" },
        { "PFX-chromaticmod", "bands", "mode", "1" },
        { "PFX-chromaticmod", "bands", "slant", "0.35" },
        { "PFX-chromaticmod", "hueshift", "angle", "wiggle(0.1,30,39)" },
        { "PFX-hyperdrive", "ccball", "displace", "wiggle(0.5,12,41)" },
        { "PFX-hyperdrive", "bands", "period", "48" },
        { "PFX-hyperdrive", "bands", "width", "0.7" },
        { "PFX-hyperdrive", "bands", "speed", "4" },
        { "PFX-hyperdrive", "bands", "gain", "0.08" },
        { "PFX-hyperdrive", "bands", "mode", "1" },
        { "PFX-hyperdrive", "bands", "slant", "0.35" },
        { "PFX-matrixparticle", "bands", "period", "64" },
        { "PFX-matrixparticle", "bands", "width", "0.7" },
        { "PFX-matrixparticle", "bands", "speed", "2" },
        { "PFX-matrixparticle", "bands", "gain", "0.08" },
        { "PFX-matrixparticle", "bands", "mode", "1" },
        { "PFX-matrixparticle", "bands", "slant", "0.35" },
        { "PFX-glitchycolor", "hueshift", "angle", "wiggle(0.7,60,43)" },
        { "PFX-glitchycolor", "bands", "period", "56" },
        { "PFX-glitchycolor", "bands", "width", "0.7" },
        { "PFX-glitchycolor", "bands", "speed", "3" },
        { "PFX-glitchycolor", "bands", "gain", "0.08" },
        { "PFX-glitchycolor", "bands", "mode", "1" },
        { "PFX-glitchycolor", "bands", "slant", "0.35" },
        { "PFX-data", "ccball", "displace", "wiggle(0.5,10,45)" },
        { "PFX-data", "bands", "period", "40" },
        { "PFX-data", "bands", "width", "0.7" },
        { "PFX-data", "bands", "speed", "5" },
        { "PFX-data", "bands", "gain", "0.08" },
        { "PFX-data", "bands", "mode", "1" },
        { "PFX-data", "bands", "slant", "0.35" },
        /* v5 new presets */
        { "PFX-modulation-v2", "ccball", "contour_amp", "wiggle(0.2,3,51)" },
        { "PFX-modulation-v2", "ccball", "displace", "wiggle(0.3,6,53)" },
        { "PFX-chromaticmod-v2", "ccball", "contour_amp", "wiggle(0.2,3,55)" },
        { "PFX-chromaticmod-b", "ccball", "contour_amp", "wiggle(0.2,3,57)" },
        { "PFX-corrupt-v2", "ccball", "contour_amp", "posterize(6,wiggle(0.5,4,59))" },
        { "PFX-data-v2", "ccball", "contour_amp", "wiggle(0.25,3,61)" },
        { "PFX-glitchycolor-v2", "ccball", "contour_amp", "wiggle(0.2,3,63)" },
        { "PFX-glitchycolor-v2", "hueshift", "angle", "posterize(6,wiggle(0.7,60,65))" },
        { "PFX-matrixparticle-v2", "ccball", "contour_amp", "wiggle(0.2,3,67)" },
        { "PFX-trippy-v1", "hueshift", "angle", "0:0,60:360" },
        { "PFX-mono", "ccball", "contour_amp", "wiggle(0.2,2,69)" },
        { "PFX-chromatic-diffmod-v1", "ccball", "contour_amp", "wiggle(0.2,3,71)" },
        { "PFX-chromatic-diffmod-v2", "ccball", "contour_amp", "wiggle(0.2,3,73)" },
        { "PFX-hyperdiffused", "ccball", "contour_amp", "wiggle(0.25,3,75)" },
        { "PFX-crispyrgb-mod", "ccball", "contour_amp", "wiggle(0.2,3,77)" },
        { "PFX-radialglitch", "radialblur", "amount", "posterize(6,wiggle(1.0,6,79))" },
        { "PFX-radialglitch-v2", "radialblur", "amount", "posterize(6,wiggle(1.2,12,81))" },
        { "PFX-cyber", "ccball", "displace", "wiggle(0.3,6,83)" },
        { "PFX-heatwave", "ccball", "displace", "wiggle(0.3,6,85)" },
        { "PFX-lava", "ccball", "displace", "wiggle(0.3,6,87)" },
        { "PFX-matrix", "ccball", "displace", "wiggle(0.4,8,89)" },
        { "PFX-matrix-x", "ccball", "displace", "wiggle(0.4,8,89)" },
        { "PFX-matrix-dots", "ccball", "displace", "wiggle(0.4,8,89)" },
        { "PFX-matrix-soft", "ccball", "displace", "wiggle(0.4,8,89)" },
        { "PFX-matrixscan", "ccball", "displace", "wiggle(0.4,8,91)" },
        { "PFX-purple", "ccball", "displace", "wiggle(0.3,6,93)" },
        { "PFX-ultraviolet", "ccball", "displace", "wiggle(0.3,6,95)" },
        { "PFX-bluehologram-v2", "ccball", "displace", "wiggle(0.3,6,97)" },
        { "PFX-blueparticle-v1", "ccball", "displace", "wiggle(0.3,6,99)" },
        { "PFX-blueparticle-v2", "ccball", "displace", "wiggle(0.3,6,101)" },
        { "PFX-matrixparticleholo-v1", "ccball", "displace", "wiggle(0.3,6,103)" },
        { "PFX-matrixparticleholo-v2", "ccball", "displace", "wiggle(0.3,6,105)" },
        { "PFX-classicdisplace-v2", "ccball", "displace", "wiggle(0.5,8,107)" },
        { "PFX-blue-glitchdisplace", "ccball", "displace", "posterize(6,wiggle(1.5,30,109))" },
        { "PFX-glitch-x", "ccball", "displace", "posterize(6,wiggle(1.5,30,109))" },
        { "PFX-classic-glitchdisplace", "ccball", "displace", "posterize(6,wiggle(1.5,30,111))" },
        { "PFX-chromatic-displace", "ccball", "displace", "wiggle(0.5,8,113)" },
        { "PFX-chromatic-glitchdisplace", "ccball", "displace", "posterize(6,wiggle(1.5,30,115))" },
        { "PFX-lines-fine", "ccball", "displace", "wiggle(0.4,8,89)" },
        { "PFX-strings", "exposure", "exposure", "posterize(10,wiggle(10,0.07,131))" },
        { "PFX-strings-hot", "exposure", "exposure", "posterize(10,wiggle(10,0.07,131))" },
        { "PFX-classicdisplace-addon", "ccball", "displace", "wiggle(0.5,8,117)" },
    };
    for (unsigned i = 0; i < sizeof K / sizeof K[0]; i++) {
        if (strcmp(K[i].preset, lookup) != 0) continue;
        if (strcmp(name, "PFX-mono-x") == 0 && strcmp(K[i].key, "contour_amp") == 0) continue;
        if (mod_waves && (strcmp(K[i].stage, "bands") == 0 ||
                          strcmp(K[i].key, "contour_amp") == 0)) continue;
        if (glitch_x && (strcmp(K[i].stage, "bands") == 0 ||
                         strcmp(K[i].stage, "rgbdots") == 0 ||
                         strcmp(K[i].key, "contour_amp") == 0)) continue;
        if (*nanim >= 32) die("--look: too many animations");
        look_anim_t *an = &anims[*nanim];
        look_anim_parse(an, K[i].spec, "--look");
        snprintf(an->stage, sizeof an->stage, "%s", K[i].stage);
        an->occ = -1;
        snprintf(an->key, sizeof an->key, "%s", K[i].key);
        (*nanim)++;
    }
}

/* Background preset for a --look preset whose last stage is behind:
 * rendered on a copy of each frame first, then composited by behind. */
const char *look_behind_preset(const char *name)
{
    if (strcmp(name, "PFX-glow-strings") == 0) return "PFX-strings";
    return NULL;
}
