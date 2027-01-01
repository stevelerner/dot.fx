/* dotpipe — raw-video pipe effect host.
 *
 * Raw frames in, effects in command-line order, raw frames out.
 * Reads raw RGB24 frames (w*h*3 bytes each) from stdin, applies the
 * selected effects, and writes raw RGB24 frames to stdout.
 * No effects = byte-identical passthrough.
 *
 *   ffmpeg -i in.mp4 -f rawvideo -pix_fmt rgb24 - \
 *     | dotpipe -w 720 -h 1280 --scanlines 0.65 3 0 \
 *     | ffmpeg -f rawvideo -pix_fmt rgb24 -s 720x1280 -r 24 -i - out.mp4
 *
 * Time effects: --wow runs on a 24 per second clock, the others
 * on whole seconds. For a --fps N source (N may be fractional,
 * e.g. 60000/1001) the frame index is (int)(frame*24/N) for
 * --wow and (int)(frame/N) otherwise.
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
 *   --look <preset>
 *   --look-stack <stage,...>
 *   --look-set stage.key=value ...
 *   --look-anim stage.key=spec ...
 *   --look-glow <0..4>
 *   --look-trails <0..1>  (moving dots leave a fading trail)
 *   --look-color <name|0..360>  (red amber green cyan blue purple pink grey)
 *   --look-auto on|off  (level bright video before the look; default on with --look)
 *   --subject person|any  (cutout subject, with --look/--look-stack; default person)
 *
 * Each effect can be given once.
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

#include "metal_fx.h"
#include "fx_crt.h"
#include "fx_vhs.h"
#include "look.h"
#include "look_presets.h"
#include "matte.h"

void die(const char *msg)
{
    fprintf(stderr, "dotpipe: %s\n", msg);
    exit(1);
}

typedef struct { char stage[24]; char key[24]; char val[32]; int occ; } look_set_t;

/* One table for --look-set and --look-anim: stage, setting name, slot.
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
    /* trail */
    { "trail", "level", TR_LEVEL }, { "trail", "fade", TR_FADE },
    /* color */
    { "color", "hue", CO_HUE }, { "color", "sat", CO_SAT },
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

static void die_arg(const char *what, const char *why, const char *got)
{
    fprintf(stderr, "dotpipe: %s: %s: %s\n", what, why, got);
    exit(1);
}

static int parse_num(const char *s, double *out)
{
    if (s == NULL || s[0] == '\0') return 0;
    if (strspn(s, "0123456789+-.eE") != strlen(s)) return 0;
    char *end = NULL;
    double x = strtod(s, &end);
    if (end == s || *end != '\0') return 0;
    if (!isfinite((float)x)) return 0;
    *out = x;
    return 1;
}

static double num_arg(const char *s, const char *what)
{
    double x;
    if (!parse_num(s, &x)) die_arg(what, "not a number", s);
    return x;
}

static int int_arg(const char *s, const char *what, int lo, int hi)
{
    double x = num_arg(s, what);
    if (floor(x) != x || x < (double)lo || x > (double)hi) {
        char why[64];
        snprintf(why, sizeof why, "must be a whole number from %d to %d", lo, hi);
        die_arg(what, why, s);
    }
    return (int)x;
}

static void add_step(int *order, int *nsteps, int fx, const char *name)
{
    for (int k = 0; k < *nsteps; k++)
        if (order[k] == fx) {
            char buf[64];
            snprintf(buf, sizeof buf, "%s: given twice", name);
            die(buf);
        }
    order[(*nsteps)++] = fx;
}

static void anim_parse_wiggle(look_anim_t *a, const char *s, const char *what, int inside_posterize)
{
    /* "wiggle(freq,amp,seed)" */
    int n = 0;
    if (sscanf(s, "wiggle(%lf,%lf,%u)%n", &a->wiggle_freq, &a->wiggle_amp,
               &a->wiggle_seed, &n) != 3 || n <= 0 || s[n - 1] != ')')
        die_arg(what, "bad wiggle() expression", s);
    if (!isfinite(a->wiggle_freq) || !isfinite(a->wiggle_amp))
        die_arg(what, "wiggle() values must be finite", s);
    if (inside_posterize) {
        if (s[n] != ')' || s[n + 1] != '\0')
            die_arg(what, "bad wiggle() expression", s);
    } else if (s[n] != '\0') {
        die_arg(what, "bad wiggle() expression", s);
    }
    a->is_wiggle = 1;
}

