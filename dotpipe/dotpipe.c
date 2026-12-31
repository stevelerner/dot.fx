/* dotpipe — raw-video pipe effect host.
 *
 * ffmpeg as codec only, dotpipe as the effect engine (no frei0r, no
 * custom ffmpeg build — any ffmpeg works, even a minimal one):
 *
 *   ffmpeg -i in.mp4 -f rawvideo -pix_fmt rgb24 - \
 *     | dotpipe -w 720 -h 1280 --dotgate 28 8 10 \
 *     | ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -r 24 -i - out.mp4
 *
 * Reads raw RGB24 frames (w*h*3 bytes each) from stdin, applies the
 * selected effects IN COMMAND-LINE ORDER (like an ffmpeg filter chain),
 * writes to stdout. No effects = byte-identical passthrough.
 *
 * Clock: like the frei0r adapter, legacy effects tick on whole seconds
 * and the 24 fps group (tapewow, dotgate, vid.glitch) ticks at 24 Hz,
 * so for a --fps N source (N may be fractional, e.g. 60000/1001) the
 * core frame index is (int)(frame*24/N) for the 24 fps group and
 * (int)(frame/N) otherwise — the adapter's own semantics.
 *
 * Usage:
 *   dotpipe -w <width> -h <height> [--fps 24] [options]
 *
 * Options (values are the raw core parameters):
 *   --scanlines <intensity 0-1> <period> <offset>
 *   --mask grille|slot|triad <intensity 0-1> <pitch>
 *   --barrel <amount 0-1> [zoom 0-1]
 *   --bloom <amount> [threshold 0-1] [radius]
 *   --vignette <amount 0-1>
 *   --overscan <radius> [margin]
 *   --bleed <radius> [amount]
 *   --lumar <amount 0-1> <wavelength>
 *   --rainbow <amount 0-1> <period_y> <period_t>
 *   --wow <amplitude> [period]
 *   --dotgate <size> [speed [gate]]
 *   --dotportal <size> [fill [gate [halftone [relief [level [glow [color [color2 [crisp [shape [aspect [layout [depth [split]]]]]]]]]]]]]]]]]
 *   --swarm <pitch> <life> <drift> <birth> <shape> [cap]
 *   --subject person|any  (cutout subject, with --look/--look-stack; default person)
 *     persistent particles (Metal stream stage, after the effects, on black;
 *     deterministic for the input sequence from frame 0)
 *   --spacengrave <size> [fill [halftone [line [level [grain [color [dim [gate [texture [contour [density]]]]]]]]]]]]]
 *   --glitch <amount> [rgb [noise [bands [blocks [scan [quant [vtear [seed]]]]]]]]
 *   --vapor <slow 1+> [decay 0-100] [faint 0-100] [streak 0-100] [dir 0-2]
 *     temporal mode — use last: repeats every output frame `slow` times
 *     (slow motion) and adds a decaying trail fed ONLY where the ink
 *     advances horizontally (a pixel that just lit up with ink already
 *     in its row) — vertical motion leaves no trail, and the trail
 *     never darkens the current frame.
 *     streak = 0 (default): the trail fades in place around the moving
 *       edge (haze/fog).
 *     streak > 0: the trail is additionally smeared along the X axis
 *       with a per-pixel decay of streak% (a horizontal tail — clear
 *       line, no vertical spread; 90 = long tail, 70 = short tail).
 *     dir (default 0): 0 = tail in both directions (symmetric comet,
 *       reads as smoke), 1 = tail extends only to the RIGHT of the
 *       feed point (a one-way left-to-right streak), 2 = only LEFT.
 *
 * 0-100 adapter dials convert to core values as in frei0r-adapter/
 * retrofx.c (e.g. scanlines 65 -> 0.65, shadowmask 4 -> 0.048,
 * chromablood 25 -> bleed radius 4 px, barrel 35 -> 0.41).
 */

#if !defined(__APPLE__) || !defined(__arm64__)
#error "dotpipe requires macOS on Apple silicon (arm64)"
#endif

#include <ctype.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "dot.h"
#include "glitch.h"
#include "metal_fx.h"
#include "fx_crt.h"
#include "fx_stream.h"
#include "fx_vhs.h"
#include "look.h"
#include "matte.h"
#include "swarm.h"

static void die(const char *msg)
{
    fprintf(stderr, "dotpipe: %s\n", msg);
    exit(1);
}

typedef struct { char stage[24]; char key[24]; char val[32]; int occ; } look_set_t;

/* --look-anim: per-frame parameter animation. Keyframes
 * "f0:v0[:ease],f1:v1[:ease]..." (ease linear | easeInOut | hold,
 * default easeInOut), optionally prefixed "posterize(fps):", or a
 * single expression: a number, wiggle(freq,amp,seed), or
 * posterize(fps,expr). Evaluated on a per-frame working copy. */
enum { ANIM_EASE_LINEAR = 0, ANIM_EASE_INOUT = 1, ANIM_EASE_HOLD = 2 };
typedef struct { int frame; float value; int ease; } look_key_t;
typedef struct {
    char stage[24]; int occ; char key[24];
    int posterize_fps; /* 0 = none */
    int is_wiggle;
    double wiggle_freq, wiggle_amp;
    unsigned wiggle_seed;
    look_key_t keys[128];
    int nkeys;
} look_anim_t;

/* One table for --look-set and --look-anim: stage, setting name, slot.
 * Every setting name from the T1 table in PLAN.md; constants only.
 * GL_COLOR_* and GM_STOPS have no setting name, so no row. */
