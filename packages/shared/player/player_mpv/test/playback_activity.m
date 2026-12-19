// Exercise the production token ownership and exact idle-only options with
// a local stand-in. No power assertion or real sleep action is requested.
#import "../src/playback_activity.m"
#include <assert.h>

@interface TestProcess : NSObject
@property(nonatomic) int starts;
@property(nonatomic) int finishes;
@property(nonatomic) BOOL refuse;
@property(nonatomic, weak) id token;
@end

@implementation TestProcess
- (id)beginActivityWithOptions:(NSActivityOptions)options reason:(NSString *)reason {
    assert(options == (NSActivityIdleDisplaySleepDisabled |
                       NSActivityIdleSystemSleepDisabled));
    assert([reason isEqualToString:@"Guidecast video playback"]);
    assert(!self.token);
    self.starts++;
    if (self.refuse) return nil;
    id result = [NSObject new];
    self.token = result;
    return result;
}

- (void)endActivity:(id)token {
    assert(token && self.token == token);
    self.finishes++;
}
@end

int main(void) {
    @autoreleasepool {
        assert(!gc_activity_begin(false));
        gc_activity_end(NULL);
        TestProcess *process = [TestProcess new];
        for (int i = 1; i <= 2; ++i) {
            void *request;
            @autoreleasepool {
                request = begin_playback((id)process);
            }
            @autoreleasepool {
                assert(request && process.token && process.starts == i);
                end_playback((id)process, request);
            }
            assert(!process.token && process.finishes == i);
        }
        process.refuse = YES;
        assert(!begin_playback((id)process));
        end_playback((id)process, NULL);
        assert(process.starts == 3 && process.finishes == 2);
    }
    return 0;
}
