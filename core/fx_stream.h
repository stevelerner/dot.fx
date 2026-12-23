/* fx_stream.h — Metal ports of the stateful stream stages:
 * vapor (dotpipe/dotpipe.c) and swarm (core/swarm.c).
 *
 * Batch 1 (scaffolding): MSL plus lazy compile entry point only.
 * Vapor and swarm carry state between frames, so their Metal
 * entry points (GPU-resident trail / particles) arrive in
 * batches 6 and 7; until then dotpipe runs them on the CPU and
 * fx_stream_ensure() is the only caller-facing entry point.
 * The identity pipeline it compiles proves the lazy path without
 * touching any frame.
 */

#ifndef FX_STREAM_H
#define FX_STREAM_H

const char *fx_stream_msl(void);
int fx_stream_ensure(void);
void fx_stream_shutdown(void);

#endif /* FX_STREAM_H */
