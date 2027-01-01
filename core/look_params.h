/* look_params.h — one list of slot names and stage numbers for --look stages.
 *
 * Only an include guard, a #define, enums and comments, so both C and
 * Metal read it. The first enum lists the stage numbers (LOOK_STAGE_*);
 * the rest list the slot indices in look_stage_t.p (core/look.h);
 * comments give the meaning and unit from the GPU code.
 */

#ifndef LOOK_PARAMS_H
#define LOOK_PARAMS_H

#define LOOK_NPARAMS 28

/* Stage ids: used by C and Metal; new stages are added at the end. */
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
    LOOK_STAGE_BEHIND = 22,
    LOOK_STAGE_TRAIL = 23,
    LOOK_STAGE_COLOR = 24,
    LOOK_STAGE_COUNT
};

/* curves: four control points (x and y in 0..1). */
enum {
    CU_PT0X = 0, /* point 0 x */
    CU_PT0Y = 1, /* point 0 y */
    CU_PT1X = 2, /* point 1 x */
    CU_PT1Y = 3, /* point 1 y */
    CU_PT2X = 4, /* point 2 x */
    CU_PT2Y = 5, /* point 2 y */
    CU_PT3X = 6, /* point 3 x */
    CU_PT3Y = 7  /* point 3 y */
};

/* exposure: exposure 0, offset, gamma. */
enum {
    EX_EXPOSURE = 0, /* stops (brightness x 2^value) */
    EX_OFFSET   = 1, /* added in the 0..1 domain */
    EX_GAMMA    = 2  /* output is raised to 1/gamma */
};

/* transform: scale. */
enum {
    TF_SCALE = 0 /* zoom, %, 100 = none */
};

/* ccball: dot lattice, relief, sway and halftone sizing. */
enum {
    CC_PITCH_PX      = 0,  /* dot pitch, px */
    CC_SIZE          = 1,  /* dot size, % of pitch */
    CC_SHADING       = 2,  /* shading amount, -100..0 */
    CC_DISPLACE      = 3,  /* displacement amount */
    CC_PROPERTY      = 4,  /* 0 brightness, 1 saturation, 2 R, 3 G, 4 B */
    CC_SCATTER       = 5,  /* scatter amount, px at 1920 wide */
    CC_COLORING      = 6,  /* 0 Crisp, 1 Medium */
    CC_CONTOUR_AMP   = 7,  /* contour amplitude, px at 1920 wide */
    CC_CONTOUR_PERIOD= 8,  /* contour period, px at 1920 wide */
    CC_CONTOUR_SPEED = 9,  /* contour speed, cycles/s */
    CC_CONTOUR_DIR   = 10, /* 0 both, 1 rows, 2 cols, 3 radial */
    CC_CONTOUR_WEIGHT= 11, /* brightness weight */
    CC_KEY_LO        = 12, /* key lo (tone threshold, 0..1) */
    CC_KEY_HI        = 13, /* key hi (tone threshold, 0..1) */
    CC_RELIEF_R      = 14, /* relief radius, px at 720 wide */
    CC_RELIEF_AMP    = 15, /* relief amplitude */
    CC_SWAY_DEG      = 16, /* sway angle, degrees */
    CC_SWAY_PERIOD   = 17, /* sway period, seconds */
    CC_ROWS          = 18, /* row pitch / column pitch, 0 = square */
    CC_SHIMMER       = 19, /* shimmer amount, 0..1 */
    CC_SIZE_MIN      = 20, /* halftone dot size min, % */
    CC_SIZE_MAX      = 21, /* halftone dot size max, % */
    CC_SIZE_GAMMA    = 22, /* size vs tone exponent */
    CC_INK_FLOOR     = 23, /* minimum ink, 0..1 */
    CC_CELL_AVG      = 24, /* 0 or 1: average tone per cell */
    CC_DETAIL        = 25, /* 0 or 1: split dots inside the face */
    CC_FOLLOW        = 26, /* 0 or 1: shift the grid with the subject */
    CC_BODY          = 27  /* 0 = depth from brightness, 1 = depth from body shape */
};

/* tint: black/white point colours (0..255) and amount. */
enum {
    TI_BLACK_R = 0, /* black point red */
    TI_BLACK_G = 1, /* black point green */
    TI_BLACK_B = 2, /* black point blue */
    TI_WHITE_R = 3, /* white point red */
    TI_WHITE_G = 4, /* white point green */
    TI_WHITE_B = 5, /* white point blue */
    TI_AMOUNT  = 6  /* tint amount, 0..1 */
};

/* glow: threshold (%), radius, intensity; colour 3..5, amount 6. */
enum {
    GL_THRESHOLD = 0, /* threshold, % */
    GL_RADIUS    = 1, /* blur radius, px at 1920 wide */
    GL_INTENSITY = 2, /* glow intensity */
    GL_COLOR_R   = 3, /* glow colour red, 0..255 */
    GL_COLOR_G   = 4, /* glow colour green, 0..255 */
    GL_COLOR_B   = 5, /* glow colour blue, 0..255 */
    GL_AMOUNT    = 6  /* colour amount, 0..1 */
};

