// The activity is a scoped request to defer idle sleep only. It does not
// modify power settings, simulate input, wake the Mac or intercept sleep.
#import <Foundation/Foundation.h>
#include <stdbool.h>

#define GC_ACTIVITY_API __attribute__((visibility("default")))

static void *begin_playback(NSProcessInfo *process) {
    id token = [process beginActivityWithOptions:
        NSActivityIdleDisplaySleepDisabled | NSActivityIdleSystemSleepDisabled
        reason:@"Guidecast video playback"];
    return (__bridge_retained void *)token;
}

static void end_playback(NSProcessInfo *process, void *token) {
    if (token) [process endActivity:(__bridge_transfer id)token];
}

GC_ACTIVITY_API void *gc_activity_begin(bool acquire) {
    if (!acquire) return NULL;
    @autoreleasepool {
        return begin_playback(NSProcessInfo.processInfo);
    }
}

GC_ACTIVITY_API void gc_activity_end(void *token) {
    if (!token) return;
    @autoreleasepool {
        end_playback(NSProcessInfo.processInfo, token);
    }
}
