// libmpv renders directly into an IOSurface. Flutter imports that same
// surface as a Metal texture. No readback or per-frame Dart allocation.
#define GL_SILENCE_DEPRECATION
#import <AppKit/AppKit.h>
#import <CoreVideo/CoreVideo.h>
#import <OpenGL/OpenGL.h>
#import <OpenGL/CGLIOSurface.h>
#import <OpenGL/gl3.h>
#include <dlfcn.h>
#include <stdatomic.h>
#include <time.h>
#include <mpv/render_gl.h>
#include "presentation.h"

// Keep the native asset usable from the standalone Dart verifier, which
// doesn't link FlutterMacOS. These are FlutterTextureRegistry selectors.
@protocol GCRegistry
- (int64_t)registerTexture:(NSObject *)texture;
- (void)textureFrameAvailable:(int64_t)texture;
- (void)unregisterTexture:(int64_t)texture;
@end
@protocol GCController
- (id<GCRegistry>)engine;
@end

// The registry owns this object. It never owns a player or a GL context.
// A retained pixel buffer can outlive stop, a retune, or a pool resize.
@interface GCTexture : NSObject
@property(nonatomic, assign) CVPixelBufferRef latest;
@property(nonatomic) int64_t consumed;
@property(nonatomic) BOOL pending;
@end
@implementation GCTexture
- (void)publish:(CVPixelBufferRef)buffer {
    @synchronized(self) {
        CVPixelBufferRelease(_latest);
        _latest = CVPixelBufferRetain(buffer);
        _pending = YES;
    }
}
- (CVPixelBufferRef)copyPixelBuffer {
    @synchronized(self) {
        if (_pending) _consumed++;
        _pending = NO;
        return CVPixelBufferRetain(_latest);
    }
}
- (void)dealloc { CVPixelBufferRelease(_latest); }
@end

@interface GCPresenter : NSObject {
@public
    // Bind the context once on one thread for its entire lifetime, including
    // setup failures and destruction. A GCD queue may switch threads.
    dispatch_semaphore_t ready, wake, done;
    atomic_bool requested;
    int setup;
    atomic_uint_fast64_t size;
    atomic_bool resizeRequested;
    // Only the render thread reads or writes these.
    BOOL hasPicture, retry;
    uint64_t pressureStart;
    atomic_int completion;
    atomic_bool draining, stopped;
    atomic_bool notification;
    CGLContextObj gl;
    mpv_render_context *render;
    CVPixelBufferPoolRef pool;
    int width, height;
    int64_t name;
    GCTexture *texture;
    id<GCRegistry> registry;
}
@end

// The single-window host owns exactly one Flutter engine. Never register
// against an arbitrary engine if a host has multiple Flutter views.
static id<GCRegistry> find_registry(void) {
    Class controller = NSClassFromString(@"FlutterViewController");
    if (!controller || !NSApp) return nil;
    id<GCRegistry> engine = nil;
    for (NSWindow *window in NSApp.windows) {
        id view = window.contentViewController;
        if (![view isKindOfClass:controller]) continue;
        id<GCRegistry> candidate = [(id<GCController>)view engine];
        if (engine && engine != candidate) return nil;
        engine = candidate;
    }
    return engine;
}

static void platform(dispatch_block_t block) {
    if (NSThread.isMainThread) block();
    else dispatch_sync(dispatch_get_main_queue(), block);
}

@implementation GCPresenter
- (void)dealloc {
    // The worker has already detached libmpv while GL was current.
    if (gl) CGLReleaseContext(gl);
    if (pool) CVPixelBufferPoolRelease(pool);
}
@end

static void *resolve(void *unused, const char *symbol) {
    return dlsym(RTLD_DEFAULT, symbol);
}