/* qca: scale. */
enum {
    QC_SCALE = 0 /* colour fringe, red and blue scaled apart, %, 100 = none */
};

/* diffuse: error-diffusion quantisation. */
enum {
    DF_ERROR_ACROSS = 0, /* share of the error carried along the row, the rest goes to the row below */
    DF_COUNT        = 1  /* palette colours, 1..4 */
};

/* edges: amount. */
enum {
    ED_AMOUNT = 0 /* edge amount */
};

/* radialblur: amount and taps. */
enum {
    RB_AMOUNT = 0, /* streak length is 2 x this, px at 1920 wide */
    RB_TAPS   = 1  /* samples, 1..32 */
};

/* composite: opacity and mode. */
enum {
    CO_OPACITY = 0, /* opacity, 0..1 */
    CO_MODE    = 1  /* mode (0 Normal, 1 Add) */
};

/* hueshift: angle. */
enum {
    HU_ANGLE = 0 /* hue rotation, degrees */
};

/* bands: periodic band pattern. */
enum {
    BA_PERIOD = 0, /* px at 1920 wide */
    BA_WIDTH  = 1, /* fraction of the period */
    BA_SPEED  = 2, /* px/frame */
    BA_GAIN   = 3, /* 0 = off */
    BA_MODE   = 4, /* 0 add, 1 multiply */
    BA_SLANT  = 5  /* x shear */
};

/* gradmap: 5 colour stops x RGB = 15 values (p0..p14), amount at 15. */
enum {
    GM_STOPS  = 0,  /* first of 5 colour stops x RGB = 15 values, 0..255 */
    GM_AMOUNT = 15  /* gradmap amount, 0..1 */
};

/* pulse: period, depth, posterize, lift. */
enum {
    PU_PERIOD    = 0, /* pulse period, seconds */
    PU_DEPTH     = 1, /* pulse depth, 0..1 */
    PU_POSTERIZE = 2, /* steps per period, 0 = smooth */
    PU_LIFT      = 3  /* brightness lift */
};

/* rowtear: amount, duty, bursts, band. */
enum {
    RT_AMOUNT = 0, /* px at 1920 wide */
    RT_DUTY   = 1, /* burst duty cycle, 0..1 */
    RT_BURSTS = 2, /* bursts per second */
    RT_BAND   = 3  /* px at 1920 wide */
};

/* rgbdots: split, pitch, strength. */
enum {
    RD_SPLIT    = 0, /* px at 1920 wide */
    RD_PITCH    = 1, /* dot pitch, px */
    RD_STRENGTH = 2  /* strength, 0..1 */
};

/* scan: speed, thickness, intensity, mode, width. */
enum {
    SC_SPEED     = 0, /* cycles/s */
    SC_THICKNESS = 1, /* px at 1920 wide */
    SC_INTENSITY = 2, /* scan intensity */
    SC_MODE      = 3, /* 0 horizontal, 1 vertical, 2 depth */
    SC_WIDTH     = 5  /* brightness band half-width, 0..1, mode 2 only */
};

/* sparkle: pitch, probability, gain. */
enum {
    SP_PITCH = 0, /* sparkle pitch, px */
    SP_PROB  = 1, /* sparkle probability, 0..1 */
    SP_GAIN  = 2  /* sparkle gain */
};

/* matte: level. */
enum {
    MA_LEVEL = 0 /* matte level, 0..1 (0 = off) */
};

/* dashes: carry brightness along rows of cells. */
enum {
    DA_CARRY      = 0, /* share of leftover brightness passed to the next cell, 0..1 */
    DA_CELL_W     = 1, /* px at 720 wide */
    DA_CELL_H     = 2, /* px at 720 wide */
    DA_DASH_H     = 3, /* px at 720 wide */
    DA_WAVE_AMP   = 4, /* px at 720 wide */
    DA_WAVE_PERIOD= 5, /* px at 720 wide */
    DA_WAVE_SPEED = 6  /* bends/s */
};

/* behind: person over a background render, with a glow halo. */
enum {
    BH_GAIN    = 0, /* person brightness */
    BH_LEVEL   = 1, /* background brightness */
    BH_HALO    = 2, /* halo strength */
    BH_HALO_R  = 3, /* halo radius, px at 720 wide */
    BH_INSIDE  = 4, /* halo share on the person, 0..1 */
    BH_MASK_LO = 5, /* cutout: below this mask value is background, 0..1 */
    BH_MASK_HI = 6  /* cutout: above this mask value is person, 0..1 */
};

/* trail: moving bright dots leave a fading trail. */
enum {
    TR_LEVEL = 0, /* strength, 0..1 */
    TR_FADE  = 1, /* seconds until a trail is down to a tenth */
    TR_KEEP  = 2  /* what is left after one frame, 0..1; worked out by dotpipe, not a setting */
};

/* color: recolour the picture by hue. */
enum {
    CO_HUE = 0, /* degrees, 0..360 */
    CO_SAT = 1  /* strength of colour, 0 is grey, 1 keeps it */
};

#endif /* LOOK_PARAMS_H */