static const struct { const char *stage; const char *name; int pi; } look_param_table[] = {
    /* curves */
    { "curves", "pt0x", CU_PT0X }, { "curves", "pt0y", CU_PT0Y },
    { "curves", "pt1x", CU_PT1X }, { "curves", "pt1y", CU_PT1Y },
    { "curves", "pt2x", CU_PT2X }, { "curves", "pt2y", CU_PT2Y },
    { "curves", "pt3x", CU_PT3X }, { "curves", "pt3y", CU_PT3Y },
    /* exposure */
    { "exposure", "exposure", EX_EXPOSURE }, { "exposure", "offset", EX_OFFSET },
    { "exposure", "gamma", EX_GAMMA },
    /* transform */
    { "transform", "scale", TF_SCALE },
    /* ccball */
    { "ccball", "pitch_px", CC_PITCH_PX }, { "ccball", "size", CC_SIZE },
    { "ccball", "shading", CC_SHADING }, { "ccball", "displace", CC_DISPLACE },
    { "ccball", "property", CC_PROPERTY }, { "ccball", "scatter", CC_SCATTER },
    { "ccball", "coloring", CC_COLORING }, { "ccball", "contour_amp", CC_CONTOUR_AMP },
    { "ccball", "contour_period", CC_CONTOUR_PERIOD },
    { "ccball", "contour_speed", CC_CONTOUR_SPEED },
    { "ccball", "contour_dir", CC_CONTOUR_DIR },
    { "ccball", "contour_weight", CC_CONTOUR_WEIGHT },
    { "ccball", "key_lo", CC_KEY_LO }, { "ccball", "key_hi", CC_KEY_HI },
    { "ccball", "relief_r", CC_RELIEF_R }, { "ccball", "relief_amp", CC_RELIEF_AMP },
    { "ccball", "sway_deg", CC_SWAY_DEG }, { "ccball", "sway_period", CC_SWAY_PERIOD },
    { "ccball", "rows", CC_ROWS }, { "ccball", "shimmer", CC_SHIMMER },
    { "ccball", "size_min", CC_SIZE_MIN }, { "ccball", "size_max", CC_SIZE_MAX },
    { "ccball", "size_gamma", CC_SIZE_GAMMA }, { "ccball", "ink_floor", CC_INK_FLOOR },
    { "ccball", "cell_avg", CC_CELL_AVG }, { "ccball", "detail", CC_DETAIL },
    { "ccball", "follow", CC_FOLLOW }, { "ccball", "body", CC_BODY },
    /* tint */
    { "tint", "black_r", TI_BLACK_R }, { "tint", "black_g", TI_BLACK_G },
    { "tint", "black_b", TI_BLACK_B }, { "tint", "white_r", TI_WHITE_R },
    { "tint", "white_g", TI_WHITE_G }, { "tint", "white_b", TI_WHITE_B },
    { "tint", "amount", TI_AMOUNT },
    /* glow */
    { "glow", "threshold", GL_THRESHOLD }, { "glow", "radius", GL_RADIUS },
    { "glow", "intensity", GL_INTENSITY }, { "glow", "amount", GL_AMOUNT },
    /* qca */
    { "qca", "scale", QC_SCALE },
    /* diffuse */
    { "diffuse", "error_across", DF_ERROR_ACROSS }, { "diffuse", "count", DF_COUNT },
    /* edges */
    { "edges", "amount", ED_AMOUNT },
    /* radialblur */
    { "radialblur", "amount", RB_AMOUNT }, { "radialblur", "taps", RB_TAPS },
    /* composite */
    { "composite", "opacity", CO_OPACITY }, { "composite", "mode", CO_MODE },
    /* hueshift */
    { "hueshift", "angle", HU_ANGLE },
    /* bands */
    { "bands", "period", BA_PERIOD }, { "bands", "width", BA_WIDTH },
    { "bands", "speed", BA_SPEED }, { "bands", "gain", BA_GAIN },
    { "bands", "mode", BA_MODE }, { "bands", "slant", BA_SLANT },
    /* gradmap */
    { "gradmap", "amount", GM_AMOUNT },
    /* pulse */
    { "pulse", "period", PU_PERIOD }, { "pulse", "depth", PU_DEPTH },
    { "pulse", "posterize", PU_POSTERIZE }, { "pulse", "lift", PU_LIFT },
    /* rowtear */
    { "rowtear", "amount", RT_AMOUNT }, { "rowtear", "duty", RT_DUTY },
    { "rowtear", "bursts", RT_BURSTS }, { "rowtear", "band", RT_BAND },
    /* rgbdots */
    { "rgbdots", "split", RD_SPLIT }, { "rgbdots", "pitch", RD_PITCH },
    { "rgbdots", "strength", RD_STRENGTH },
    /* scan */
    { "scan", "speed", SC_SPEED }, { "scan", "thickness", SC_THICKNESS },
    { "scan", "intensity", SC_INTENSITY }, { "scan", "mode", SC_MODE },
    { "scan", "width", SC_WIDTH },
    /* sparkle */
    { "sparkle", "pitch", SP_PITCH }, { "sparkle", "prob", SP_PROB },
    { "sparkle", "gain", SP_GAIN },
    /* matte */
    { "matte", "level", MA_LEVEL },
    /* dashes */
    { "dashes", "carry", DA_CARRY }, { "dashes", "cell_w", DA_CELL_W },
    { "dashes", "cell_h", DA_CELL_H }, { "dashes", "dash_h", DA_DASH_H },
    { "dashes", "wave_amp", DA_WAVE_AMP }, { "dashes", "wave_period", DA_WAVE_PERIOD },
    { "dashes", "wave_speed", DA_WAVE_SPEED },
};

/* Look up a stage and a setting name in look_param_table. p0 to
 * LOOK_NPARAMS-1 work for any stage; p28 and above, and a p followed
 * by anything that is not one or two digits, return -1, as does a
 * name that does not belong to the stage. */
static int look_param_pi(const char *stage, const char *key)
{
    if (key[0] == 'p' && key[1] >= '0' && key[1] <= '9') {
        int v = key[1] - '0';
        if (key[2] == '\0') return v < LOOK_NPARAMS ? v : -1;
        if (key[2] >= '0' && key[2] <= '9' && key[3] == '\0') {
            v = v * 10 + (key[2] - '0');
            return v < LOOK_NPARAMS ? v : -1;
        }
        return -1;
    }
    for (unsigned i = 0; i < sizeof look_param_table / sizeof look_param_table[0]; i++)
        if (strcmp(look_param_table[i].stage, stage) == 0 &&
            strcmp(look_param_table[i].name, key) == 0)
            return look_param_table[i].pi;
    return -1;
}

static double anim_hash1(unsigned h)
{
    h ^= h >> 16; h *= 0x7feb352du; h ^= h >> 15; h *= 0x846ca68bu; h ^= h >> 16;
    return (double)(h & 0xffffffu) / 16777216.0; /* 0..1 */
}

static double anim_wiggle(int frame, double fps, double freq, double amp,
                          unsigned seed)
{
    /* Value noise of frame index: hash lattice points, smoothstep interp. */
    double x = (double)frame / fps * freq;
    int x0 = (int)floor(x);
    double fx = x - (double)x0;
    double s = fx * fx * (3.0 - 2.0 * fx);
    double a = anim_hash1(seed + (unsigned)(x0 * 2654435761u));
    double b = anim_hash1(seed + (unsigned)((x0 + 1) * 2654435761u));
    return amp * (2.0 * (a + (b - a) * s) - 1.0);
}

static float anim_eval_keyframes(const look_anim_t *a, int frame, float base)
{
    if (a->nkeys == 0) return base;
    if (frame <= a->keys[0].frame) return a->keys[0].value;
    if (frame >= a->keys[a->nkeys - 1].frame) return a->keys[a->nkeys - 1].value;
    for (int i = 1; i < a->nkeys; i++) {
        if (frame <= a->keys[i].frame) {
            float t = (float)(frame - a->keys[i - 1].frame) /
                      (float)(a->keys[i].frame - a->keys[i - 1].frame);
            float e = t;
            if (a->keys[i].ease == ANIM_EASE_INOUT) e = t * t * (3.0f - 2.0f * t);
            else if (a->keys[i].ease == ANIM_EASE_HOLD) e = 0.0f;
            return a->keys[i - 1].value + (a->keys[i].value - a->keys[i - 1].value) * e;
        }
    }
    return base;
}

static void anim_parse_wiggle(look_anim_t *a, const char *s)
{
    /* "wiggle(freq,amp,seed)" */
    if (sscanf(s, "wiggle(%lf,%lf,%u)", &a->wiggle_freq, &a->wiggle_amp,
               &a->wiggle_seed) != 3)
        die("--look-anim: bad wiggle() expression");
    a->is_wiggle = 1;
}

static void look_anim_parse(look_anim_t *a, const char *spec)
{
    memset(a, 0, sizeof *a);
    a->occ = -1;
    const char *s = spec;
    if (strncmp(s, "posterize(", 10) == 0) {
        const char *close = s + 10;
        int depth = 1;
        while (*close && depth > 0) { if (*close == '(') depth++; else if (*close == ')') depth--; close++; }
        if (depth != 0) die("--look-anim: bad posterize()");
        close--;
        a->posterize_fps = (int)atof(s + 10);
        if (a->posterize_fps <= 0) die("--look-anim: posterize fps must be > 0");
        /* comma at depth 1 inside posterize(fps,expr)? */
        const char *comma = s + 10;
        int d = 1; const char *comma_at = NULL;
        while (*comma && d > 0) {
            if (*comma == '(') d++;
            else if (*comma == ')') d--;
            else if (*comma == ',' && d == 1) { comma_at = comma; break; }
            comma++;
        }
        if (comma_at) {
            if (strncmp(comma_at + 1, "wiggle(", 7) == 0) anim_parse_wiggle(a, comma_at + 1);
            else die("--look-anim: posterize() needs wiggle() or keyframes");
            return;
        }
        s = close + 1;
        if (*s == ':') s++;
        else if (*s == ',') { /* posterize(fps,expr) */
            if (strncmp(s + 1, "wiggle(", 7) == 0) anim_parse_wiggle(a, s + 1);
            else if (s[1] != '\0') die("--look-anim: posterize() needs wiggle() or keyframes");
            return;
        }
    }
    if (strncmp(s, "wiggle(", 7) == 0) { anim_parse_wiggle(a, s); return; }
    if (!strchr(s, ':') && !strchr(s, ',')) { /* plain constant */
        a->keys[0].frame = 0; a->keys[0].value = (float)atof(s);
        a->keys[0].ease = ANIM_EASE_INOUT; a->nkeys = 1; return;
    }
    /* keyframes: f:v[:ease],... */
    char *copy = strdup(s);
    if (!copy) die("out of memory");
    for (char *tok = strtok(copy, ","); tok && a->nkeys < 128; tok = strtok(NULL, ",")) {
        look_key_t *k = &a->keys[a->nkeys];
        k->frame = (int)atof(tok);
        char *colon = strchr(tok, ':');
        if (!colon) die("--look-anim: keyframe needs frame:value");
        *colon = '\0';
        k->value = (float)atof(colon + 1);
        char *ease = strchr(colon + 1, ':');
        k->ease = ANIM_EASE_INOUT;
        if (ease) {
            *ease = '\0';
            if (strcmp(ease + 1, "linear") == 0) k->ease = ANIM_EASE_LINEAR;
            else if (strcmp(ease + 1, "easeInOut") == 0) k->ease = ANIM_EASE_INOUT;
            else if (strcmp(ease + 1, "hold") == 0) k->ease = ANIM_EASE_HOLD;
            else die("--look-anim: unknown ease");
        }
        a->nkeys++;
    }
    free(copy);
    if (a->nkeys == 0) die("--look-anim: no keyframes");
}

