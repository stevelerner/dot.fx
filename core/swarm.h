/* swarm.h — persistent particles (dot.swarm): the subject as a population of
 * marks that are born on it, travel with it and fade out when they leave it.
 *
 * A stream stage, like dotpipe's --vapor: it carries state from frame to
 * frame, so output depends on the input SEQUENCE from frame 0 (same input
 * sequence → same output). CPU-only by construction (no Metal mirror).
 *
 * This file is the simulation; dotpipe draws the particles (dot_stamp_mark).
 */

#ifndef SWARM_H
#define SWARM_H

#include <stdint.h>

typedef struct {
    int pitch;   /* >= 4, mean spacing between particles in px */
    int life;    /* >= 2, mean lifespan in frames (each particle +-25%) */
    int drift;   /* 0..100, drift along the local contour, x0.02 px/frame */
    int birth;   /* 1..100, chance per frame that a free site spawns, % */
    int cap;     /* >= 1, maximum live particles */
} swarm_params_t;

typedef struct {
    float x, y;     /* centre, px */
    float vx, vy;   /* velocity, px/frame (damped motion-field follow) */
    float ca, sa;   /* local contour direction (cos, sin) */
    float tone;     /* smoothed luma under the particle, 0..1 */
    float alpha;    /* fade envelope 0..1 (in over 6 frames, out over life/5) */
    int age, life, off, alive;
} swarm_particle_t;

typedef struct swarm swarm_t;

/* NULL on bad params or OOM. */
swarm_t *swarm_new(int width, int height, const swarm_params_t *p);
void swarm_free(swarm_t *s);

/* Advance one frame from an RGB24 frame (the stage's input). Returns 0, or
 * -1 on OOM (state unchanged). */
int swarm_step(swarm_t *s, const uint8_t *pixels, int stride);

/* Particle slots (cap of them); draw the ones with alive != 0. */
const swarm_particle_t *swarm_particles(const swarm_t *s, int *n);

#endif /* SWARM_H */
