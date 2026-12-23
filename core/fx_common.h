/* fx_common.h — shared Metal plumbing for every effect file.
 *
 * One place for the device, the command queue, the shared lock,
 * buffer allocation and pipeline compilation, and for printing
 * Metal errors. New effect files (core/fx_crt.m, core/fx_vhs.m,
 * core/fx_stream.m, ...) and core/metal_fx.m all go through here
 * instead of each creating its own device/queue.
 *
 * The header is plain C: Metal objects are opaque `void *` here and
 * only the .m implementation touches <Metal/Metal.h>. Accessors
 * return borrowed references owned by fx_common — callers must not
 * release them; fx_common_shutdown() releases the device and queue.
 * Buffer/pipeline/library objects returned by the factories are
 * caller-owned and released with fx_common_release().
 *
 * Nothing is compiled at start-up: fx_common_init() only creates
 * the device and queue. Each effect file compiles its own kernels
 * lazily, on first use, via fx_common_compile_pipeline().
 */

#ifndef FX_COMMON_H
#define FX_COMMON_H

#include <stddef.h>

/* Create the shared device + queue (idempotent). 0 on success,
 * -1 if there is no Metal device / queue creation failed (error
 * printed). Safe to call while holding fx_common_lock(). */
int  fx_common_init(void);
void fx_common_shutdown(void);
int  fx_common_ready(void);

/* Shared recursive lock (created on first use, never released).
 * fx_common_lock() returns 0 once the lock exists and is held. */
int  fx_common_lock(void);
void fx_common_unlock(void);

/* Borrowed device / queue (NULL before fx_common_init()). */
void *fx_common_device(void);
void *fx_common_queue(void);

/* Caller-owned Shared buffers; NULL on failure (length 0 / no device). */
void *fx_common_new_buffer(size_t length);
void *fx_common_new_buffer_bytes(const void *bytes, size_t length);
void *fx_common_buffer_contents(void *buffer);

/* Release any caller-owned Metal object (buffer, pipeline, library). */
void fx_common_release(void *object);

/* Compile `msl` into a caller-owned library. 0 on success, -1 on
 * failure (error printed, *library_out left NULL). */
int fx_common_compile_library(const char *msl, const char *what,
                              void **library_out);
/* One compute pipeline from a library. 0 on success, -1 on failure. */
int fx_common_make_pipeline(void *library, const char *kernel_name,
                            void **pipeline_out);
/* Compile `msl` and make one pipeline from it (library released). */
int fx_common_compile_pipeline(const char *msl, const char *kernel_name,
                               const char *what, void **pipeline_out);

/* One command buffer / compute encoder from the shared queue.
 * Both return NULL on failure; the caller ends the encoder with
 * fx_common_end_encoding() and finishes with fx_common_commit_wait(). */
void *fx_common_command_buffer(void *queue);
void *fx_common_compute_encoder(void *command_buffer);
void  fx_common_end_encoding(void *encoder);
void  fx_common_dispatch_1d(void *encoder, unsigned int count,
                            unsigned int threads_per_group);
/* Commit and wait; 0 if completed without error, -1 otherwise. */
int   fx_common_commit_wait(void *command_buffer);

void fx_common_error(const char *what, const char *detail);

#endif /* FX_COMMON_H */