void look_anim_parse(look_anim_t *a, const char *spec, const char *what)
{
    memset(a, 0, sizeof *a);
    a->occ = -1;
    const char *s = spec;
    int posterize_keys = 0;
    if (strncmp(s, "posterize(", 10) == 0) {
        const char *delim = s + 10;
        while (*delim && *delim != ',' && *delim != ')') delim++;
        if (!*delim) die_arg(what, "bad posterize()", spec);
        char buf[32];
        size_t len = (size_t)(delim - (s + 10));
        if (len == 0 || len >= sizeof buf)
            die_arg(what, "must be a whole number from 1 to 1000", s + 10);
        memcpy(buf, s + 10, len); buf[len] = '\0';
        a->posterize_fps = int_arg(buf, what, 1, 1000);
        if (*delim == ',') {
            if (strncmp(delim + 1, "wiggle(", 7) != 0)
                die_arg(what, "posterize() needs wiggle()", spec);
            anim_parse_wiggle(a, delim + 1, what, 1);
            return;
        }
        if (delim[1] != ':')
            die_arg(what, "posterize() needs :keyframes", spec);
        s = delim + 2;
        posterize_keys = 1;
    }
    if (!posterize_keys) {
        if (strncmp(s, "wiggle(", 7) == 0) { anim_parse_wiggle(a, s, what, 0); return; }
        if (!strchr(s, ':') && !strchr(s, ',')) { /* plain constant */
            a->keys[0].frame = 0; a->keys[0].value = (float)num_arg(s, what);
            a->keys[0].ease = ANIM_EASE_INOUT; a->nkeys = 1; return;
        }
    }
    /* keyframes: f:v[:ease],... */
    char *copy = strdup(s);
    if (!copy) die("out of memory");
    int prev_frame = 0;
    for (char *tok = strtok(copy, ","); tok; tok = strtok(NULL, ",")) {
        if (a->nkeys >= 128) die_arg(what, "too many keyframes", tok);
        char *colon = strchr(tok, ':');
        if (!colon) die_arg(what, "keyframe needs frame:value", tok);
        *colon = '\0';
        char fbuf[32];
        size_t flen = strlen(tok);
        if (flen == 0 || flen >= sizeof fbuf)
            die_arg(what, "must be a whole number from 0 to 1000000000", tok);
        memcpy(fbuf, tok, flen + 1);
        look_key_t *k = &a->keys[a->nkeys];
        k->frame = int_arg(fbuf, what, 0, 1000000000);
        if (a->nkeys > 0 && k->frame <= prev_frame)
            die_arg(what, "keyframe frames must increase", fbuf);
        prev_frame = k->frame;
        char *vstr = colon + 1;
        char *ease = strchr(vstr, ':');
        if (ease) *ease = '\0';
        if (vstr[0] == '\0') die_arg(what, "not a number", vstr);
        k->value = (float)num_arg(vstr, what);
        k->ease = ANIM_EASE_INOUT;
        if (ease) {
            if (strcmp(ease + 1, "linear") == 0) k->ease = ANIM_EASE_LINEAR;
            else if (strcmp(ease + 1, "easeInOut") == 0) k->ease = ANIM_EASE_INOUT;
            else if (strcmp(ease + 1, "hold") == 0) k->ease = ANIM_EASE_HOLD;
            else die_arg(what, "unknown ease", ease + 1);
        }
        a->nkeys++;
    }
    free(copy);
    if (a->nkeys == 0) die_arg(what, "no keyframes", spec);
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

/* --look-auto: 2/50/98 percentile brightness of a frame, 0..1. */
static void look_auto_measure(const uint8_t *px, int w, int h,
                              double *lo, double *mid, double *hi)
{
    size_t hist[256] = { 0 };
    size_t N = (size_t)w * (size_t)h;
    for (size_t idx = 0; idx < N; idx++) {
        const uint8_t *p = px + idx * 3;
        int y = (54 * p[0] + 183 * p[1] + 19 * p[2]) >> 8;
        hist[y]++;
    }
    const double qs[3] = { 0.02, 0.50, 0.98 };
    double *outs[3] = { lo, mid, hi };
    for (int qi = 0; qi < 3; qi++) {
        size_t threshold = (size_t)((double)N * qs[qi]);
        size_t running = 0;
        int v = 0;
        for (; v < 256; v++) {
            running += hist[v];
            if (running > threshold) break;
        }
        *outs[qi] = (double)v / 255.0;
    }
}

static void render_look(uint8_t *px, int w, int h,
                        const look_stage_t *stages, char names[][24], int n,
                        look_anim_t *anims, int nanim, int frame, double fps,
                        const uint8_t *behind, const look_stage_t *first)
{
    look_stage_t work[33];
    memcpy(work, stages, sizeof(look_stage_t) * (size_t)n);
    if (nanim > 0 && anims != NULL)
        look_apply_anims(work, names, n, anims, nanim, frame, fps);
    for (int k = 0; k < n; k++) {
        if (work[k].stage != LOOK_STAGE_TRAIL) continue;
        double fade = work[k].p[TR_FADE];
        if (!(fade >= 0.05)) fade = 0.05;
        work[k].p[TR_KEEP] = (float)pow(10.0, -1.0 / (fade * fps));
    }
    int nwork = n;
    if (first != NULL) {
        memmove(work + 1, work, sizeof(look_stage_t) * (size_t)n);
        work[0] = *first;
        nwork = n + 1;
    }
    if (metal_look(px, w, h, w * 3, work, nwork, frame, behind) != 0)
        die("--look: render failed");
}

/* Apply --look-set stage.key=value overrides. The identity stage has
 * no parameters, so any override for it is an error. */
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
                char what[80];
                snprintf(what, sizeof what, "--look-set: %s.%s", sets[s].stage, sets[s].key);
                if (strcmp(sets[s].val, "brightness") == 0 || strcmp(sets[s].val, "0") == 0)
                    stages[k].p[CC_PROPERTY] = 0.0f;
                else if (strcmp(sets[s].val, "saturation") == 0 || strcmp(sets[s].val, "1") == 0)
                    stages[k].p[CC_PROPERTY] = 1.0f;
                else if (strcmp(sets[s].val, "r") == 0 || strcmp(sets[s].val, "2") == 0)
                    stages[k].p[CC_PROPERTY] = 2.0f;
                else if (strcmp(sets[s].val, "g") == 0 || strcmp(sets[s].val, "3") == 0)
                    stages[k].p[CC_PROPERTY] = 3.0f;
                else if (strcmp(sets[s].val, "b") == 0 || strcmp(sets[s].val, "4") == 0)
                    stages[k].p[CC_PROPERTY] = 4.0f;
                else die_arg(what, "must be brightness, saturation, r, g, b, 0, 1, 2, 3 or 4", sets[s].val);
                continue;
            }
            else if (strcmp(names[k], "ccball") == 0 && strcmp(key, "coloring") == 0) {
                char what[80];
                snprintf(what, sizeof what, "--look-set: %s.%s", sets[s].stage, sets[s].key);
                if (strcmp(sets[s].val, "crisp") == 0 || strcmp(sets[s].val, "0") == 0)
                    stages[k].p[CC_COLORING] = 0.0f;
                else if (strcmp(sets[s].val, "medium") == 0 || strcmp(sets[s].val, "1") == 0)
                    stages[k].p[CC_COLORING] = 1.0f;
                else die_arg(what, "must be crisp, medium, 0 or 1", sets[s].val);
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
                char what[80];
                snprintf(what, sizeof what, "--look-set: %s.%s", sets[s].stage, sets[s].key);
                if (strcmp(sets[s].val, "normal") == 0 || strcmp(sets[s].val, "0") == 0)
                    stages[k].p[CO_MODE] = 0.0f;
                else if (strcmp(sets[s].val, "add") == 0 || strcmp(sets[s].val, "1") == 0)
                    stages[k].p[CO_MODE] = 1.0f;
                else die_arg(what, "must be normal, add, 0 or 1", sets[s].val);
                continue;
            }
            else if (strcmp(names[k], "diffuse") == 0 && strcmp(key, "palette") == 0) {
                char what[80];
                snprintf(what, sizeof what, "--look-set: %s.%s", sets[s].stage, sets[s].key);
                if (strcmp(sets[s].val, "green") != 0)
                    die_arg(what, "must be green", sets[s].val);
                stages[k].i[0] = 0x000000; stages[k].i[1] = 0x0E3A12;
                stages[k].i[2] = 0x2E9E4A; stages[k].i[3] = 0xB8FFC8;
                continue;
            }
            else if (strcmp(names[k], "curves") == 0 && strcmp(key, "blue_off") == 0) {
                char what[80];
                snprintf(what, sizeof what, "--look-set: %s.%s", sets[s].stage, sets[s].key);
                stages[k].i[0] = (int)roundf(num_arg(sets[s].val, what) * 100.0f);
                continue;
            }
            if (key[0] == 'i' && key[1] >= '0' && key[1] <= '3' && key[2] == '\0') {
                char what[80];
                snprintf(what, sizeof what, "--look-set: %s.%s", sets[s].stage, sets[s].key);
                stages[k].i[key[1] - '0'] = int_arg(sets[s].val, what, -16777215, 16777215);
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
            {
                char what[80];
                snprintf(what, sizeof what, "--look-set: %s.%s", sets[s].stage, sets[s].key);
                stages[k].p[pi] = (float)num_arg(sets[s].val, what);
            }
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
    for (int k = 0; k < n; k++) {
        if (stages[k].stage != LOOK_STAGE_TRAIL) continue;
        if (!isfinite(stages[k].p[TR_LEVEL]) || stages[k].p[TR_LEVEL] < 0.0f || stages[k].p[TR_LEVEL] > 1.0f)
            die("--look-set: trail level must be a finite value in 0..1");
        if (!isfinite(stages[k].p[TR_FADE]) || stages[k].p[TR_FADE] < 0.05f || stages[k].p[TR_FADE] > 10.0f)
            die("--look-set: trail fade must be a finite value in 0.05..10");
    }
    for (int k = 0; k < n; k++) {
        if (stages[k].stage != LOOK_STAGE_COLOR) continue;
        if (!isfinite(stages[k].p[CO_HUE]) || stages[k].p[CO_HUE] < 0.0f || stages[k].p[CO_HUE] > 360.0f)
            die("--look-set: color hue must be a finite value in 0..360");
        if (!isfinite(stages[k].p[CO_SAT]) || stages[k].p[CO_SAT] < 0.0f || stages[k].p[CO_SAT] > 1.0f)
            die("--look-set: color sat must be a finite value in 0..1");
    }
}

