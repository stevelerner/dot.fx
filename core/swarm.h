/* swarm.h — --swarm parameter struct. Metal-only: implementation in
 * core/fx_stream.m (see fx_stream.h). */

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

#endif /* SWARM_H */
