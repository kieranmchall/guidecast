// Remote Command Center owns system media events, including when another
// app is key. No key monitors, window activation or media metadata.
#import <AppKit/AppKit.h>
#import <MediaPlayer/MediaPlayer.h>
#include <stdbool.h>

#define GC_MEDIA_API __attribute__((visibility("default")))
typedef void (*GCRemoteAction)(int);
enum {
    GCPlay = 1, GCPause, GCToggle, GCSkipBack, GCSkipForward,
    GCBeginBack, GCEndBack, GCBeginForward, GCEndForward
};

@interface GCRemoteSession : NSObject
@property(nonatomic) GCRemoteAction send;
@property(nonatomic) BOOL seekable;
@property(nonatomic, strong) MPNowPlayingInfoCenter *info;
@property(nonatomic, strong) NSArray<MPRemoteCommand *> *commands;
@property(nonatomic, strong) NSMutableArray *tokens;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *enabled;
@property(nonatomic, strong) NSArray<NSNumber *> *backIntervals;
@property(nonatomic, strong) NSArray<NSNumber *> *forwardIntervals;
@end

static GCRemoteSession *current;

@implementation GCRemoteSession
- (BOOL)start:(MPRemoteCommandCenter *)center
         info:(MPNowPlayingInfoCenter *)info send:(GCRemoteAction)send {
    if (!center || !info) return NO;
    self.send = send;
    self.info = info;
    self.commands = @[center.playCommand, center.pauseCommand,
                      center.togglePlayPauseCommand, center.skipBackwardCommand,
                      center.skipForwardCommand, center.seekBackwardCommand,
                      center.seekForwardCommand];
    self.tokens = [NSMutableArray array];
    self.enabled = [NSMutableArray array];
    self.backIntervals = center.skipBackwardCommand.preferredIntervals;
    self.forwardIntervals = center.skipForwardCommand.preferredIntervals;
    center.skipBackwardCommand.preferredIntervals = @[@10];
    center.skipForwardCommand.preferredIntervals = @[@10];
    __weak GCRemoteSession *weakSession = self;
    const int actions[] = {GCPlay, GCPause, GCToggle, GCSkipBack,
                           GCSkipForward, GCBeginBack, GCBeginForward};
    for (NSUInteger i = 0; i < self.commands.count; ++i) {
        MPRemoteCommand *command = self.commands[i];
        int action = actions[i];
        [self.enabled addObject:@(command.enabled)];
        command.enabled = action < GCSkipBack;
        id token = [command addTargetWithHandler:^MPRemoteCommandHandlerStatus(
            MPRemoteCommandEvent *event) {
            GCRemoteSession *session = weakSession;
            int code = action;
            if (code == GCBeginBack || code == GCBeginForward) {
                MPSeekCommandEvent *seek = (MPSeekCommandEvent *)event;
                if (seek.type == MPSeekCommandEventTypeEndSeeking) code++;
            }
            // The system may deliver callbacks on a different queue. The
            // Dart listener posts asynchronously, without waiting for the UI.
            @synchronized(session) {
                if (!session.send || (code >= GCSkipBack && !session.seekable))
                    return MPRemoteCommandHandlerStatusCommandFailed;
                session.send(code);
            }
            return MPRemoteCommandHandlerStatusSuccess;
        }];
        if (!token) {
            [self stop];
            return NO;
        }
        [self.tokens addObject:token];
    }
    return YES;
}

- (void)updatePaused:(BOOL)paused seekable:(BOOL)seekable {
    @synchronized(self) { self.seekable = seekable; }
    for (NSUInteger i = 3; i < self.commands.count; ++i)
        self.commands[i].enabled = seekable;
    self.info.nowPlayingInfo = @{
        MPMediaItemPropertyTitle: @"Guidecast",
        MPNowPlayingInfoPropertyMediaType: @(MPNowPlayingInfoMediaTypeVideo),
        MPNowPlayingInfoPropertyPlaybackRate: paused ? @0.0 : @1.0
    };
    self.info.playbackState = paused ? MPNowPlayingPlaybackStatePaused
                                     : MPNowPlayingPlaybackStatePlaying;
}

- (void)stop {
    // Once this lock is released no native callback can reach the listener,
    // including a handler queued before we removed its registration.
    @synchronized(self) { self.send = NULL; }
    for (NSUInteger i = 0; i < self.commands.count; ++i) {
        MPRemoteCommand *command = self.commands[i];
        if (i < self.tokens.count) [command removeTarget:self.tokens[i]];
        if (i < self.enabled.count) command.enabled = self.enabled[i].boolValue;
    }
    ((MPSkipIntervalCommand *)self.commands[3]).preferredIntervals = self.backIntervals;
    ((MPSkipIntervalCommand *)self.commands[4]).preferredIntervals = self.forwardIntervals;
    self.info.playbackState = MPNowPlayingPlaybackStateStopped;
    self.info.nowPlayingInfo = nil;
}
@end

static void on_main(dispatch_block_t task) {
    if (NSThread.isMainThread) task();
    else dispatch_sync(dispatch_get_main_queue(), task);
}

// Null arguments probe the linked asset without accessing either system center.
GC_MEDIA_API void *gc_media_open(GCRemoteAction send) {
    if (!send) return NULL;
    __block GCRemoteSession *owner = nil;
    on_main(^{
        if (!NSApp) return;
        [current stop];
        current = nil;
        GCRemoteSession *candidate = [GCRemoteSession new];
        if ([candidate start:MPRemoteCommandCenter.sharedCommandCenter
                        info:MPNowPlayingInfoCenter.defaultCenter send:send]) {
            current = owner = candidate;
        }
    });
    return (__bridge_retained void *)owner;
}

GC_MEDIA_API void gc_media_update(void *handle, bool paused, bool seekable) {
    if (!handle) return;
    GCRemoteSession *owner = (__bridge GCRemoteSession *)handle;
    on_main(^{
        if (owner == current) [owner updatePaused:paused seekable:seekable];
    });
}

GC_MEDIA_API void gc_media_close(void *handle) {
    if (!handle) return;
    GCRemoteSession *owner = (__bridge_transfer GCRemoteSession *)handle;
    on_main(^{
        if (owner != current) return;
        [owner stop];
        current = nil;
    });
}