/* --fps accepts plain numbers (24, 29.97) or fractions (30000/1001,
 * as ffprobe's r_frame_rate emits). */
static double parse_fps(const char *s)
{
    const char *slash = strchr(s, '/');
    if (slash == NULL) {
        double x;
        if (!parse_num(s, &x) || x < 1.0 || x > 1000.0)
            die_arg("--fps", "must be a number or fraction from 1 to 1000", s);
        return x;
    }
    if (strchr(slash + 1, '/') != NULL)
        die_arg("--fps", "must be a number or fraction from 1 to 1000", s);
    char buf[32];
    size_t len = (size_t)(slash - s);
    if (len == 0 || len >= sizeof buf)
        die_arg("--fps", "must be a number or fraction from 1 to 1000", s);
    memcpy(buf, s, len); buf[len] = '\0';
    double n = 0.0, d = 0.0;
    if (!parse_num(buf, &n) || !parse_num(slash + 1, &d) || d <= 0.0)
        die_arg("--fps", "must be a number or fraction from 1 to 1000", s);
    double r = n / d;
    if (r < 1.0 || r > 1000.0)
        die_arg("--fps", "must be a number or fraction from 1 to 1000", s);
    return r;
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
           FX_VIGNETTE, FX_OVERSCAN, FX_RAINBOW, FX_WOW, FX_MAX };
    int order[FX_MAX];   /* effects in the order given on the command line */
    int nsteps = 0;

    /* Effect parameters in core values; each --flag below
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
    int   look_on = 0;                              /* --look: Metal-only look stack (stream stage) */
    double look_glow = 1.0; int look_glow_seen = 0; /* --look-glow: multiplier for all glow intensities */
    double look_trails = 0.0; int look_trails_seen = 0; /* --look-trails: trail strength 0..1 */
    double look_color_hue = 115.0, look_color_sat = 1.0; int look_color_seen = 0; /* --look-color: hue degrees, sat 0..1 */
    int   look_auto = 0, look_auto_seen = 0;        /* --look-auto: level brightness before the look */
    int   look_is_stack = 0;                        /* --look-stack (vs --look) for --look-auto default */
    int   subject_seen = 0, subject = MATTE_PERSON; /* --subject person|any */
    look_stage_t look_stages[32];
    char  look_names[32][24];
    int   look_n = 0;
    look_set_t look_sets[32];
    int   look_nsets = 0;
    look_anim_t look_anims[32];
    int   look_nanim = 0;
    int   look_anim_user[32] = { 0 }; /* 1 = came from --look-anim, not a preset */
    int   look_set_seen = 0, look_anim_seen = 0;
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
            w = int_arg(argv[i + 1], "-w", 1, 16384);
            i += 2;
        } else if (strcmp(a, "-h") == 0) {
            if (i + 1 >= argc) die("-h needs a value");
            h = int_arg(argv[i + 1], "-h", 1, 16384);
            i += 2;
        } else if (strcmp(a, "--fps") == 0) {
            if (i + 1 >= argc) die("--fps needs a value");
            fps = parse_fps(argv[i + 1]);
            i += 2;
        } else if (strcmp(a, "--scanlines") == 0) {
            if ((argc - i) < 4) die("--scanlines needs 3 args");
            sl_intensity = (float)num_arg(argv[i+1], "--scanlines");
            sl_period    = (float)int_arg(argv[i+2], "--scanlines", -1000000, 1000000);
            sl_offset    = (float)int_arg(argv[i+3], "--scanlines", -1000000, 1000000);
            add_step(order, &nsteps, FX_SCANLINES, "--scanlines");
            i += 4;
        } else if (strcmp(a, "--mask") == 0) {
            if ((argc - i) < 4) die("--mask needs 3 args");
            if (strcmp(argv[i+1], "grille") == 0)      mask_type = CRT_MASK_GRILLE;
            else if (strcmp(argv[i+1], "slot") == 0)   mask_type = CRT_MASK_SLOT;
            else if (strcmp(argv[i+1], "triad") == 0)  mask_type = CRT_MASK_TRIAD;
            else die_arg("--mask", "unknown mask type", argv[i+1]);
            mask_intensity = (float)num_arg(argv[i+2], "--mask");
            mask_pitch     = (float)int_arg(argv[i+3], "--mask", -1000000, 1000000);
            add_step(order, &nsteps, FX_MASK, "--mask");
            i += 4;
        } else if (strcmp(a, "--bleed") == 0) {
            if (i + 1 >= argc) die("--bleed needs 1 arg");
            bleed_radius = int_arg(argv[i+1], "--bleed", -1000000, 1000000);
            double d;
            if (i + 2 < argc && parse_num(argv[i+2], &d)) {
                bleed_amount = (float)num_arg(argv[i+2], "--bleed");
                i += 3;
            } else {
                i += 2;
            }
            add_step(order, &nsteps, FX_BLEED, "--bleed");
        } else if (strcmp(a, "--lumar") == 0) {
            if ((argc - i) < 3) die("--lumar needs 2 args");
            lumar_amount = (float)num_arg(argv[i+1], "--lumar");
            lumar_wavelength = (float)int_arg(argv[i+2], "--lumar", -1000000, 1000000);
            add_step(order, &nsteps, FX_LUMAR, "--lumar");
            i += 3;
        } else if (strcmp(a, "--barrel") == 0) {
            if ((argc - i) < 2) die("--barrel needs 1 arg");
            barrel_amount = (float)num_arg(argv[i+1], "--barrel");
            double d;
            if (i + 2 < argc && parse_num(argv[i+2], &d)) {
                barrel_zoom = (float)num_arg(argv[i+2], "--barrel");
                i += 3;
            } else {
                i += 2;
            }
            add_step(order, &nsteps, FX_BARREL, "--barrel");
        } else if (strcmp(a, "--bloom") == 0) {
            if ((argc - i) < 2) die("--bloom needs 1 arg");
            bloom_amount = (float)num_arg(argv[i+1], "--bloom");
            double d;
            if (i + 2 < argc && parse_num(argv[i+2], &d)) {
                bloom_threshold = (float)num_arg(argv[i+2], "--bloom");
                if (i + 3 < argc && parse_num(argv[i+3], &d)) {
                    bloom_radius = int_arg(argv[i+3], "--bloom", -1000000, 1000000);
                    i += 4;
                } else {
                    i += 3;
                }
            } else {
                i += 2;
            }
            add_step(order, &nsteps, FX_BLOOM, "--bloom");
        } else if (strcmp(a, "--vignette") == 0) {
            if ((argc - i) < 2) die("--vignette needs 1 arg");
            vignette_amount = (float)num_arg(argv[i+1], "--vignette");
            add_step(order, &nsteps, FX_VIGNETTE, "--vignette");
            i += 2;
        } else if (strcmp(a, "--overscan") == 0) {
            if (i + 1 >= argc) die("--overscan needs 1 arg");
            overscan_radius = int_arg(argv[i+1], "--overscan", -1000000, 1000000);
            double d;
            if (i + 2 < argc && parse_num(argv[i+2], &d)) {
                overscan_margin = int_arg(argv[i+2], "--overscan", -1000000, 1000000);
                i += 3;
            } else {
                i += 2;
            }
            add_step(order, &nsteps, FX_OVERSCAN, "--overscan");
        } else if (strcmp(a, "--rainbow") == 0) {
            if ((argc - i) < 4) die("--rainbow needs 3 args");
            rainbow_amount = (float)num_arg(argv[i+1], "--rainbow");
            rainbow_py     = (float)int_arg(argv[i+2], "--rainbow", -1000000, 1000000);
            rainbow_pt     = (float)int_arg(argv[i+3], "--rainbow", -1000000, 1000000);
            add_step(order, &nsteps, FX_RAINBOW, "--rainbow");
            i += 4;
        } else if (strcmp(a, "--wow") == 0) {
            if (i + 1 >= argc) die("--wow needs 1 arg");
            wow_amplitude = int_arg(argv[i+1], "--wow", -1000000, 1000000);
            double d;
            if (i + 2 < argc && parse_num(argv[i+2], &d)) {
                wow_period = int_arg(argv[i+2], "--wow", -1000000, 1000000);
                i += 3;
            } else {
                i += 2;
            }
            add_step(order, &nsteps, FX_WOW, "--wow");
        } else if (strcmp(a, "--subject") == 0) {
            if (i + 1 >= argc) die("--subject needs a value");
            if (strcmp(argv[i + 1], "person") == 0) subject = MATTE_PERSON;
            else if (strcmp(argv[i + 1], "any") == 0) subject = MATTE_ANY;
            else die("--subject: must be person or any");
            subject_seen = 1;
            i += 2;
        } else if (strcmp(a, "--look-glow") == 0) {
            if (i + 1 >= argc) die("--look-glow: needs a value");
            double x = num_arg(argv[i + 1], "--look-glow");
            if (x < 0.0 || x > 4.0)
                die_arg("--look-glow", "value must be a finite number in 0..4", argv[i + 1]);
            look_glow = x;
            look_glow_seen = 1;
            i += 2;
        } else if (strcmp(a, "--look-trails") == 0) {
            if (i + 1 >= argc) die("--look-trails: needs a value");
            double x = num_arg(argv[i + 1], "--look-trails");
            if (x < 0.0 || x > 1.0)
                die_arg("--look-trails", "value must be a finite number in 0..1", argv[i + 1]);
            look_trails = x;
            look_trails_seen = 1;
            i += 2;
        } else if (strcmp(a, "--look-color") == 0) {
            if (i + 1 >= argc) die("--look-color: needs a value");
            const char *v = argv[i + 1];
            if (strcmp(v, "red") == 0) { look_color_hue = 0.0; look_color_sat = 1.0; }
            else if (strcmp(v, "amber") == 0) { look_color_hue = 38.0; look_color_sat = 1.0; }
            else if (strcmp(v, "green") == 0) { look_color_hue = 115.0; look_color_sat = 1.0; }
            else if (strcmp(v, "cyan") == 0) { look_color_hue = 185.0; look_color_sat = 1.0; }
            else if (strcmp(v, "blue") == 0) { look_color_hue = 215.0; look_color_sat = 1.0; }
            else if (strcmp(v, "purple") == 0) { look_color_hue = 275.0; look_color_sat = 1.0; }
            else if (strcmp(v, "pink") == 0) { look_color_hue = 325.0; look_color_sat = 1.0; }
            else if (strcmp(v, "grey") == 0 || strcmp(v, "gray") == 0 || strcmp(v, "bw") == 0) { look_color_hue = 115.0; look_color_sat = 0.0; }
            else {
                char *end = NULL;
                double x = strtod(v, &end);
                if (end == v || *end != '\0' || !isfinite(x) || x < 0.0 || x > 360.0)
                    die_arg("--look-color", "must be red, amber, green, cyan, blue, purple, pink, grey or 0..360 degrees", v);
                look_color_hue = x;
                look_color_sat = 1.0;
            }
            look_color_seen = 1;
            i += 2;
        } else if (strcmp(a, "--look-auto") == 0) {
            if (i + 1 >= argc) die("--look-auto needs a value");
            if (strcmp(argv[i + 1], "on") == 0) look_auto = 1;
            else if (strcmp(argv[i + 1], "off") == 0) look_auto = 0;
            else die("--look-auto: must be on or off");
            look_auto_seen = 1;
            i += 2;
        } else if (strcmp(a, "--look") == 0) {
            if (look_on) die("--look: only one --look or --look-stack");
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
            if (look_on) die("--look: only one --look or --look-stack");
            if (i + 1 >= argc) die("--look-stack needs a stage list");
            look_n = 0;
            if (argv[i + 1][0] != '\0') {
                char *copy = strdup(argv[i + 1]);
                if (!copy) die("out of memory");
                for (char *tok = strtok(copy, ","); tok; tok = strtok(NULL, ","))
                    look_set_stage(look_stages, look_names, &look_n, tok);
                free(copy);
            }
            look_is_stack = 1;
            look_on = 1;
            i += 2;
        } else if (strcmp(a, "--look-set") == 0) {
            if (i + 1 >= argc || argv[i + 1][0] == '-' || !strchr(argv[i + 1], '='))
                die("--look-set needs stage.key=value");
            look_set_seen = 1;
            i++;
            while (i < argc && argv[i][0] != '-' && strchr(argv[i], '=')) {
                char *eq = strchr(argv[i], '=');
                char *dot = strchr(argv[i], '.');
                char *hash = strchr(argv[i], '#');
                if (!dot || dot > eq || eq == argv[i] || eq == dot + 1 ||
                    (hash && (hash > dot || hash == argv[i])))
                    die("--look-set: bad stage.key=value");
                char what[80];
                snprintf(what, sizeof what, "--look-set: %.*s.%.*s",
                         (int)((hash && hash < dot ? hash : dot) - argv[i]), argv[i],
                         (int)(eq - dot - 1), dot + 1);
                if (strlen(eq + 1) >= sizeof look_sets[0].val)
                    die_arg(what, "value too long", eq + 1);
                if (look_nsets >= 32) die("--look-set: too many overrides");
                snprintf(look_sets[look_nsets].stage, sizeof look_sets[look_nsets].stage,
                         "%.*s", (int)((hash && hash < dot ? hash : dot) - argv[i]), argv[i]);
                if (hash && hash < dot) {
                    char nbuf[32];
                    size_t nlen = (size_t)(dot - (hash + 1));
                    if (nlen == 0 || nlen >= sizeof nbuf)
                        die_arg(what, "must be a whole number from 1 to 32", hash + 1);
                    memcpy(nbuf, hash + 1, nlen); nbuf[nlen] = '\0';
                    look_sets[look_nsets].occ = int_arg(nbuf, what, 1, 32) - 1;
                } else {
                    look_sets[look_nsets].occ = -1;
                }
                snprintf(look_sets[look_nsets].key, sizeof look_sets[look_nsets].key,
                         "%.*s", (int)(eq - dot - 1), dot + 1);
                snprintf(look_sets[look_nsets].val, sizeof look_sets[look_nsets].val,
                         "%s", eq + 1);
                look_nsets++;
                i++;
            }
        } else if (strcmp(a, "--look-anim") == 0) {
            if (i + 1 >= argc || argv[i + 1][0] == '-' || !strchr(argv[i + 1], '='))
                die("--look-anim needs stage.key=spec");
            look_anim_seen = 1;
            i++;
            while (i < argc && argv[i][0] != '-' && strchr(argv[i], '=')) {
                char *eq = strchr(argv[i], '=');
                char *dot = strchr(argv[i], '.');
                char *hash = strchr(argv[i], '#');
                if (!dot || dot > eq || eq == argv[i] || eq == dot + 1 ||
                    (hash && (hash > dot || hash == argv[i])))
                    die("--look-anim: bad stage.key=spec");
                char stage_buf[24], key_buf[24], what[80];
                snprintf(stage_buf, sizeof stage_buf, "%.*s",
                         (int)((hash && hash < dot ? hash : dot) - argv[i]), argv[i]);
                snprintf(key_buf, sizeof key_buf, "%.*s", (int)(eq - dot - 1), dot + 1);
                snprintf(what, sizeof what, "--look-anim: %s.%s", stage_buf, key_buf);
                int occ = -1;
                if (hash && hash < dot) {
                    char nbuf[32];
                    size_t nlen = (size_t)(dot - (hash + 1));
                    if (nlen == 0 || nlen >= sizeof nbuf)
                        die_arg(what, "must be a whole number from 1 to 32", hash + 1);
                    memcpy(nbuf, hash + 1, nlen); nbuf[nlen] = '\0';
                    occ = int_arg(nbuf, what, 1, 32) - 1;
                }
                if (look_nanim >= 32) die("--look-anim: too many animations");
                look_anim_t *an = &look_anims[look_nanim];
                look_anim_parse(an, eq + 1, what); /* memsets; assign identity after */
                snprintf(an->stage, sizeof an->stage, "%s", stage_buf);
                an->occ = occ;
                snprintf(an->key, sizeof an->key, "%s", key_buf);
                look_anim_user[look_nanim] = 1;
                look_nanim++;
                i++;
            }
        } else {
            fprintf(stderr, "dotpipe: unknown option: %s\n", a);
            exit(1);
        }
    }

    if (look_trails_seen && !look_on)
        die("--look-trails: needs --look or --look-stack");
    if (look_trails_seen && look_trails > 0.0) {
        look_set_stage(look_stages, look_names, &look_n, "trail");
        look_stages[look_n - 1].p[TR_LEVEL] = (float)look_trails;
    }
    {
        int trail_count = 0;
        for (int k = 0; k < look_n; k++)
            if (look_stages[k].stage == LOOK_STAGE_TRAIL) trail_count++;
        if (trail_count > 1)
            die("--look-stack: only one trail stage");
    }
    if (look_color_seen && !look_on)
        die("--look-color: needs --look or --look-stack");
    if (look_color_seen) {
        look_set_stage(look_stages, look_names, &look_n, "color");
        look_stages[look_n - 1].p[CO_HUE] = (float)look_color_hue;
        look_stages[look_n - 1].p[CO_SAT] = (float)look_color_sat;
    }
    if (look_set_seen && !look_on)
        die("--look-set: needs --look or --look-stack");
    if (look_anim_seen && !look_on)
        die("--look-anim: needs --look or --look-stack");
    if (look_glow_seen && !look_on)
        die("--look-glow: needs --look or --look-stack");
    if (look_auto_seen && !look_on)
        die("--look-auto: needs --look or --look-stack");
    if (!look_auto_seen && look_on)
        look_auto = !look_is_stack;
    if (w <= 0 || h <= 0) {
        fprintf(stderr,
            "usage: %s -w <width> -h <height> [--fps 24] [options]\n"
            "  effects (applied in the order given): --scanlines --mask\n"
            "  --bleed --lumar --barrel --bloom --vignette --overscan\n"
            "  --rainbow --wow\n"
            "  --look <preset> | --look-stack <a,b,...> [--look-set stage.key=value ...]\n"
            "  [--subject person|any] (cutout subject, default person)\n"
            "  [--look-glow 0..4] (strength of all glow layers, default 1)\n"
            "  [--look-trails 0..1] (moving dots leave a fading trail)\n"
            "  [--look-color <name|0..360>]  (red amber green cyan blue purple pink grey)\n"
            "  [--look-auto on|off] (level bright video before the look; default on with --look)\n"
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
    for (int s = 0; s < look_nanim; s++) {
        if (!look_anim_user[s]) continue; /* preset animations are trusted */
        char what[80];
        snprintf(what, sizeof what, "--look-anim: %s.%s", look_anims[s].stage, look_anims[s].key);
        int count = 0;
        for (int k = 0; k < look_n; k++)
            if (strcmp(look_names[k], look_anims[s].stage) == 0) count++;
        if (count == 0 || (look_anims[s].occ >= 0 && look_anims[s].occ >= count))
            die_arg(what, "no such stage", look_anims[s].stage);
        if (look_param_pi(look_anims[s].stage, look_anims[s].key) < 0)
            die_arg(what, "unknown look parameter", look_anims[s].key);
    }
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

    /* Raw pipes from ffmpeg are throughput-sensitive: 1 MiB stdio buffers
     * keep the process from stalling the pipe on every syscall. */
    static char ibuf[1 << 20], obuf[1 << 20];
    setvbuf(stdin, ibuf, _IOFBF, sizeof ibuf);
    setvbuf(stdout, obuf, _IOFBF, sizeof obuf);

    double auto_lo = 0.0, auto_mid = 0.0, auto_hi = 0.0; /* --look-auto eased percentiles */

    /* Frame loop: read one raw frame, run it through the effect chain in
     * CLI order (switch below), write it out. Frame index drives the time
     * effects; a short read at EOF ends the stream. */
    for (int frame = 0; ; frame++) {
        size_t got = fread(px, 1, nbytes, stdin);
        if (got != nbytes) {
            if (got == 0 && feof(stdin))
                break;               /* clean EOF */
            fflush(stdout);          /* keep frames already written */
            die("the last frame on stdin is cut off");
        }

        for (int s = 0; s < nsteps; s++) {
            int fx = order[s];
            /* --wow ticks at 24 Hz, the others on whole seconds. */
            double tsec = (double)frame / fps;
            int tf = (fx == FX_WOW) ? (int)(tsec * 24.0) : (int)tsec;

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
            default:
                die("internal: bad effect id");
            }
        }

        if (look_on) {
            /* --look: Metal-only stack stage (after the effects). Metal
             * unavailability is an error, never a CPU fallback. */
            look_stage_t auto_stage;
            const look_stage_t *first = NULL;
            if (look_auto) {
                double mlo, mmid, mhi;
                look_auto_measure(px, w, h, &mlo, &mmid, &mhi);
                if (frame == 0) {
                    auto_lo = mlo; auto_mid = mmid; auto_hi = mhi;
                } else {
                    double k = 1.0 - exp(-1.0 / (2.0 * fps));
                    auto_lo += (mlo - auto_lo) * k;
                    auto_mid += (mmid - auto_mid) * k;
                    auto_hi += (mhi - auto_hi) * k;
                }
                double span = auto_hi - auto_lo;
                if (span < 0.25) span = 0.25;
                double m = (auto_mid - auto_lo) / span;
                if (m < 0.02) m = 0.02;
                if (m > 0.98) m = 0.98;
                double g = log(0.2) / log(m);
                if (g < 1.0) g = 1.0;
                if (g > 3.0) g = 3.0;
                double t = (auto_mid - 0.18) / 0.12;
                if (t < 0.0) t = 0.0;
                if (t > 1.0) t = 1.0;
                if (t > 0.0) {
                    memset(&auto_stage, 0, sizeof auto_stage);
                    auto_stage.stage = LOOK_STAGE_EXPOSURE;
                    auto_stage.p[EX_EXPOSURE] = (float)(t * log2(1.0 / span));
                    auto_stage.p[EX_OFFSET] = (float)(-t * auto_lo / span);
                    auto_stage.p[EX_GAMMA] = (float)(1.0 + (1.0 / g - 1.0) * t);
                    first = &auto_stage;
                }
            }
            if (metal_fx_init() != 0)
                die("--look: Metal unavailable");
            if (look_bg_on) {
                memcpy(px_bg, px, nbytes);
                render_look(px_bg, w, h, look_bg_stages, look_bg_names, look_bg_n,
                            look_bg_anims, look_bg_nanim, frame, fps, NULL, first);
                render_look(px, w, h, look_stages, look_names, look_n,
                            look_anims, look_nanim, frame, fps, px_bg, first);
            } else {
                render_look(px, w, h, look_stages, look_names, look_n,
                            look_anims, look_nanim, frame, fps, NULL, first);
            }
        }

        if (fwrite(px, 1, nbytes, stdout) != nbytes)
            die("short write on stdout");
    }

    fflush(stdout);
    fx_crt_shutdown();
    fx_vhs_shutdown();
    metal_fx_shutdown();
    free(px);
    free(px_bg);
    return 0;
}
