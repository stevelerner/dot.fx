/* fx_common.m — implementation of core/fx_common.h.
 *
 * Manual retain/release, like core/metal_fx.m. The device and queue
 * are created once and owned here; pipelines/libraries are compiled
 * by callers on first use (lazy), never here.
 */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <stdio.h>

#include "fx_common.h"

static id<MTLDevice> g_device = nil;
static id<MTLCommandQueue> g_queue = nil;
static NSRecursiveLock *g_lock = nil; /* created on first use, never released */
static int g_ready = 0;

void fx_common_error(const char *what, const char *detail)
{
    fprintf(stderr, "dotpipe: metal: %s: %s\n",
            what != NULL ? what : "metal",
            detail != NULL ? detail : "?");
}

int fx_common_lock(void)
{
    if (g_lock == nil)
        g_lock = [[NSRecursiveLock alloc] init]; /* once; not released */
    [g_lock lock];
    return 0;
}

void fx_common_unlock(void)
{
    if (g_lock != nil)
        [g_lock unlock];
}

int fx_common_ready(void)
{
    return g_ready && g_device != nil && g_queue != nil;
}

void *fx_common_device(void)
{
    return (void *)g_device;
}

void *fx_common_queue(void)
{
    return (void *)g_queue;
}

int fx_common_init(void)
{
    if (fx_common_lock() != 0)
        return -1;
    if (g_ready) {
        int ok = (g_device != nil && g_queue != nil) ? 0 : -1;
        fx_common_unlock();
        return ok;
    }
    g_device = MTLCreateSystemDefaultDevice();
    if (g_device == nil) {
        fx_common_error("metal", "no system default device");
        fx_common_unlock();
        return -1;
    }
    g_queue = [g_device newCommandQueue];
    if (g_queue == nil) {
        fx_common_error("metal", "command queue creation failed");
        [g_device release];
        g_device = nil;
        fx_common_unlock();
        return -1;
    }
    g_ready = 1;
    fx_common_unlock();
    return 0;
}

void fx_common_shutdown(void)
{
    if (g_lock == nil)
        return; /* never initialised */
    fx_common_lock();
    [g_queue release];  g_queue = nil;
    [g_device release]; g_device = nil;
    g_ready = 0;
    fx_common_unlock();
}

void *fx_common_new_buffer(size_t length)
{
    if (g_device == nil || length == 0)
        return NULL;
    return (void *)[g_device newBufferWithLength:length
                                          options:MTLResourceStorageModeShared];
}

void *fx_common_new_buffer_bytes(const void *bytes, size_t length)
{
    if (g_device == nil || bytes == NULL || length == 0)
        return NULL;
    return (void *)[g_device newBufferWithBytes:bytes length:length
                                         options:MTLResourceStorageModeShared];
}

void *fx_common_buffer_contents(void *buffer)
{
    if (buffer == NULL)
        return NULL;
    return [(id<MTLBuffer>)buffer contents];
}

void fx_common_release(void *object)
{
    if (object != NULL)
        [(id)object release];
}

static const char *err_text(NSError *e)
{
    return e != nil ? [[e localizedDescription] UTF8String] : "?";
}

int fx_common_compile_library(const char *msl, const char *what,
                              void **library_out)
{
    if (msl == NULL || library_out == NULL)
        return -1;
    *library_out = NULL;
    if (g_device == nil) {
        fx_common_error(what, "no Metal device");
        return -1;
    }
    NSError *e = nil;
    MTLCompileOptions *copts = [MTLCompileOptions new];
    copts.languageVersion = MTLLanguageVersion3_1;
    id<MTLLibrary> lib =
        [g_device newLibraryWithSource:@(msl) options:copts error:&e];
    [copts release];
    if (lib == nil) {
        fx_common_error(what, err_text(e));
        return -1;
    }
    *library_out = (void *)lib;
    return 0;
}

int fx_common_make_pipeline(void *library, const char *kernel_name,
                            void **pipeline_out)
{
    if (library == NULL || kernel_name == NULL || pipeline_out == NULL)
        return -1;
    *pipeline_out = NULL;
    if (g_device == nil) {
        fx_common_error(kernel_name, "no Metal device");
        return -1;
    }
    NSError *e = nil;
    id<MTLFunction> f = [(id<MTLLibrary>)library newFunctionWithName:@(kernel_name)];
    if (f == nil) {
        fx_common_error(kernel_name, "function not found");
        return -1;
    }
    id<MTLComputePipelineState> pipe =
        [g_device newComputePipelineStateWithFunction:f error:&e];
    [f release];
    if (pipe == nil) {
        fx_common_error(kernel_name, err_text(e));
        return -1;
    }
    *pipeline_out = (void *)pipe;
    return 0;
}

int fx_common_compile_pipeline(const char *msl, const char *kernel_name,
                               const char *what, void **pipeline_out)
{
    if (pipeline_out == NULL)
        return -1;
    *pipeline_out = NULL;
    void *library = NULL;
    if (fx_common_compile_library(msl, what, &library) != 0)
        return -1;
    int rc = fx_common_make_pipeline(library, kernel_name, pipeline_out);
    fx_common_release(library);
    return rc;
}

void *fx_common_command_buffer(void *queue)
{
    if (queue == NULL)
        return NULL;
    return (void *)[(id<MTLCommandQueue>)queue commandBuffer];
}

void *fx_common_compute_encoder(void *command_buffer)
{
    if (command_buffer == NULL)
        return NULL;
    return (void *)[(id<MTLCommandBuffer>)command_buffer computeCommandEncoder];
}

void fx_common_end_encoding(void *encoder)
{
    if (encoder != NULL)
        [(id<MTLComputeCommandEncoder>)encoder endEncoding];
}

void fx_common_dispatch_1d(void *encoder, unsigned int count,
                           unsigned int threads_per_group)
{
    if (encoder == NULL || count == 0)
        return;
    if (threads_per_group == 0)
        threads_per_group = 256;
    [(id<MTLComputeCommandEncoder>)encoder
        dispatchThreadgroups:MTLSizeMake((count + threads_per_group - 1) / threads_per_group, 1, 1)
        threadsPerThreadgroup:MTLSizeMake(threads_per_group, 1, 1)];
}

int fx_common_commit_wait(void *command_buffer)
{
    if (command_buffer == NULL)
        return -1;
    id<MTLCommandBuffer> cb = (id<MTLCommandBuffer>)command_buffer;
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.error != nil) {
        fx_common_error("command buffer", err_text(cb.error));
        return -1;
    }
    return cb.status == MTLCommandBufferStatusCompleted ? 0 : -1;
}