static void look_apply_anims(look_stage_t *work, char names[][24], int n,
                             look_anim_t *anims, int nanim, int frame, double fps)
{
    for (int s = 0; s < nanim; s++) {
        int occ_seen = 0;
        for (int k = 0; k < n; k++) {
            if (strcmp(names[k], anims[s].stage) != 0) continue;
            if (anims[s].occ >= 0 && occ_seen != anims[s].occ) { occ_seen++; continue; }
            occ_seen++;
            int pi = look_param_pi(anims[s].stage, anims[s].key);
            if (pi < 0) {
                char buf[128];
                snprintf(buf, sizeof buf,
                         "--look-anim: unknown look parameter %s.%s",
                         anims[s].stage, anims[s].key);
                die(buf);
            }
            int f = frame;
            if (anims[s].posterize_fps > 0) {
                int hold = (int)(fps / (double)anims[s].posterize_fps + 0.5);
                if (hold < 1) hold = 1;
                f = (frame / hold) * hold;
            }
            float v;
            if (anims[s].is_wiggle)
                v = work[k].p[pi] + (float)anim_wiggle(f, fps, anims[s].wiggle_freq,
                                                       anims[s].wiggle_amp, anims[s].wiggle_seed);
            else
                v = anim_eval_keyframes(&anims[s], f, work[k].p[pi]);
            work[k].p[pi] = v;
        }
    }
}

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
    return -1;
}

