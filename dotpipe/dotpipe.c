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
#include "look_presets.h"
#include "matte.h"
#include "swarm.h"

void die(const char *msg)
{
    fprintf(stderr, "dotpipe: %s\n", msg);
    exit(1);
}

typedef struct { char stage[24]; char key[24]; char val[32]; int occ; } look_set_t;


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
    /* behind */
    { "behind", "gain", BH_GAIN }, { "behind", "level", BH_LEVEL },
    { "behind", "halo", BH_HALO }, { "behind", "halo_r", BH_HALO_R },
    { "behind", "inside", BH_INSIDE }, { "behind", "mask_lo", BH_MASK_LO },
    { "behind", "mask_hi", BH_MASK_HI },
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

void look_anim_parse(look_anim_t *a, const char *spec)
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



/* Apply --look-set stage.key=value overrides. Step 0: the identity
 * stage has no parameters, so any override is an error. */
static void look_apply_sets(look_stage_t *stages, char names[][24], int n,
                            look_set_t *sets, int nsets)
{
    int key_lo_seen[32] = { 0 }; /* ccball key_lo set via --look-set */
    int key_hi_seen[32] = { 0 }; /* ccball key_hi set via --look-set */
    int relief_r_seen[32] = { 0 }; /* ccball relief_r set via --look-set */
    int relief_amp_seen[32] = { 0 }; /* ccball relief_amp set via --look-set */
    int sway_deg_seen[32] = { 0 }; /* ccball sway_deg set via --look-set */
    int sway_period_seen[32] = { 0 }; /* ccball sway_period set via --look-set */
    int rows_seen[32] = { 0 };      /* ccball rows set via --look-set */
    int shimmer_seen[32] = { 0 };   /* ccball shimmer set via --look-set */
    int matte_seen[32] = { 0 };     /* matte level set via --look-set */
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
    for (int k = 0; k < n; k++) {
        if (stages[k].stage != LOOK_STAGE_BEHIND) continue;
        if (!isfinite(stages[k].p[BH_GAIN]) || stages[k].p[BH_GAIN] < 0.0f || stages[k].p[BH_GAIN] > 4.0f)
            die("--look-set: behind gain must be a finite value in 0..4");
        if (!isfinite(stages[k].p[BH_LEVEL]) || stages[k].p[BH_LEVEL] < 0.0f || stages[k].p[BH_LEVEL] > 2.0f)
            die("--look-set: behind level must be a finite value in 0..2");
        if (!isfinite(stages[k].p[BH_HALO]) || stages[k].p[BH_HALO] < 0.0f || stages[k].p[BH_HALO] > 4.0f)
            die("--look-set: behind halo must be a finite value in 0..4");
        if (!isfinite(stages[k].p[BH_HALO_R]) || stages[k].p[BH_HALO_R] < 0.0f || stages[k].p[BH_HALO_R] > 200.0f)
            die("--look-set: behind halo_r must be a finite value in 0..200");
        if (!isfinite(stages[k].p[BH_INSIDE]) || stages[k].p[BH_INSIDE] < 0.0f || stages[k].p[BH_INSIDE] > 1.0f)
            die("--look-set: behind inside must be a finite value in 0..1");
        if (!isfinite(stages[k].p[BH_MASK_LO]) || stages[k].p[BH_MASK_LO] < 0.0f || stages[k].p[BH_MASK_LO] > 1.0f)
            die("--look-set: behind mask_lo must be a finite value in 0..1");
        if (!isfinite(stages[k].p[BH_MASK_HI]) || stages[k].p[BH_MASK_HI] < 0.0f || stages[k].p[BH_MASK_HI] > 1.0f)
            die("--look-set: behind mask_hi must be a finite value in 0..1");
        if (stages[k].p[BH_MASK_LO] >= stages[k].p[BH_MASK_HI])
            die("--look-set: behind mask_lo must be below behind mask_hi");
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
    double look_glow = 1.0; int look_glow_seen = 0; /* --look-glow: multiplier for all glow intensities */
    int   subject_seen = 0, subject = MATTE_PERSON; /* --subject person|any */
    look_stage_t look_stages[32];
    char  look_names[32][24];
    int   look_n = 0;
    look_set_t look_sets[32];
    int   look_nsets = 0;
    look_anim_t look_anims[32];
    int   look_nanim = 0;
    int   look_bg_on = 0;                             /* --look preset with a behind stage */
    look_stage_t look_bg_stages[32];                  /* background preset for behind */
    char  look_bg_names[32][24];
    int   look_bg_n = 0;
    look_anim_t look_bg_anims[32];
    int   look_bg_nanim = 0;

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
        } else if (strcmp(a, "--look-glow") == 0) {
            if (i + 1 >= argc) die("--look-glow: needs a value");
            const char *v = argv[i + 1];
            char *end = NULL;
            double x;
            if (v[0] == '\0' || isspace((unsigned char)v[0]) ||
                isspace((unsigned char)v[strlen(v) - 1]))
                die("--look-glow: invalid value");
            x = strtod(v, &end);
            if (end == v || *end != '\0' || !isfinite(x) || x < 0.0 || x > 4.0)
                die("--look-glow: value must be a finite number in 0..4");
            look_glow = x;
            look_glow_seen = 1;
            i += 2;
        } else if (strcmp(a, "--look") == 0) {
            if (i + 1 >= argc) die("--look needs a preset");
            look_load_preset(argv[i + 1], look_stages, look_names, &look_n);
            if (strncmp(argv[i + 1], "PFX-", 4) == 0)
                look_load_preset_anims(argv[i + 1], look_anims, &look_nanim);
            const char *bg = look_behind_preset(argv[i + 1]);
            if (bg != NULL) {
                look_load_preset(bg, look_bg_stages, look_bg_names, &look_bg_n);
                if (strncmp(bg, "PFX-", 4) == 0)
                    look_load_preset_anims(bg, look_bg_anims, &look_bg_nanim);
                look_bg_on = 1;
            }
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

    if (look_glow_seen && !look_on)
        die("--look-glow: needs --look or --look-stack");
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
            "  [--look-glow 0..4] (strength of all glow layers, default 1)\n"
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
    if (look_glow_seen) {
        for (int k = 0; k < look_n; k++)
            if (look_stages[k].stage == LOOK_STAGE_GLOW)
                look_stages[k].p[GL_INTENSITY] *= (float)look_glow;
        if (look_bg_on)
            for (int k = 0; k < look_bg_n; k++)
                if (look_bg_stages[k].stage == LOOK_STAGE_GLOW)
                    look_bg_stages[k].p[GL_INTENSITY] *= (float)look_glow;
    }
    uint8_t *px = malloc(nbytes);
    if (!px)
        die("out of memory");
    uint8_t *px_bg = NULL;
    if (look_bg_on) {
        px_bg = malloc(nbytes);
        if (!px_bg)
            die("out of memory");
    }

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
            if (look_bg_on) {
                memcpy(px_bg, px, nbytes);
                if (look_bg_nanim > 0) {
                    look_stage_t work[32];
                    memcpy(work, look_bg_stages, sizeof look_bg_stages);
                    look_apply_anims(work, look_bg_names, look_bg_n, look_bg_anims, look_bg_nanim, frame, fps);
                    if (metal_look(px_bg, w, h, w * 3, work, look_bg_n, frame, NULL) != 0)
                        die("--look: render failed");
                } else if (metal_look(px_bg, w, h, w * 3, look_bg_stages, look_bg_n, frame, NULL) != 0)
                    die("--look: render failed");
                if (look_nanim > 0) {
                    look_stage_t work[32];
                    memcpy(work, look_stages, sizeof look_stages);
                    look_apply_anims(work, look_names, look_n, look_anims, look_nanim, frame, fps);
                    if (metal_look(px, w, h, w * 3, work, look_n, frame, px_bg) != 0)
                        die("--look: render failed");
                } else if (metal_look(px, w, h, w * 3, look_stages, look_n, frame, px_bg) != 0)
                    die("--look: render failed");
            } else if (look_nanim > 0) {
                look_stage_t work[32];
                memcpy(work, look_stages, sizeof look_stages);
                look_apply_anims(work, look_names, look_n, look_anims, look_nanim, frame, fps);
                if (metal_look(px, w, h, w * 3, work, look_n, frame, NULL) != 0)
                    die("--look: render failed");
            } else if (metal_look(px, w, h, w * 3, look_stages, look_n, frame, NULL) != 0)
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
