// Exercise the production IOSurface handoff without a window, GL or Flutter.
// The producer's pixel writes, final update and registry are stand-ins.
#include <assert.h>
#include <mpv/render.h>
#import <Foundation/Foundation.h>

static int skipped;
static BOOL queued_update = YES, disconnected, freed;
static void fake_disconnect(mpv_render_context *context, mpv_render_update_fn callback,
                            void *cookie) {
    assert(!NSThread.isMainThread && !callback && !cookie && !disconnected);
    disconnected = YES;
}
static void release_context(mpv_render_context *context) {
    assert(!NSThread.isMainThread && disconnected && !freed);
    freed = YES;
}

static uint64_t final_update(mpv_render_context *context) {
    assert(!NSThread.isMainThread);
    if (context) assert(disconnected && !freed);
    return queued_update ? MPV_RENDER_UPDATE_FRAME : 0;
}

static int fake_skip(mpv_render_context *context, mpv_render_param *params) {
    assert(!NSThread.isMainThread);
    int skip = 0, block = 1;
    for (; params->type; ++params) {
        if (params->type == MPV_RENDER_PARAM_SKIP_RENDERING) skip = *(int *)params->data;
        else if (params->type == MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME)
            block = *(int *)params->data;
        else assert(0);
    }
    if (context) assert(disconnected && !freed);
    assert(skip && !block);
    skipped++;
    return 0;
}

#define mpv_render_context_set_update_callback fake_disconnect
#define mpv_render_context_free release_context
#define mpv_render_context_update final_update
#define mpv_render_context_render fake_skip
#import "../src/presentation.m"

@interface TestRegistry : NSObject <GCRegistry>
@property(nonatomic, strong) NSObject *registered;
@property(nonatomic) int notifications;
@end

@implementation TestRegistry
- (int64_t)registerTexture:(NSObject *)texture {
    assert(NSThread.isMainThread && !_registered);
    _registered = texture;
    return 42;
}
- (void)textureFrameAvailable:(int64_t)name {
    assert(NSThread.isMainThread && _registered && name == 42);
    _notifications++;
}
- (void)unregisterTexture:(int64_t)name {
    assert(NSThread.isMainThread && _registered && name == 42);
    _registered = nil;
}
@end

// Run up to a marker behind all queued notifications. No timing assumptions
// about when the platform thread normally catches up with the producer.
static void drain_notifications(void) {
    __block BOOL reached = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        reached = YES;
        CFRunLoopStop(CFRunLoopGetMain());
    });
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 5, false);
    assert(reached);
}

enum { HD_WIDTH = 1920, UHD_WIDTH = 3840 };

static void produce(GCPresenter *p, int width, uint32_t stamp) {
    CVPixelBufferRef pixel = NULL;
    assert(acquire(p, width, width * 9 / 16, &pixel) == kCVReturnSuccess);
    assert(CVPixelBufferGetIOSurface(pixel));
    assert(CVPixelBufferLockBaseAddress(pixel, 0) == kCVReturnSuccess);
    *(uint32_t *)CVPixelBufferGetBaseAddress(pixel) = stamp;
    assert(CVPixelBufferUnlockBaseAddress(pixel, 0) == kCVReturnSuccess);
    publish_frame(p, pixel);
    CVPixelBufferRelease(pixel);
}

static void check_pixel(CVPixelBufferRef pixel, int width, uint32_t stamp) {
    assert(pixel && CVPixelBufferGetWidth(pixel) == width);
    assert(CVPixelBufferGetHeight(pixel) == width * 9 / 16);
    CVPixelBufferLockFlags flags = kCVPixelBufferLock_ReadOnly;
    assert(CVPixelBufferLockBaseAddress(pixel, flags) == kCVReturnSuccess);
    assert(*(uint32_t *)CVPixelBufferGetBaseAddress(pixel) == stamp);
    assert(CVPixelBufferUnlockBaseAddress(pixel, flags) == kCVReturnSuccess);
}

// Stall the platform thread through a burst. The renderer must finish
// without waiting for the registry, and without queuing every update.
static void burst(GCPresenter *p, uint32_t start) {
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            for (uint32_t i = 0; i < 500; ++i) produce(p, HD_WIDTH, start + i);
        }
        dispatch_semaphore_signal(finished);
    });
    assert(dispatch_semaphore_wait(finished, dispatch_time(DISPATCH_TIME_NOW,
        5 * NSEC_PER_SEC)) == 0);
}

