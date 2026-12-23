/* fx_stream.h — Metal ports of the stateful stream stages:
 * vapor (dotpipe/dotpipe.c) and swarm (core/swarm.c).
 *
 * Batch 6: vapor is ported. Its trail and previous frame stay in GPU
 * buffers (ping-pong pairs, so the update reads the old frame's
 * left/right neighbours and writes a new buffer); the streak pass
 * runs one thread per row. RETROFX_BACKEND=metal selects it via
 * dotpipe; the CPU loops stay the default until batch 8.
 * Batch 7 adds swarm. fx_stream_ensure() is the lazy compile entry
 * point shared by both.
 */

#ifndef FX_STREAM_H
#define FX_STREAM_H

#include <stdint.h>

const char *fx_stream_msl(void);
int fx_stream_ensure(void);
void fx_stream_shutdown(void);

/* Vapor handle: GPU-resident trail / previous-frame state for one
 * stream (fixed width/height). Buffers start zeroed, matching the
 * CPU calloc() state. NULL on bad size or Metal failure. */
typedef struct fx_vapor fx_vapor_t;

fx_vapor_t *fx_vapor_new(int width, int height);
void fx_vapor_free(fx_vapor_t *v);

/* One OUTPUT frame (one `slow` copy): streak the current trail
 * (skipped when streak == 0), composite px with the ghost into out,
 * then advance trail/prev by one output tick. out needs w*h*3 bytes.
 * 0 on success, -1 on Metal failure (state may be advanced; caller
 * must not fall back mid-stream). */
int fx_vapor_copy(fx_vapor_t *v, const uint8_t *px, uint8_t *out,
                  int decay, int faint, int streak, int dir);

#endif /* FX_STREAM_H */