static void look_set_stage(look_stage_t *stages, char names[][24], int *n,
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
        stages[*n].p[CC_KEY_LO] = 0.0f;  /* key_lo (0 with p13 = off) */
        stages[*n].p[CC_KEY_HI] = 0.0f;  /* key_hi */
        stages[*n].p[CC_RELIEF_R] = 0.0f;  /* relief_r px @720 (0 with p15 = off) */
        stages[*n].p[CC_RELIEF_AMP] = 0.0f;  /* relief_amp */
        stages[*n].p[CC_SWAY_DEG] = 0.0f;  /* sway_deg (0 with p17 = off) */
        stages[*n].p[CC_SWAY_PERIOD] = 0.0f;  /* sway_period s */
        stages[*n].p[CC_ROWS] = 0.0f;  /* rows ratio (0 = off; row pitch = p0 * p18) */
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
 * the contour ccball fields (p7-p11) are zeroed -- only the mono base
 * had them, and texture must come from relief/sway only. No new
 * stage, no split, no bands. Originals untouched. */
static void look_load_preset(const char *name, look_stage_t *stages,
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
 * contour ccball fields (p7-p11) are omitted/dropped, as in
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
 * (p7-p11) zeroed -- PFX-bluehologram-glitch's base falls through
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
    if (strcmp(name, "PFX-lines-fine") == 0) {
        /* User pick 2026-12-31: PFX-matrix-x, rows 3.6 px apart, full scene. */
        look_load_new_preset("PFX-matrix-x", stages, names, n);
        stages[2].p[CC_PITCH_PX] = 1.8f;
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

static void look_load_preset(const char *name, look_stage_t *stages,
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
static void look_load_preset_anims(const char *name, look_anim_t *anims, int *nanim)
{
    /* Step 6 hologram -x presets reuse their base preset's anims
     * exactly (mono-x's contour_amp anim is dropped with contour). */
    char lookup_name[64];
    const char *lookup = name;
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
        { "PFX-radialglitch", "radialblur", "p0", "posterize(6,wiggle(1.0,6,79))" },
        { "PFX-radialglitch-v2", "radialblur", "p0", "posterize(6,wiggle(1.2,12,81))" },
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
        look_anim_parse(an, K[i].spec);
        snprintf(an->stage, sizeof an->stage, "%s", K[i].stage);
        an->occ = -1;
        snprintf(an->key, sizeof an->key, "%s", K[i].key);
        (*nanim)++;
    }
}

/* Apply --look-set stage.key=value overrides. Step 0: the identity
 * stage has no parameters, so any override is an error. */
static void look_apply_sets(look_stage_t *stages, char names[][24], int n,
                            look_set_t *sets, int nsets)
{
    int key_lo_seen[32] = { 0 }; /* ccball p12 set via --look-set (named or p12) */
    int key_hi_seen[32] = { 0 }; /* ccball p13 set via --look-set (named or p13) */
    int relief_r_seen[32] = { 0 }; /* ccball p14 set via --look-set (named or p14) */
    int relief_amp_seen[32] = { 0 }; /* ccball p15 set via --look-set (named or p15) */
    int sway_deg_seen[32] = { 0 }; /* ccball p16 set via --look-set (named or p16) */
    int sway_period_seen[32] = { 0 }; /* ccball p17 set via --look-set (named or p17) */
    int rows_seen[32] = { 0 };      /* ccball p18 set via --look-set (named or p18) */
    int shimmer_seen[32] = { 0 };   /* ccball p19 set via --look-set (named or p19) */
    int matte_seen[32] = { 0 };     /* matte p0 set via --look-set (named or p0) */
    for (int s = 0; s < nsets; s++) {
        int found = 0;
        int occ_seen = 0;
        for (int k = 0; k < n; k++) {
            if (strcmp(names[k], sets[s].stage) != 0) continue;
            if (sets[s].occ >= 0 && occ_seen != sets[s].occ) { occ_seen++; continue; }
            occ_seen++;
            found = 1;
            const char *key = sets[s].key;
            /* Settings that take words, before the lookup and only
             * for their own stage. */
            if (strcmp(names[k], "ccball") == 0 && strcmp(key, "property") == 0) {
                stages[k].p[CC_PROPERTY] = strcmp(sets[s].val, "saturation") == 0 ? 1.0f
                               : strcmp(sets[s].val, "r") == 0 ? 2.0f
                               : strcmp(sets[s].val, "g") == 0 ? 3.0f
                               : strcmp(sets[s].val, "b") == 0 ? 4.0f : 0.0f;
                continue;
            }
            else if (strcmp(names[k], "ccball") == 0 && strcmp(key, "coloring") == 0) {
                stages[k].p[CC_COLORING] = strcmp(sets[s].val, "medium") == 0 ? 1.0f : 0.0f;
                continue;
            }
            else if (strcmp(names[k], "bands") == 0 && strcmp(key, "mode") == 0) {
                if (strcmp(sets[s].val, "add") == 0 || strcmp(sets[s].val, "0") == 0)
                    stages[k].p[BA_MODE] = 0.0f;
                else if (strcmp(sets[s].val, "multiply") == 0 || strcmp(sets[s].val, "1") == 0)
                    stages[k].p[BA_MODE] = 1.0f;
                else die("--look-set: bands.mode must be add, multiply, 0 or 1");
                continue;
            }
            else if (strcmp(names[k], "composite") == 0 && strcmp(key, "mode") == 0) {
                stages[k].p[CO_MODE] = strcmp(sets[s].val, "add") == 0 ? 1.0f : 0.0f;
                continue;
            }
            else if (strcmp(names[k], "diffuse") == 0 && strcmp(key, "palette") == 0 &&
                     strcmp(sets[s].val, "green") == 0) {
                stages[k].i[0] = 0x000000; stages[k].i[1] = 0x0E3A12;
                stages[k].i[2] = 0x2E9E4A; stages[k].i[3] = 0xB8FFC8;
                continue;
            }
            else if (strcmp(names[k], "curves") == 0 && strcmp(key, "blue_off") == 0) {
                stages[k].i[0] = (int)roundf(atof(sets[s].val) * 100.0f);
                continue;
            }
            if (key[0] == 'i' && key[1] >= '0' && key[1] <= '3' && key[2] == '\0') {
                stages[k].i[key[1] - '0'] = (int)atof(sets[s].val);
                continue;
            }
            int pi = look_param_pi(names[k], key);
            if (pi < 0) {
                char buf[128];
                snprintf(buf, sizeof buf,
                         "--look-set: unknown look parameter %s.%s",
                         sets[s].stage, sets[s].key);
                die(buf);
            }
            stages[k].p[pi] = (float)atof(sets[s].val);
            if (pi == CC_KEY_LO) key_lo_seen[k] = 1;
            if (pi == CC_KEY_HI) key_hi_seen[k] = 1;
            if (pi == CC_RELIEF_R) relief_r_seen[k] = 1;
            if (pi == CC_RELIEF_AMP) relief_amp_seen[k] = 1;
            if (pi == CC_SWAY_DEG) sway_deg_seen[k] = 1;
            if (pi == CC_SWAY_PERIOD) sway_period_seen[k] = 1;
            if (pi == CC_ROWS) rows_seen[k] = 1;
            if (pi == CC_SHIMMER) shimmer_seen[k] = 1;
            if (stages[k].stage == LOOK_STAGE_MATTE && pi == MA_LEVEL) matte_seen[k] = 1;
        }
        if (!found) die("--look-set: no such stage");
    }
    /* key is a pair: both values or neither (0,0 = off). Validate only
     * once all sets are applied, so lo-then-hi order does not matter. */
    for (int k = 0; k < n; k++) {
        if (stages[k].stage != LOOK_STAGE_CCBALL) continue;
        if (key_lo_seen[k] != key_hi_seen[k])
            die("--look-set: ccball key needs both key_lo and key_hi");
        float lo = stages[k].p[CC_KEY_LO], hi = stages[k].p[CC_KEY_HI];
        if (!(lo == 0.0f && hi == 0.0f) &&
            (lo < 0.0f || lo > 1.0f || hi < 0.0f || hi > 1.0f || lo >= hi))
            die("--look-set: ccball key_lo/key_hi must be in 0..1 with key_lo < key_hi");
        if (relief_r_seen[k] != relief_amp_seen[k])
            die("--look-set: ccball relief needs both relief_r and relief_amp");
        float rr = stages[k].p[CC_RELIEF_R], amp = stages[k].p[CC_RELIEF_AMP];
        if (!(rr == 0.0f && amp == 0.0f) && (rr <= 0.0f || amp <= 0.0f))
            die("--look-set: ccball relief_r and relief_amp must be > 0");
        if (rows_seen[k] && (!isfinite(stages[k].p[CC_ROWS]) || stages[k].p[CC_ROWS] <= 0.0f))
            die("--look-set: ccball rows must be a finite value > 0");
        if (shimmer_seen[k] && (!isfinite(stages[k].p[CC_SHIMMER]) || stages[k].p[CC_SHIMMER] < 0.0f || stages[k].p[CC_SHIMMER] > 1.0f))
            die("--look-set: ccball shimmer must be a finite value in 0..1");
        if (!isfinite(stages[k].p[CC_SIZE_MIN]) || stages[k].p[CC_SIZE_MIN] < 0.0f ||
            (stages[k].p[CC_SIZE_MAX] > 0.0f && stages[k].p[CC_SIZE_MIN] > stages[k].p[CC_SIZE_MAX]))
            die("--look-set: ccball size_min must be finite, >= 0, and <= size_max when size_max > 0");
        if (!isfinite(stages[k].p[CC_SIZE_MAX]) || stages[k].p[CC_SIZE_MAX] < 0.0f || stages[k].p[CC_SIZE_MAX] > 100.0f)
            die("--look-set: ccball size_max must be finite and in 0..100");
        if (!isfinite(stages[k].p[CC_SIZE_GAMMA]) || stages[k].p[CC_SIZE_GAMMA] <= 0.0f)
            die("--look-set: ccball size_gamma must be finite and > 0");
        if (!isfinite(stages[k].p[CC_INK_FLOOR]) || stages[k].p[CC_INK_FLOOR] < 0.0f || stages[k].p[CC_INK_FLOOR] > 1.0f)
            die("--look-set: ccball ink_floor must be finite and in 0..1");
        if (!isfinite(stages[k].p[CC_CELL_AVG]) || (stages[k].p[CC_CELL_AVG] != 0.0f && stages[k].p[CC_CELL_AVG] != 1.0f))
            die("--look-set: ccball cell_avg must be exactly 0 or 1");
        if (!isfinite(stages[k].p[CC_DETAIL]) || (stages[k].p[CC_DETAIL] != 0.0f && stages[k].p[CC_DETAIL] != 1.0f))
            die("--look-set: ccball detail must be exactly 0 or 1");
        if (!isfinite(stages[k].p[CC_FOLLOW]) || (stages[k].p[CC_FOLLOW] != 0.0f && stages[k].p[CC_FOLLOW] != 1.0f))
            die("--look-set: ccball follow must be exactly 0 or 1");
        if (!isfinite(stages[k].p[CC_BODY]) || stages[k].p[CC_BODY] < 0.0f || stages[k].p[CC_BODY] > 1.0f)
            die("--look-set: ccball body must be a finite value in 0..1");
        if (sway_deg_seen[k] != sway_period_seen[k])
            die("--look-set: ccball sway needs both sway_deg and sway_period");
        float sdeg = stages[k].p[CC_SWAY_DEG], sper = stages[k].p[CC_SWAY_PERIOD];
        if (sdeg == 0.0f && sper == 0.0f) continue;
        if (sdeg <= 0.0f || sper <= 0.0f)
            die("--look-set: ccball sway_deg and sway_period must be > 0");
    }
    for (int k = 0; k < n; k++) {
        if (stages[k].stage != LOOK_STAGE_MATTE) continue;
        if (matte_seen[k] && (!isfinite(stages[k].p[MA_LEVEL]) || stages[k].p[MA_LEVEL] < 0.0f || stages[k].p[MA_LEVEL] > 1.0f))
            die("--look-set: matte level must be a finite value in 0..1");
    }
    for (int k = 0; k < n; k++) {
        if (stages[k].stage != LOOK_STAGE_DASHES) continue;
        float carry = stages[k].p[DA_CARRY], cell_w = stages[k].p[DA_CELL_W], cell_h = stages[k].p[DA_CELL_H];
        float dash_h = stages[k].p[DA_DASH_H], wave_amp = stages[k].p[DA_WAVE_AMP];
        float wave_period = stages[k].p[DA_WAVE_PERIOD], wave_speed = stages[k].p[DA_WAVE_SPEED];
        if (!isfinite(carry) || carry < 0.0f || carry > 1.0f)
            die("--look-set: dashes carry must be a finite value in 0..1");
        if (!isfinite(cell_w) || cell_w < 1.0f || cell_w > 100.0f)
            die("--look-set: dashes cell_w must be a finite value in 1..100");
        if (!isfinite(cell_h) || cell_h < 1.0f || cell_h > 100.0f)
            die("--look-set: dashes cell_h must be a finite value in 1..100");
        if (!isfinite(dash_h) || dash_h < 1.0f || dash_h > cell_h)
            die("--look-set: dashes dash_h must be a finite value in 1..cell_h");
        if (!isfinite(wave_amp) || wave_amp < 0.0f || wave_amp > 100.0f)
            die("--look-set: dashes wave_amp must be a finite value in 0..100");
        if (!isfinite(wave_period) || wave_period < 1.0f || wave_period > 2000.0f)
            die("--look-set: dashes wave_period must be a finite value in 1..2000");
        if (!isfinite(wave_speed) || wave_speed < -20.0f || wave_speed > 20.0f)
            die("--look-set: dashes wave_speed must be a finite value in -20..20");
    }
}

/* --fps accepts plain numbers (24, 29.97) or fractions (30000/1001,
 * as ffprobe's r_frame_rate emits). */
static double parse_fps(const char *s)
{
    const char *slash = strchr(s, '/');
    if (slash != NULL) {
        double n = atof(s), d = atof(slash + 1);
        if (d > 0.0)
            return n / d;
    }
    return atof(s);
}


/* True when s can be the start of a positional number. */
static int next_is_num(const char *s)
{
    return s != 0 && s[0] != 0 &&
           (isdigit((unsigned char)s[0]) || s[0] == '+' ||
            (s[0] == '-' && isdigit((unsigned char)s[1])));
}

/* Read `need` (or more, up to `max_extra`) integer values that follow the
 * current flag at argv[ip]. Values may be stopped by the next "--flag" or
 * "-w/-h" token, which we leave in place for the main loop. Returns the
 * number of values actually read. On error prints to stderr. */
static int opt_ints(int argc, char **argv, int *ip, int need, int max_extra,
                    int *vals)
{
    int i = *ip + 1, k = 0;
    while (k < need) {
        if (i >= argc) return -1;
        vals[k] = atoi(argv[i]);
        i++; k++;
    }
    while (k < need + max_extra && i < argc && next_is_num(argv[i])) {
        vals[k] = atoi(argv[i]);
        i++; k++;
    }
    *ip = i;          /* first unconsumed token (next flag, or argc) */
    return k;
}


int main(int argc, char **argv)
{
    /* Metal only. cpu/dual are rejected before any work. */
    const char *backend = getenv("RETROFX_BACKEND");
    if (backend != NULL && (strcmp(backend, "cpu") == 0 ||
                            strcmp(backend, "dual") == 0))
        die("CPU backend removed");

    int w = 0, h = 0;
    double fps = 24.0;

    enum { FX_SCANLINES, FX_MASK, FX_BLEED, FX_LUMAR, FX_BARREL, FX_BLOOM,
           FX_VIGNETTE, FX_OVERSCAN, FX_RAINBOW, FX_WOW, FX_DOTGATE,
           FX_DOTPORTAL, FX_SPACENGRAVE, FX_GLITCH, FX_MAX };
    int order[FX_MAX];   /* effects in the order given on the command line */
    int nsteps = 0;

    /* Effect parameters — defaults are the adapter defaults in core values
     * (dial meaning: README.md *Effect parameters*); each --flag below
     * overwrites the fields it names. */
    float sl_intensity = 0.5f, sl_period = 3.0f, sl_offset = 0.0f;  /* scanlines: strength, rows per period, row offset */
    crt_mask_type_t mask_type = CRT_MASK_GRILLE;                    /* mask: grille|slot|triad */
    float mask_intensity = 0.5f, mask_pitch = 3.0f;                 /* mask: strength, pitch px */
    int   bleed_radius = 16;                                        /* chromablood: fringe radius px */
    float bleed_amount = 1.0f;                                      /* chromablood: strength */
    float lumar_amount = 1.0f, lumar_wavelength = 4.0f;             /* luma ring: strength, wavelength px */
    float barrel_amount = 0.15f, barrel_zoom = 0.0f;                /* barrel: curve strength, zoom (margin fill) */
    float bloom_amount = 1.0f, bloom_threshold = 0.10f;             /* bloom: strength, luma gate 0..1 */
    int   bloom_radius = 16;                                        /* bloom: glow radius px */
    float vignette_amount = 1.0f;                                   /* vignette: corner falloff strength */
    int   overscan_radius = 48, overscan_margin = 8;                /* overscan: corner radius px, bezel crop px */
    float rainbow_amount = 1.0f, rainbow_py = 48.0f, rainbow_pt = 16.0f; /* dot crawl: strength, rows/beat, frames/beat */
    int   wow_amplitude = 4, wow_period = 90;                       /* tapewow: drift px, frames/cycle (24 Hz clock) */
    int   gate_size = 24, gate_speed = 6, gate_gate = 10;           /* dot.gate: dot pitch px, wobble px, subject knee ×100 */
    int   p_size = 24, p_fill = 55, p_gate = 5, p_halftone = 70;    /* dot.portal: pitch px, radius % of step, gate ×100, tone tracking */
    int   p_relief = 50, p_level = 200, p_glow = 60, p_color = 360; /* dot.portal: relief % of step, brightness ×100, aura, hue (360 = white) */
    int   p_color2 = 360;                                           /* dot.portal: highlight hue (360 = white); default tracks `color` = flat */
    int   p_crisp = 0;                                              /* dot.portal: silhouette sharpening % (0 = off) */
    int   p_shape = 0;                                              /* dot.portal: mark shape 0 round, 1 dash, 2 ring, 3 cross */
    int   p_layout = 0;                                             /* dot.portal: 0 grid, 1 stipple (blue-noise) */
    int   p_depth = 0;                                              /* dot.portal: second under-layer 0..100 (0 = off) */
    int   p_split = 0;                                              /* dot.portal: anaglyph layer offset px (>= 0) */
    int   p_aspect = 0;                                             /* dot.portal: dash/cross arm length % of radius (0 = 300) */
    int   s_size = 5, s_fill = 45, s_halftone = 60, s_line = 75;    /* spacengrave: pitch px, stroke % of pitch, ink shading, baseline solidity */
    int   s_level = 100, s_grain = 65, s_color = 360, s_dim = 100, s_gate = 30; /* brightness ×100, dash break-up, hue, photo dimming, gate ×100 */
    int   s_texture = 0;                                  /* spacengrave: second dash layer baseline coverage % (0 = off) */
    int   s_density = 0;                                  /* spacengrave: level-set lines denser in shadows % (needs contour > 0) */
    int   s_contour = 0;                                  /* spacengrave: stroke axis tilt toward local contours % (0 = off = vertical) */
    int   vg_amount = 30, vg_rgb = 4, vg_noise = 8, vg_bands = 45;  /* glitch: burst frequency, RGB split, static, slice tears */
    int   vg_blocks = 0, vg_scan = 0, vg_quant = 0, vg_vtear = 28, vg_seed = 3; /* glitch: tiles, scan jitter, posterize, v-sync tear, seed */
    int   vapor_slow = 0, vapor_decay = 85, vapor_faint = 20, vapor_streak = 0;  /* vapor: repeat 1+ (0 = off), trail persistence 0-100, ghost strength 0-100, x-axis streak per-px decay 0-100 (0 = haze) */
    int   vapor_dir = 0;               /* vapor: tail direction 0 = both, 1 = right-only, 2 = left-only */
    int   swarm_on = 0;                /* --swarm: persistent particles (stream stage, after effects) */
    int   swarm_pitch = 12, swarm_life = 40, swarm_drift = 0, swarm_birth = 25;
    int   swarm_shape = 0, swarm_cap = 3000; /* --swarm: pitch px, life frames, drift %, birth %, mark shape, max live */
    int   look_on = 0;                              /* --look: Metal-only look stack (stream stage) */
    int   subject_seen = 0, subject = MATTE_PERSON; /* --subject person|any */
    look_stage_t look_stages[32];
    char  look_names[32][24];
    int   look_n = 0;
    look_set_t look_sets[32];
    int   look_nsets = 0;
    look_anim_t look_anims[32];
    int   look_nanim = 0;

    int i = 1;
    while (i < argc) {
        const char *a = argv[i];
        if (strcmp(a, "-w") == 0) {
            if (i + 1 >= argc) die("-w needs a value");
            w = atoi(argv[i + 1]);
            i += 2;
        } else if (strcmp(a, "-h") == 0) {
            if (i + 1 >= argc) die("-h needs a value");
            h = atoi(argv[i + 1]);
            i += 2;
        } else if (strcmp(a, "--fps") == 0) {
            if (i + 1 >= argc) die("--fps needs a value");
            fps = parse_fps(argv[i + 1]);
            if (fps < 1.0) die("--fps must be >= 1");
            i += 2;
        } else if (strcmp(a, "--scanlines") == 0) {
            if ((argc - i) < 4) die("--scanlines needs 3 args");
            sl_intensity = (float)atof(argv[i+1]);
            sl_period    = (float)atoi(argv[i+2]);
            sl_offset    = (float)atoi(argv[i+3]);
            order[nsteps++] = FX_SCANLINES;
            i += 4;
        } else if (strcmp(a, "--mask") == 0) {
            if ((argc - i) < 4) die("--mask needs 3 args");
            if (strcmp(argv[i+1], "grille") == 0)      mask_type = CRT_MASK_GRILLE;
            else if (strcmp(argv[i+1], "slot") == 0)   mask_type = CRT_MASK_SLOT;
            else if (strcmp(argv[i+1], "triad") == 0)  mask_type = CRT_MASK_TRIAD;
            else die("unknown mask type");
            mask_intensity = (float)atof(argv[i+2]);
            mask_pitch     = (float)atoi(argv[i+3]);
            order[nsteps++] = FX_MASK;
            i += 4;
        } else if (strcmp(a, "--bleed") == 0) {
            int v[2] = {0, 0};
            int n = opt_ints(argc, argv, &i, 1, 1, v);
            if (n < 0) die("--bleed needs 1 arg");
            bleed_radius = v[0];
            if (n > 1) bleed_amount = (float)v[1];
            order[nsteps++] = FX_BLEED;
        } else if (strcmp(a, "--lumar") == 0) {
            if ((argc - i) < 3) die("--lumar needs 2 args");
            lumar_amount = (float)atof(argv[i+1]);
            lumar_wavelength = (float)atoi(argv[i+2]);
            order[nsteps++] = FX_LUMAR;
            i += 3;
        } else if (strcmp(a, "--barrel") == 0) {
            if ((argc - i) < 2) die("--barrel needs 1 arg");
            barrel_amount = (float)atof(argv[i+1]);
            if (i + 2 < argc) barrel_zoom = (float)atof(argv[i+2]);
            order[nsteps++] = FX_BARREL;
            i += (i + 2 < argc) ? 3 : 2;
        } else if (strcmp(a, "--bloom") == 0) {
            if ((argc - i) < 2) die("--bloom needs 1 arg");
            bloom_amount = (float)atof(argv[i+1]);
            if (i + 2 < argc) {
                bloom_threshold = (float)atof(argv[i+2]);
                if (i + 3 < argc) bloom_radius = atoi(argv[i+3]);
                i += 4;
            } else {
                i += 2;
            }
            order[nsteps++] = FX_BLOOM;
        } else if (strcmp(a, "--vignette") == 0) {
            if ((argc - i) < 2) die("--vignette needs 1 arg");
            vignette_amount = (float)atof(argv[i+1]);
            order[nsteps++] = FX_VIGNETTE;
            i += 2;
        } else if (strcmp(a, "--overscan") == 0) {
            int v[2] = {0, 0};
            int n = opt_ints(argc, argv, &i, 1, 1, v);
            if (n < 0) die("--overscan needs 1 arg");
            overscan_radius = v[0];
            if (n > 1) overscan_margin = v[1];
            order[nsteps++] = FX_OVERSCAN;
        } else if (strcmp(a, "--rainbow") == 0) {
            if ((argc - i) < 4) die("--rainbow needs 3 args");
            rainbow_amount = (float)atof(argv[i+1]);
            rainbow_py     = (float)atoi(argv[i+2]);
            rainbow_pt     = (float)atoi(argv[i+3]);
            order[nsteps++] = FX_RAINBOW;
            i += 4;
        } else if (strcmp(a, "--wow") == 0) {
            int v[2] = {0, 0};
            int n = opt_ints(argc, argv, &i, 1, 1, v);
            if (n < 0) die("--wow needs 1 arg");
            wow_amplitude = v[0];
            if (n > 1) wow_period = v[1];
            order[nsteps++] = FX_WOW;
        } else if (strcmp(a, "--dotgate") == 0) {
            int v[3] = {0, 0, 0};
            int n = opt_ints(argc, argv, &i, 1, 2, v);
            if (n < 0) die("--dotgate needs 1 arg");
            gate_size = v[0];
            if (n > 1) gate_speed = v[1];
            if (n > 2) gate_gate = v[2];
            order[nsteps++] = FX_DOTGATE;
        } else if (strcmp(a, "--dotportal") == 0) {
            int v[15] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
            int n = opt_ints(argc, argv, &i, 1, 14, v);
            if (n < 0) die("--dotportal needs 1 arg");
            p_size     = v[0];
            if (n > 1) p_fill     = v[1];
            if (n > 2) p_gate     = v[2];
            if (n > 3) p_halftone = v[3];
            if (n > 4) p_relief   = v[4];
            if (n > 5) p_level    = v[5];
            if (n > 6) p_glow     = v[6];
            if (n > 7) p_color    = v[7];
            if (n > 8) p_color2   = v[8];
            if (n > 9) p_crisp    = v[9];
            else       p_color2  = p_color; /* ungiven: same hue = flat, byte-identical */
            if (n > 10) p_shape   = v[10];
            if (n > 11) p_aspect  = v[11];
            if (n > 12) p_layout  = v[12];
            if (n > 13) p_depth   = v[13];
            if (n > 14) p_split   = v[14];
            order[nsteps++] = FX_DOTPORTAL;
        } else if (strcmp(a, "--spacengrave") == 0) {
            int v[12] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
            int n = opt_ints(argc, argv, &i, 1, 11, v);
            if (n < 0) die("--spacengrave needs 1 arg");
            s_size     = v[0];
            if (n > 1) s_fill     = v[1];
            if (n > 2) s_halftone = v[2];
            if (n > 3) s_line     = v[3];
            if (n > 4) s_level    = v[4];
            if (n > 5) s_grain    = v[5];
            if (n > 6) s_color    = v[6];
            if (n > 7) s_dim      = v[7];
            if (n > 8) s_gate     = v[8];
            if (n > 9) s_texture  = v[9];
            if (n > 10) s_contour = v[10];
            if (n > 11) s_density = v[11];
            order[nsteps++] = FX_SPACENGRAVE;
        } else if (strcmp(a, "--glitch") == 0) {
            int v[9] = {0, 0, 0, 0, 0, 0, 0, 0, 0};
            int n = opt_ints(argc, argv, &i, 1, 8, v);
            if (n < 0) die("--glitch needs 1 arg");
            vg_amount = v[0];
            if (n > 1) vg_rgb    = v[1];
            if (n > 2) vg_noise  = v[2];
            if (n > 3) vg_bands  = v[3];
            if (n > 4) vg_blocks = v[4];
            if (n > 5) vg_scan   = v[5];
            if (n > 6) vg_quant  = v[6];
            if (n > 7) vg_vtear  = v[7];
            if (n > 8) vg_seed   = v[8];
            order[nsteps++] = FX_GLITCH;
        } else if (strcmp(a, "--vapor") == 0) {
            int v[5] = {0, 0, 0, 0, 0};
            int n = opt_ints(argc, argv, &i, 1, 4, v);
            if (n < 0) die("--vapor needs 1 arg");
            vapor_slow = v[0];
            if (vapor_slow < 1) die("--vapor slow must be >= 1");
            if (n > 1) vapor_decay = v[1];
            if (n > 2) vapor_faint = v[2];
            if (n > 3) vapor_streak = v[3];
            if (n > 4) vapor_dir = v[4];
            if (vapor_dir < 0 || vapor_dir > 2) die("--vapor dir must be 0, 1 or 2");
        } else if (strcmp(a, "--swarm") == 0) {
            int v[6] = {0, 0, 0, 0, 0, 0};
            int n = opt_ints(argc, argv, &i, 5, 1, v);
            if (n < 0) die("--swarm needs 5 args");
            swarm_pitch = v[0]; swarm_life = v[1]; swarm_drift = v[2];
            swarm_birth = v[3]; swarm_shape = v[4];
            if (n > 5) swarm_cap = v[5];
            if (swarm_pitch < 4) die("--swarm pitch must be >= 4");
            if (swarm_shape < 0 || swarm_shape > 3) die("--swarm shape must be 0..3");
            swarm_on = 1;
        } else if (strcmp(a, "--subject") == 0) {
            if (i + 1 >= argc) die("--subject needs a value");
            if (strcmp(argv[i + 1], "person") == 0) subject = MATTE_PERSON;
            else if (strcmp(argv[i + 1], "any") == 0) subject = MATTE_ANY;
            else die("--subject: must be person or any");
            subject_seen = 1;
            i += 2;
        } else if (strcmp(a, "--look") == 0) {
            if (i + 1 >= argc) die("--look needs a preset");
            look_load_preset(argv[i + 1], look_stages, look_names, &look_n);
            if (strncmp(argv[i + 1], "PFX-", 4) == 0)
                look_load_preset_anims(argv[i + 1], look_anims, &look_nanim);
            look_on = 1;
            i += 2;
        } else if (strcmp(a, "--look-stack") == 0) {
            if (i + 1 >= argc) die("--look-stack needs a stage list");
            look_n = 0;
            if (argv[i + 1][0] != '\0') {
                char *copy = strdup(argv[i + 1]);
                if (!copy) die("out of memory");
                for (char *tok = strtok(copy, ","); tok; tok = strtok(NULL, ","))
                    look_set_stage(look_stages, look_names, &look_n, tok);
                free(copy);
            }
            look_on = 1;
            i += 2;
        } else if (strcmp(a, "--look-set") == 0) {
            if (i + 1 >= argc || argv[i + 1][0] == '-' || !strchr(argv[i + 1], '='))
                die("--look-set needs stage.key=value");
            i++;
            while (i < argc && argv[i][0] != '-' && strchr(argv[i], '=')) {
                char *eq = strchr(argv[i], '=');
                char *dot = strchr(argv[i], '.');
                char *hash = strchr(argv[i], '#');
                if (!dot || dot > eq || eq == argv[i] || eq == dot + 1 ||
                    (hash && (hash > dot || hash == argv[i])))
                    die("--look-set: bad stage.key=value");
                if (look_nsets >= 32) die("--look-set: too many overrides");
                snprintf(look_sets[look_nsets].stage, sizeof look_sets[look_nsets].stage,
                         "%.*s", (int)((hash && hash < dot ? hash : dot) - argv[i]), argv[i]);
                look_sets[look_nsets].occ = hash && hash < dot ? atoi(hash + 1) - 1 : -1;
                if (look_sets[look_nsets].occ < -1)
                    die("--look-set: bad stage occurrence");
                snprintf(look_sets[look_nsets].key, sizeof look_sets[look_nsets].key,
                         "%.*s", (int)(eq - dot - 1), dot + 1);
                snprintf(look_sets[look_nsets].val, sizeof look_sets[look_nsets].val,
                         "%s", eq + 1);
                look_nsets++;
                i++;
            }
        } else if (strcmp(a, "--look-anim") == 0) {
            i++;
            while (i < argc && argv[i][0] != '-' && strchr(argv[i], '=')) {
                char *eq = strchr(argv[i], '=');
                char *dot = strchr(argv[i], '.');
                char *hash = strchr(argv[i], '#');
                if (!dot || dot > eq || eq == argv[i] || eq == dot + 1 ||
                    (hash && (hash > dot || hash == argv[i])))
                    die("--look-anim: bad stage.key=spec");
                if (look_nanim >= 32) die("--look-anim: too many animations");
                look_anim_t *an = &look_anims[look_nanim];
                look_anim_parse(an, eq + 1); /* memsets; assign identity after */
                snprintf(an->stage, sizeof an->stage,
                         "%.*s", (int)((hash && hash < dot ? hash : dot) - argv[i]), argv[i]);
                an->occ = hash && hash < dot ? atoi(hash + 1) - 1 : -1;
                if (an->occ < -1) die("--look-anim: bad stage occurrence");
                snprintf(an->key, sizeof an->key,
                         "%.*s", (int)(eq - dot - 1), dot + 1);
                look_nanim++;
                i++;
            }
        } else {
            die("unknown option");
        }
    }

    if (w <= 0 || h <= 0) {
        fprintf(stderr,
            "usage: %s -w <width> -h <height> [--fps 24] [options]\n"
            "  effects (applied in the order given): --scanlines --mask\n"
            "  --bleed --lumar --barrel --bloom --vignette --overscan\n"
            "  --rainbow --wow --dotgate --dotportal --spacengrave --glitch\n"
            "  --vapor (slow motion + fading trail; use last)\n"
            "  --swarm <pitch> <life> <drift> <birth> <shape> [cap]\n"
            "  --look <preset> | --look-stack <a,b,...> [--look-set stage.key=value ...]\n"
            "  [--subject person|any] (cutout subject, default person)\n"
            "  [--look-anim stage.key=frame:value[:ease],... | wiggle(freq,amp,seed) | posterize(fps,expr)] (Metal only)\n"
            "  reads raw RGB24 frames from stdin, writes to stdout",
            argv[0]);
        return 1;
    }

    if (subject_seen && !look_on)
        die("--subject: needs --look or --look-stack");
    if (subject_seen)
        matte_set_subject(subject);
    /* One frame of RGB24 — w*h*3 bytes in, w*h*3 bytes out, per iteration. */
    size_t nbytes = (size_t)w * (size_t)h * 3;
    if (look_nsets > 0)
        look_apply_sets(look_stages, look_names, look_n, look_sets, look_nsets);
    uint8_t *px = malloc(nbytes);
    if (!px)
        die("out of memory");

    /* --vapor output scratch (GPU-resident trail/prev live in
     * fx_vapor_t). Allocated only when the mode is on, so without the
     * flag the frame loop is untouched (byte-identical passthrough). */
    uint8_t *vapor_out = NULL;
    fx_vapor_t *vapor_metal = NULL;
    if (vapor_slow > 0) {
        vapor_out = malloc(nbytes);
        if (vapor_out == NULL)
            die("out of memory");
        vapor_metal = fx_vapor_new(w, h);
        if (vapor_metal == NULL)
            die("vapor: Metal unavailable");
    }

    /* --swarm state: persistent particles, a stream stage like vapor.
     * Created only when the flag is present, so without it the frame
     * loop is untouched (byte-identical). Bad params die here, before
     * any frame is read. */
    fx_swarm_t *swarm_metal = NULL;
    int swarm_debug = 0;
    if (swarm_on) {
        swarm_params_t sp = {
            .pitch = swarm_pitch, .life = swarm_life, .drift = swarm_drift,
            .birth = swarm_birth, .cap = swarm_cap,
        };
        const char *dbg = getenv("SWARM_DEBUG");
        swarm_debug = (dbg != NULL && strcmp(dbg, "1") == 0);
        swarm_metal = fx_swarm_new(w, h, &sp);
        if (swarm_metal == NULL)
            die("--swarm: Metal unavailable");
    }

    /* Raw pipes from ffmpeg are throughput-sensitive: 1 MiB stdio buffers
     * keep the process from stalling the pipe on every syscall. */
    static char ibuf[1 << 20], obuf[1 << 20];
    setvbuf(stdin, ibuf, _IOFBF, sizeof ibuf);
    setvbuf(stdout, obuf, _IOFBF, sizeof obuf);

    /* Frame loop: read one raw frame, run it through the effect chain in
     * CLI order (switch below), write it out. Frame index drives the time
     * effects; a short read at EOF ends the stream. */
    for (int frame = 0; ; frame++) {
        if (fread(px, 1, nbytes, stdin) != nbytes) {
            if (feof(stdin))
                break;               /* clean EOF */
            die("short frame on stdin");
        }

        for (int s = 0; s < nsteps; s++) {
            int fx = order[s];
            /* Adapter clock classes: the 24 fps group ticks at 24 Hz,
             * legacy effects on whole seconds (frei0r-adapter/retrofx.c).
             * Double truncation mirrors the adapter's (int)time and
             * (int)(time*24) exactly for any fps. */
            double tsec = (double)frame / fps;
            int tf = (fx == FX_WOW || fx == FX_DOTGATE || fx == FX_GLITCH)
                     ? (int)(tsec * 24.0)
                     : (int)tsec;

            switch (fx) {
            case FX_SCANLINES: {
                crt_scanlines_params_t p = {
                    .intensity = sl_intensity,
                    .period    = (int)sl_period,
                    .offset    = (int)sl_offset,
                };
                if (fx_crt_scanlines(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal kernel unavailable/failed");
            } break;
            case FX_MASK: {
                crt_shadow_mask_params_t p = {
                    .type      = mask_type,
                    .intensity = mask_intensity,
                    .pitch     = (int)mask_pitch,
                };
                if (fx_crt_shadow_mask(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal kernel unavailable/failed");
            } break;
            case FX_BLEED: {
                vhs_chroma_bleed_params_t p = {
                    .radius = bleed_radius,
                    .amount = bleed_amount,
                };
                if (fx_vhs_chroma_bleed(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal kernel unavailable/failed");
            } break;
            case FX_LUMAR: {
                vhs_luma_ring_params_t p = {
                    .amount     = lumar_amount,
                    .wavelength = (int)lumar_wavelength,
                };
                if (fx_vhs_luma_ring(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal kernel unavailable/failed");
            } break;
            case FX_BARREL: {
                crt_barrel_params_t p = {
                    .amount = barrel_amount,
                    .zoom   = barrel_zoom,
                };
                if (fx_crt_barrel(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal kernel unavailable/failed");
            } break;
            case FX_BLOOM: {
                crt_bloom_params_t p = {
                    .amount    = bloom_amount,
                    .threshold = bloom_threshold,
                    .radius    = bloom_radius,
                };
                if (fx_crt_bloom(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal kernel unavailable/failed");
            } break;
            case FX_VIGNETTE: {
                crt_vignette_params_t p = {
                    .amount = vignette_amount,
                };
                if (fx_crt_vignette(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal kernel unavailable/failed");
            } break;
            case FX_OVERSCAN: {
                crt_overscan_params_t p = {
                    .radius = overscan_radius,
                    .margin = overscan_margin,
                };
                if (fx_crt_overscan(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal kernel unavailable/failed");
            } break;
            case FX_RAINBOW: {
                vhs_rainbow_params_t p = {
                    .amount   = rainbow_amount,
                    .period_y = (int)rainbow_py,
                    .period_t = (int)rainbow_pt,
                };
                if (fx_vhs_rainbow_phase(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal kernel unavailable/failed");
            } break;
            case FX_WOW: {
                vhs_tape_wow_params_t p = {
                    .amplitude = wow_amplitude,
                    .period    = wow_period,
                };
                if (fx_vhs_tape_wow(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal kernel unavailable/failed");
            } break;
            case FX_DOTGATE: {
                dotgate_params_t p = {
                    .size  = gate_size,
                    .speed = gate_speed,
                    .gate  = gate_gate,
                };
                if (metal_fx_init() != 0 || metal_dotgate(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal unavailable/failed");
            } break;
            case FX_DOTPORTAL: {
                dotportal_params_t p = {
                    .size     = p_size,
                    .fill     = p_fill,
                    .gate     = p_gate,
                    .halftone = p_halftone,
                    .relief   = p_relief,
                    .level    = p_level,
                    .color    = p_color,
                    .color2   = p_color2,
                    .crisp    = p_crisp,
                    .glow     = p_glow,
                    .shape    = p_shape,
                    .aspect   = p_aspect,
                    .layout   = p_layout,
                    .depth    = p_depth,
                    .split    = p_split,
                };
                if (metal_fx_init() != 0 || metal_dotportal(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal unavailable/failed");
            } break;
            case FX_SPACENGRAVE: {
                dot_spacengrave_params_t p = {
                    .size     = s_size,
                    .fill     = s_fill,
                    .halftone = s_halftone,
                    .line     = s_line,
                    .level    = s_level,
                    .grain    = s_grain,
                    .color    = s_color,
                    .dim      = s_dim,
                    .gate     = s_gate,
                    .texture  = s_texture,
                    .contour  = s_contour,
                    .density  = s_density,
                };
                if (metal_fx_init() != 0 || metal_spacengrave(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal unavailable/failed");
            } break;
            case FX_GLITCH: {
                vid_glitch_params_t p = {
                    .amount = vg_amount,
                    .rgb    = vg_rgb,
                    .noise  = vg_noise,
                    .bands  = vg_bands,
                    .blocks = vg_blocks,
                    .scan   = vg_scan,
                    .quant  = vg_quant,
                    .vtear  = vg_vtear,
                    .seed   = vg_seed,
                };
                if (metal_fx_init() != 0 || metal_vid_glitch(px, w, h, w * 3, &p, tf) != 0)
                    die("Metal unavailable/failed");
            } break;
            default:
                die("internal: bad effect id");
            }
        }

        if (look_on) {
            /* --look: Metal-only stack stage (after the effects). Metal
             * unavailability is an error, never a CPU fallback. */
            if (metal_fx_init() != 0)
                die("--look: Metal unavailable");
            if (look_nanim > 0) {
                look_stage_t work[32];
                memcpy(work, look_stages, sizeof look_stages);
                look_apply_anims(work, look_names, look_n, look_anims, look_nanim, frame, fps);
                if (metal_look(px, w, h, w * 3, work, look_n, frame) != 0)
                    die("--look: render failed");
            } else if (metal_look(px, w, h, w * 3, look_stages, look_n, frame) != 0)
                die("--look: render failed");
        }

        if (swarm_on) {
            if (fx_swarm_step(swarm_metal, px, w * 3, px, swarm_shape) != 0)
                die("swarm: Metal failed");
            int np = 0;
            const fx_swarm_particle_t *parts = fx_swarm_particles(swarm_metal, &np);
            int alive = 0;
            float mvx = 0.0f, mvy = 0.0f;
            for (int k = 0; k < np; k++) {
                if (!parts[k].alive) continue;
                alive++; mvx += parts[k].vx; mvy += parts[k].vy;
            }
            if (swarm_debug) {
                if (alive > 0) { mvx /= (float)alive; mvy /= (float)alive; }
                fprintf(stderr, "swarm f=%d alive=%d vx=%.2f vy=%.2f\n",
                        frame, alive, (double)mvx, (double)mvy);
            }
        }

        if (vapor_slow > 0) {
            /* --vapor (use last): write the frame `slow` times, each
             * one composited with the decaying trail; the trail ticks
             * per OUTPUT frame, so the ghost fades smoothly across
             * the duplicated frames. */
            for (int k = 0; k < vapor_slow; k++) {
                if (fx_vapor_copy(vapor_metal, px, vapor_out, vapor_decay,
                                  vapor_faint, vapor_streak, vapor_dir) != 0)
                    die("vapor: Metal failed");
                if (fwrite(vapor_out, 1, nbytes, stdout) != nbytes)
                    die("short write on stdout");
            }
        } else {
            if (fwrite(px, 1, nbytes, stdout) != nbytes)
                die("short write on stdout");
        }
    }

    fflush(stdout);
    fx_vapor_free(vapor_metal);
    fx_swarm_free(swarm_metal);
    fx_crt_shutdown();
    fx_vhs_shutdown();
    fx_stream_shutdown();
    metal_fx_shutdown();
    free(px);
    free(vapor_out);
    return 0;
}