// An active decoder still needs one nonblocking skip per update while all
// four surfaces are held. Releasing the oldest surface between stalls must
// allow fresh pictures through and restart the starvation deadline.
static void slow_consumer(void) {
    TestRegistry *registry = [TestRegistry new];
    GCPresenter *p = [GCPresenter new];
    p->registry = registry;
    p->texture = [GCTexture new];
    p->name = [registry registerTexture:p->texture];
    p->wake = dispatch_semaphore_create(0);
    void *state = (__bridge void *)p;
    CVPixelBufferRef held[4];
    for (int i = 0; i < 4; ++i) {
        produce(p, UHD_WIDTH, i);
        held[i] = [p->texture copyPixelBuffer];
    }
    p->hasPicture = YES;
    drain_notifications();
    assert(registry.notifications == 1 && gc_gpu_consumed(state) == 4);

    // Simulate 50 updates per second without sleeping. Each stall lasts
    // less than three seconds, but the sequence crosses that deadline.
    for (int round = 0; round < 8; ++round) {
        int before = skipped;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            @autoreleasepool {
                for (int i = 0; i < 50; ++i) {
                    int dropped = target(p, UHD_WIDTH, 2160, NO, YES);
                    assert(dropped == 0 && skipped == before + i + 1);
                    uint64_t tick = round * 51 + i;
                    finish_draw(p, dropped, YES, tick * 20 * NSEC_PER_MSEC);
                    assert(p->retry && atomic_load(&p->completion) == 0);
                }
            }
            dispatch_semaphore_signal(done);
        });
        assert(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW,
            5 * NSEC_PER_SEC)) == 0);
        drain_notifications();
        assert(registry.notifications == round + 1);
        int slot = round % 4;
        check_pixel(held[slot], UHD_WIDTH, round);
        CVPixelBufferRelease(held[slot]);
        produce(p, UHD_WIDTH, round + 4);
        finish_draw(p, GC_GPU, YES, 0);
        int fresh = 0;
        assert(gc_gpu_draw(state, UHD_WIDTH, 2160, &fresh, 0) == 1 && fresh && !p->retry);
        drain_notifications();
        assert(registry.notifications == round + 2);
        held[slot] = [p->texture copyPixelBuffer];
        check_pixel(held[slot], UHD_WIDTH, round + 4);
        assert(gc_gpu_consumed(state) == round + 5);
    }
    for (int i = 0; i < 4; ++i) CVPixelBufferRelease(held[i]);
    [registry unregisterTexture:p->name];
}

static void sustained_pressure(void) {
    GCPresenter *p = [GCPresenter new];
    p->wake = dispatch_semaphore_create(0);
    void *state = (__bridge void *)p;
    int fresh = 0;
    const uint64_t start = 7 * NSEC_PER_SEC;
    // Even a dropped first update must not wait forever for another.
    finish_draw(p, 0, YES, start);
    assert(!p->hasPicture && needs_draw(p, NO, NO));
    assert(next_wake(p) != DISPATCH_TIME_FOREVER);
    finish_draw(p, 0, YES, start + 3 * NSEC_PER_SEC - 1);
    assert(atomic_load(&p->completion) == 0 && p->retry);
    finish_draw(p, 0, YES, start + 3 * NSEC_PER_SEC);
    assert(!p->retry && next_wake(p) == DISPATCH_TIME_FOREVER);
    // Leave the surface failure latched for the existing software handoff.
    assert(gc_gpu_draw(state, 1920, 1080, &fresh, 0) == GC_NO_TARGET);
    assert(gc_gpu_draw(state, 1920, 1080, &fresh, 0) == GC_NO_TARGET);
    assert(!fresh && !p->hasPicture);
}

// Stop can arrive before the first resize. The worker must still wake
// and service the renderer, without notifying the registry or publishing.
static void drain_before_resize(void) {
    TestRegistry *registry = [TestRegistry new];
    GCPresenter *p = [GCPresenter new];
    p->registry = registry;
    p->texture = [GCTexture new];
    p->name = [registry registerTexture:p->texture];
    p->wake = dispatch_semaphore_create(0);
    produce(p, HD_WIDTH, 1);
    gc_gpu_drain((__bridge void *)p);
    assert(atomic_load(&p->draining) && !atomic_load(&p->stopped));
    drain_notifications();
    assert(registry.notifications == 0);
    dispatch_semaphore_t served = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        assert(dispatch_semaphore_wait(p->wake, DISPATCH_TIME_NOW) == 0);
        render_next(p);
        dispatch_semaphore_signal(served);
    });
    assert(dispatch_semaphore_wait(served, dispatch_time(DISPATCH_TIME_NOW,
        5 * NSEC_PER_SEC)) == 0);
    assert(skipped == 1 && atomic_load(&p->completion) == 0);
    [registry unregisterTexture:p->name];
}

// Inject an active output failure. Pending video must be acknowledged
// exactly once before detach, with no publication or loss of the cause.
static void check_detach(int completion, BOOL queued, int expectedSkips) {
    GCPresenter *p = [GCPresenter new];
    p->render = (mpv_render_context *)&skipped;
    atomic_store(&p->completion, completion);
    atomic_store(&p->stopped, true);
    queued_update = queued;
    disconnected = freed = NO;
    int before = skipped;
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        detach_renderer(p);
        dispatch_semaphore_signal(finished);
    });
    assert(dispatch_semaphore_wait(finished, dispatch_time(DISPATCH_TIME_NOW,
        5 * NSEC_PER_SEC)) == 0);
    assert(freed && !p->render && skipped == before + expectedSkips);
    assert(atomic_load(&p->completion) == completion && !atomic_load(&p->notification));
}