// The producer, Flutter's most recent frame and the compositor can hold
// buffers simultaneously. Drop excess frames instead of growing a queue.
static CVReturn acquire(GCPresenter *p, int w, int h, CVPixelBufferRef *pixel) {
    if (!p->pool || p->width != w || p->height != h) {
        NSDictionary *attributes = @{
            (id)kCVPixelBufferWidthKey: @(w),
            (id)kCVPixelBufferHeightKey: @(h),
            (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
            (id)kCVPixelBufferMetalCompatibilityKey: @YES,
            (id)kCVPixelBufferOpenGLCompatibilityKey: @YES,
        };
        if (p->pool) CVPixelBufferPoolRelease(p->pool);
        p->pool = NULL;
        CVReturn status = CVPixelBufferPoolCreate(NULL, NULL,
            (__bridge CFDictionaryRef)attributes, &p->pool);
        if (status != kCVReturnSuccess) return status;
        p->width = w;
        p->height = h;
    }
    NSDictionary *limit = @{(id)kCVPixelBufferPoolAllocationThresholdKey: @4};
    return CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(NULL, p->pool,
        (__bridge CFDictionaryRef)limit, pixel);
}

static void publish_frame(GCPresenter *p, CVPixelBufferRef pixel) {
    [p->texture publish:pixel];
    if (!atomic_exchange(&p->notification, true)) {
        // Never wait for the platform thread. It can be waiting for
        // this renderer during stop. The texture always retains the latest frame.
        __weak GCPresenter *weak = p;
        dispatch_async(dispatch_get_main_queue(), ^{
            GCPresenter *active = weak;
            if (!active || atomic_load(&active->stopped) || atomic_load(&active->draining)) return;
            atomic_store(&active->notification, false);
            [active->registry textureFrameAvailable:active->name];
        });
    }
}

static int target(GCPresenter *p, int w, int h, BOOL probe, BOOL updated) {
    CVPixelBufferRef pixel = NULL;
    CVReturn status = acquire(p, w, h, &pixel);
    int block = 0;
    if (status == kCVReturnWouldExceedAllocationThreshold && !probe) {
        // A retry without an mpv update owes no frame to the decoder.
        if (!updated) return 0;
        int skip = 1;
        mpv_render_param drop[] = {
            {MPV_RENDER_PARAM_SKIP_RENDERING, &skip},
            {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {0}
        };
        return mpv_render_context_render(p->render, drop) < 0 ? GC_RENDER_FAILED : 0;
    }
    if (status != kCVReturnSuccess) return GC_NO_TARGET;
    GLuint fbo = 0, tex = 0;
    glGenFramebuffers(1, &fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glGenTextures(1, &tex);
    glBindTexture(GL_TEXTURE_RECTANGLE, tex);
    glTexParameteri(GL_TEXTURE_RECTANGLE, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_RECTANGLE, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    CGLError err = CGLTexImageIOSurface2D(p->gl, GL_TEXTURE_RECTANGLE, GL_RGBA,
        w, h, GL_BGRA, GL_UNSIGNED_INT_8_8_8_8_REV, CVPixelBufferGetIOSurface(pixel), 0);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                           GL_TEXTURE_RECTANGLE, tex, 0);
    glBindTexture(GL_TEXTURE_RECTANGLE, 0);
    int result = GC_NO_TARGET;
    if (!err && fbo && tex && glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE) {
        mpv_opengl_fbo output = {(int)fbo, w, h, GL_RGBA8};
        mpv_render_param params[] = {
            {MPV_RENDER_PARAM_OPENGL_FBO, &output},
            {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {0}
        };
        result = probe || mpv_render_context_render(p->render, params) >= 0
            ? GC_GPU : GC_RENDER_FAILED;
        // The IOSurface crosses APIs. Complete writes before Metal samples it.
        // A wedged GPU must not keep Stop waiting in glFinish. Poll a
        // bounded fence and never publish an unfinished surface.
        GLsync fence = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
        BOOL complete = NO;
        if (fence) {
            for (int i = 0; i < 50 && !atomic_load(&p->stopped); ++i) {
                GLenum wait = glClientWaitSync(fence, GL_SYNC_FLUSH_COMMANDS_BIT, 5000000);
                if (wait == GL_ALREADY_SIGNALED || wait == GL_CONDITION_SATISFIED) {
                    complete = YES;
                    break;
                }
                if (wait == GL_WAIT_FAILED) break;
            }
            glDeleteSync(fence);
        }
        if (!complete) result = GC_RENDER_FAILED;
    }
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    glDeleteFramebuffers(1, &fbo);
    glDeleteTextures(1, &tex);
    if (!probe && result == GC_GPU) publish_frame(p, pixel);
    CVPixelBufferRelease(pixel);
    return result;
}

static void request_frame(void *cookie) {
    GCPresenter *p = (__bridge GCPresenter *)cookie;
    if (!atomic_exchange(&p->requested, true)) dispatch_semaphore_signal(p->wake);
}

enum { DRAWN = 1, FRESH = 2 };

// A dropped draw may be the last one before pause. Keep one outstanding
// redraw, never an extra surface. A new frame, a resize or Stop can wake
// the thread earlier. No timer runs while the pool is healthy.
static BOOL needs_draw(GCPresenter *p, BOOL updated, BOOL resize) {
    return updated || p->retry || (resize && p->hasPicture);
}

static dispatch_time_t next_wake(GCPresenter *p) {
    return p->retry ? dispatch_time(DISPATCH_TIME_NOW, 33 * NSEC_PER_MSEC)
                    : DISPATCH_TIME_FOREVER;
}

static void finish_draw(GCPresenter *p, int result, BOOL fresh, uint64_t now) {
    if (!result) {
        if (!p->retry) p->pressureStart = now;
        p->retry = YES;
        if (now - p->pressureStart < 3 * NSEC_PER_SEC) return;
        // Every acquisition failed. Use the existing same-input handoff.
        result = GC_NO_TARGET;
    }
    p->retry = NO;
    if (result < 0) {
        atomic_store(&p->completion, result);
        return;
    }
    if (fresh) p->hasPicture = YES;
    atomic_fetch_or(&p->completion, fresh ? (DRAWN | FRESH) : DRAWN);
}

static void render_next(GCPresenter *p) {
    @autoreleasepool {
        if (atomic_load(&p->stopped)) return;
        if (atomic_load(&p->draining)) {
            // Keep servicing the video output on the current GL context,
            // even before the host has supplied its first surface size.
            p->retry = NO;
            gc_discard_update(p->render);
            return;
        }
        BOOL resize = atomic_exchange(&p->resizeRequested, false);
        uint64_t size = atomic_load(&p->size);
        if (!size || atomic_load(&p->completion) < 0) return;
        BOOL updated = (mpv_render_context_update(p->render) & MPV_RENDER_UPDATE_FRAME) != 0;
        if (needs_draw(p, updated, resize)) {
            mpv_render_frame_info frame = {0};
            mpv_render_param info = {MPV_RENDER_PARAM_NEXT_FRAME_INFO, &frame};
            BOOL fresh = updated && mpv_render_context_get_info(p->render, info) >= 0 &&
                (frame.flags & MPV_RENDER_FRAME_INFO_PRESENT) &&
                !(frame.flags & (MPV_RENDER_FRAME_INFO_REDRAW | MPV_RENDER_FRAME_INFO_REPEAT));
            int result = target(p, (int)(size >> 32), (int)(uint32_t)size, NO, updated);
            finish_draw(p, result, fresh, result ? 0 : clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
        }
    }
}

static void detach_renderer(GCPresenter *p) {
    mpv_render_context_set_update_callback(p->render, NULL, NULL);
    // A failed target can leave the video thread waiting for a draw.
    // Acknowledge it here while GL is current. The software handoff
    // joins this thread and must keep the same input running.
    if (atomic_load(&p->completion) < 0) gc_discard_update(p->render);
    mpv_render_context_free(p->render);
    p->render = NULL;
}

static void run_renderer(GCPresenter *p, mpv_handle *mpv) {
    @autoreleasepool {
        int status = GC_NO_GL;
        if (CGLSetCurrentContext(p->gl) == kCGLNoError) {
            status = target(p, 16, 16, YES, NO);
            if (status == GC_GPU) {
                mpv_opengl_init_params init = {.get_proc_address = resolve};
                mpv_render_param params[] = {
                    {MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_OPENGL},
                    {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &init}, {0}
                };
                if (mpv_render_context_create(&p->render, mpv, params) < 0) {
                    status = GC_NO_RENDERER;
                } else {
                    mpv_render_context_set_update_callback(p->render, request_frame,
                                                           (__bridge void *)p);
                }
            }
        }
        p->setup = status;
        dispatch_semaphore_signal(p->ready);
        if (status == GC_GPU) {
            while (!atomic_load(&p->stopped)) {
                if (dispatch_semaphore_wait(p->wake, next_wake(p)) == 0)
                    atomic_store(&p->requested, false);
                render_next(p);
            }
            detach_renderer(p);
        }
        CGLSetCurrentContext(NULL);
        dispatch_semaphore_signal(p->done);
    }
}

static void stop_renderer(GCPresenter *p) {
    atomic_store(&p->stopped, true);
    dispatch_semaphore_signal(p->wake);
    // The renderer never calls the platform thread synchronously. The core
    // and callback cookie must remain alive until the renderer is detached.
    dispatch_semaphore_wait(p->done, DISPATCH_TIME_FOREVER);
}

int gc_gpu_open(mpv_handle *mpv, void **state) {
    @autoreleasepool {
        // Flutter desktop tests and CLI tools can have no Cocoa host.
        if (!NSApp || !NSClassFromString(@"FlutterViewController")) return GC_NO_REGISTRY;
        GCPresenter *p = [GCPresenter new];
        platform(^{ p->registry = find_registry(); });
        if (!p->registry) return GC_NO_REGISTRY;
        CGLPixelFormatAttribute attributes[] = {
            kCGLPFAAccelerated, kCGLPFAOpenGLProfile,
            (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core, 0
        };
        CGLPixelFormatObj format = NULL;
        GLint count = 0;
        if (CGLChoosePixelFormat(attributes, &format, &count) || !format) return GC_NO_GL;
        CGLError err = CGLCreateContext(format, NULL, &p->gl);
        CGLReleasePixelFormat(format);
        if (err || !p->gl) return GC_NO_GL;
        p->texture = [GCTexture new];
        p->ready = dispatch_semaphore_create(0);
        p->wake = dispatch_semaphore_create(0);
        p->done = dispatch_semaphore_create(0);
        [NSThread detachNewThreadWithBlock:^{ run_renderer(p, mpv); }];
        dispatch_semaphore_wait(p->ready, DISPATCH_TIME_FOREVER);
        if (p->setup != GC_GPU) {
            stop_renderer(p);
            return p->setup;
        }
        platform(^{ p->name = [p->registry registerTexture:p->texture]; });
        if (!p->name) {
            stop_renderer(p);
            return GC_NO_TEXTURE;
        }
        *state = (__bridge_retained void *)p;
        return GC_GPU;
    }
}

// Final stop only. A renderer handoff must keep the current input running.
void gc_gpu_drain(void *state) {
    GCPresenter *p = (__bridge GCPresenter *)state;
    atomic_store(&p->draining, true);
    request_frame(state);
}

void gc_gpu_close(void *state) {
    @autoreleasepool {
        GCPresenter *p = CFBridgingRelease(state);
        stop_renderer(p);
        platform(^{ [p->registry unregisterTexture:p->name]; });
        p->name = 0;
    }
}

int64_t gc_gpu_texture(void *state) {
    return ((__bridge GCPresenter *)state)->name;
}

int64_t gc_gpu_consumed(void *state) {
    GCTexture *texture = ((__bridge GCPresenter *)state)->texture;
    @synchronized(texture) { return texture.consumed; }
}

int gc_gpu_draw(void *state, int width, int height, int *fresh, int resized) {
    GCPresenter *p = (__bridge GCPresenter *)state;
    uint64_t size = ((uint64_t)width << 32) | (uint32_t)height;
    if (atomic_exchange(&p->size, size) != size || resized) {
        atomic_store(&p->resizeRequested, true);
        request_frame(state);
    }
    // Errors stay latched until teardown. Never start another GPU draw
    // while the owner is replacing the renderer with software.
    int result = atomic_load(&p->completion);
    while (result >= 0 && !atomic_compare_exchange_weak(&p->completion, &result, 0)) {}
    if (result < 0) return result;
    *fresh = (result & FRESH) != 0;
    return result & DRAWN;
}
