#ifndef LOOK_PRESETS_H
#define LOOK_PRESETS_H

#include "look.h"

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

/* Preset builders (look_presets.c). */
void look_set_stage(look_stage_t *stages, char names[][24], int *n, const char *name);
void look_load_preset(const char *name, look_stage_t *stages, char names[][24], int *n);
void look_load_preset_anims(const char *name, look_anim_t *anims, int *nanim);
const char *look_behind_preset(const char *name);

/* Helpers defined in dotpipe.c, used by look_presets.c. */
void die(const char *msg);
void look_anim_parse(look_anim_t *a, const char *spec, const char *what);

#endif /* LOOK_PRESETS_H */
