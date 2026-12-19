// Link the production adapter but use local stand-ins for both system
// centers. The runner must never claim the machine's real media keys.
#import "../src/media_controls.m"
#include <assert.h>

typedef MPRemoteCommandHandlerStatus (^Receiver)(MPRemoteCommandEvent *);

@interface TestCommand : NSObject
@property(nonatomic, getter=isEnabled) BOOL enabled;
@property(nonatomic, strong) NSArray *preferredIntervals;
@property(nonatomic, copy) Receiver receive;
@property(nonatomic) MPSeekCommandEventType type;
@property(nonatomic) BOOL reject;
@end
@implementation TestCommand
- (id)addTargetWithHandler:(Receiver)handler {
    assert(self.receive == nil);
    if (self.reject) return nil;
    self.receive = handler;
    return self;
}
- (void)removeTarget:(id)token {
    assert(token == self);
    self.receive = nil;
}
@end

@interface TestCenter : NSObject
@property(nonatomic, strong) TestCommand *playCommand, *pauseCommand;
@property(nonatomic, strong) TestCommand *togglePlayPauseCommand;
@property(nonatomic, strong) TestCommand *skipBackwardCommand, *skipForwardCommand;
@property(nonatomic, strong) TestCommand *seekBackwardCommand, *seekForwardCommand;
@property(nonatomic, strong) NSDictionary *nowPlayingInfo;
@property(nonatomic) MPNowPlayingPlaybackState playbackState;
@end
@implementation TestCenter
@end

static int count, last;
static void receive(int action) {
    ++count;
    last = action;
}

int main(void) {
    @autoreleasepool {
        TestCenter *center = [TestCenter new];
        center.playCommand = [TestCommand new];
        center.pauseCommand = [TestCommand new];
        center.togglePlayPauseCommand = [TestCommand new];
        center.skipBackwardCommand = [TestCommand new];
        center.skipForwardCommand = [TestCommand new];
        center.seekBackwardCommand = [TestCommand new];
        center.seekForwardCommand = [TestCommand new];
        center.skipBackwardCommand.preferredIntervals = @[@15];
        GCRemoteSession *owner = current = [GCRemoteSession new];
        center.pauseCommand.reject = YES;
        assert(![owner start:(id)center info:(id)center send:receive]);
        assert(!center.playCommand.enabled && center.playCommand.receive == nil);
        assert([center.skipBackwardCommand.preferredIntervals isEqual:@[@15]]);
        center.pauseCommand.reject = NO;
        assert([owner start:(id)center info:(id)center send:receive]);
        void *handle = (__bridge_retained void *)owner;
        gc_media_update(handle, false, false);
        assert(center.playbackState == MPNowPlayingPlaybackStatePlaying);
        assert(center.playCommand.enabled);
        assert(!center.skipForwardCommand.enabled);
        assert(center.skipForwardCommand.receive(nil) ==
               MPRemoteCommandHandlerStatusCommandFailed);
        assert(count == 0);
        gc_media_update(handle, true, true);
        assert(center.playbackState == MPNowPlayingPlaybackStatePaused);
        assert(center.nowPlayingInfo.count == 3);
        assert([center.nowPlayingInfo[MPMediaItemPropertyTitle]
                isEqualToString:@"Guidecast"]);
        assert([center.skipBackwardCommand.preferredIntervals isEqual:@[@10]]);
        assert([center.skipForwardCommand.preferredIntervals isEqual:@[@10]]);

        int expected = 0;
        for (TestCommand *command in (NSArray *)owner.commands) {
            assert(command.enabled);
            command.type = MPSeekCommandEventTypeBeginSeeking;
            assert(command.receive((id)command) == MPRemoteCommandHandlerStatusSuccess);
            expected++;
            assert(count == expected && last == expected);
            if (command == center.seekForwardCommand || command == center.seekBackwardCommand) {
                command.type = MPSeekCommandEventTypeEndSeeking;
                assert(command.receive((id)command) == MPRemoteCommandHandlerStatusSuccess);
                expected++;
                assert(count == expected && last == expected);
            }
        }
        assert(expected == 9);
        Receiver stale = center.playCommand.receive;
        gc_media_close(handle);
        assert(center.nowPlayingInfo == nil);
        assert(center.playbackState == MPNowPlayingPlaybackStateStopped);
        for (TestCommand *command in (NSArray *)owner.commands)
            assert(command.receive == nil && !command.enabled);
        assert([center.skipBackwardCommand.preferredIntervals isEqual:@[@15]]);
        assert(stale(nil) == MPRemoteCommandHandlerStatusCommandFailed);
        assert(count == 9);
    }
    return 0;
}
