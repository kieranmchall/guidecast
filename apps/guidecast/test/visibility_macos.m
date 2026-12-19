// Disposable window-session probe for the macOS runner. Observe only our
// windows. The second instance activates itself, never another application.
#import <Cocoa/Cocoa.h>

static NSWindow *window;
static NSTask *cover;
static double started;
static int count;

static void later(double delay, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), block);
}

static void sample(const char *event) {
  if (++count > 96) exit(2);
  printf("%d %s %d %d %d %d\n",
         (int)((NSProcessInfo.processInfo.systemUptime - started) * 1000), event,
         [NSApp isActive], [window isKeyWindow],
         !!(NSApp.occlusionState & NSApplicationOcclusionStateVisible),
         !!(window.occlusionState & NSWindowOcclusionStateVisible));
  fflush(stdout);
}

static void observe(NSString *name, id object, const char *event) {
  [NSNotificationCenter.defaultCenter addObserverForName:name object:object
      queue:nil usingBlock:^(NSNotification *note) { sample(event); }];
}

static void activate(void) {
  [window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    [NSApplication sharedApplication];
    if (!NSScreen.mainScreen || ![NSApp setActivationPolicy:NSApplicationActivationPolicyRegular]) {
      return 77;
    }
    started = NSProcessInfo.processInfo.systemUptime;
    NSRect screen = NSScreen.mainScreen.visibleFrame;
    NSRect frame = NSMakeRect(NSMidX(screen) - 200, NSMidY(screen) - 120, 400, 240);
    window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
    if (argc == 2) {
      // A second process gives up the foreground by exiting. Keep the
      // window on the same desktop and uncover before returning focus.
      NSRect partial = NSOffsetRect(window.frame, 220, 0);
      NSRect full = NSInsetRect(window.frame, -48, -48);
      [window setFrame:partial display:YES];
      later(0, ^{ activate(); });
      later(1.0, ^{ [window setFrame:full display:YES]; });
      later(2.0, ^{ [window setFrame:partial display:YES]; });
      later(3.0, ^{ exit(0); });
    } else {
      observe(NSApplicationWillResignActiveNotification, NSApp, "resign");
      observe(NSApplicationWillBecomeActiveNotification, NSApp, "activate");
      observe(NSApplicationDidChangeOcclusionStateNotification, NSApp, "occlusion");
      observe(NSWindowDidBecomeKeyNotification, window, "key");
      observe(NSWindowDidResignKeyNotification, window, "blur");
      observe(NSWindowDidChangeOcclusionStateNotification, window, "visibility");
      observe(NSWindowDidEnterFullScreenNotification, window, "entered");
      observe(NSWindowDidExitFullScreenNotification, window, "exited");
      later(0, ^{ activate(); });
      later(0.6, ^{
        sample("before");
        cover = [NSTask new];
        cover.executableURL = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments.firstObject];
        cover.arguments = @[@"cover"];
        cover.terminationHandler = ^(NSTask *task) {
          later(0, ^{
            if (task.terminationStatus != 0) exit(3);
            activate();
            later(0.6, ^{
              sample("returned");
              [window toggleFullScreen:nil];
            });
            later(2.6, ^{
              if (window.styleMask & NSWindowStyleMaskFullScreen) [window toggleFullScreen:nil];
            });
            later(4.6, ^{ sample("end"); exit(0); });
          });
        };
        if (![cover launchAndReturnError:NULL]) exit(4);
      });
      later(14, ^{ exit(5); });
    }
    [NSApp run];
    return 6;
  }
}