int main(void) {
    @autoreleasepool {
        sustained_pressure();
        drain_before_resize();
        check_detach(GC_NO_TARGET, YES, 1);
        check_detach(GC_RENDER_FAILED, YES, 1);
        check_detach(GC_RENDER_FAILED, NO, 0);
        // Normal Stop has its own drain, never issue an extra skip.
        check_detach(DRAWN, YES, 0);
        slow_consumer();
        TestRegistry *registry = [TestRegistry new];
        GCPresenter *p = [GCPresenter new];
        p->registry = registry;
        p->texture = [GCTexture new];
        p->name = [registry registerTexture:p->texture];
        p->wake = dispatch_semaphore_create(0);
        p->done = dispatch_semaphore_create(0);
        void *state = (__bridge_retained void *)p;

        // Repeated libmpv updates while the renderer is busy yield one wake.
        for (int i = 0; i < 500; ++i) request_frame(state);
        assert(dispatch_semaphore_wait(p->wake, DISPATCH_TIME_NOW) == 0);
        assert(dispatch_semaphore_wait(p->wake, DISPATCH_TIME_NOW) != 0);

        burst(p, 1);
        assert(registry.notifications == 0);
        drain_notifications();
        assert(registry.notifications == 1);
        burst(p, 501);
        drain_notifications();
        assert(registry.notifications == 2);
        // Flutter missed the first burst. Only its first read of the newest
        // buffer counts, never a notification or a repeat raster request.
        assert(gc_gpu_consumed(state) == 0);
        CVPixelBufferRef held[4];
        held[0] = [p->texture copyPixelBuffer];
        check_pixel(held[0], HD_WIDTH, 1000);
        CVPixelBufferRef repeat = [p->texture copyPixelBuffer];
        check_pixel(repeat, HD_WIDTH, 1000);
        CVPixelBufferRelease(repeat);
        assert(gc_gpu_consumed(state) == 1);

        // Retain four different surfaces as a slow compositor might. The
        // pool must refuse a fifth and resume when one surface is released.
        for (int i = 1; i < 4; ++i) {
            produce(p, HD_WIDTH, 1000 + i);
            held[i] = [p->texture copyPixelBuffer];
            check_pixel(held[i], HD_WIDTH, 1000 + i);
        }
        CVPixelBufferRef extra = NULL;
        assert(acquire(p, HD_WIDTH, 1080, &extra) == kCVReturnWouldExceedAllocationThreshold);
        assert(gc_gpu_consumed(state) == 4);
        // A paused resize can be the last redraw. With no decoder update
        // this attempt needs neither GL nor an mpv skip on an exhausted pool.
        p->hasPicture = YES;
        assert(!needs_draw(p, NO, NO) && needs_draw(p, NO, YES));
        int dropped = target(p, HD_WIDTH, 1080, NO, NO);
        assert(dropped == 0);
        finish_draw(p, dropped, NO, 0);
        assert(needs_draw(p, NO, NO) && next_wake(p) != DISPATCH_TIME_FOREVER);
        assert(atomic_load(&p->completion) == 0);
        CVPixelBufferRelease(held[1]);
        produce(p, HD_WIDTH, 1004);
        finish_draw(p, GC_GPU, NO, 0);
        assert(!needs_draw(p, NO, NO) && next_wake(p) == DISPATCH_TIME_FOREVER);
        int fresh = 1;
        assert(gc_gpu_draw(state, HD_WIDTH, 1080, &fresh, 0) == 1);
        assert(!fresh && gc_gpu_draw(state, HD_WIDTH, 1080, &fresh, 0) == 0);
        CVPixelBufferRef recovered = [p->texture copyPixelBuffer];
        check_pixel(recovered, HD_WIDTH, 1004);
        CVPixelBufferRelease(recovered);
        assert(gc_gpu_consumed(state) == 5);
        CVPixelBufferRelease(held[2]);
        CVPixelBufferRelease(held[3]);
        drain_notifications();
        assert(registry.notifications == 3);

        // Resize with an old frame retained and close before the platform
        // can deliver the new notification. No renderer thread remains.
        produce(p, UHD_WIDTH, 1005);
        CVPixelBufferRef resized = [p->texture copyPixelBuffer];
        assert(gc_gpu_consumed(state) == 6);
        dispatch_semaphore_signal(p->done);
        gc_gpu_close(state);
        assert(!registry.registered);
        drain_notifications();
        assert(registry.notifications == 3 && p->name == 0);
        p = nil;
        check_pixel(held[0], HD_WIDTH, 1000);
        check_pixel(resized, UHD_WIDTH, 1005);
        CVPixelBufferRelease(held[0]);
        CVPixelBufferRelease(resized);
    }
    return 0;
}
