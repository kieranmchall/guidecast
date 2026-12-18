#import <Cocoa/Cocoa.h>
#import <FlutterMacOS/FlutterMacOS.h>
@interface GuidecastDelegate : FlutterAppDelegate
@property(nonatomic, strong) NSWindow *window;
@end
@implementation GuidecastDelegate
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
    return YES;
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    if (![[NSFileManager defaultManager] fileExistsAtPath:@"/opt/homebrew/opt/mpv/lib/libmpv.2.dylib"]) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Guidecast Nightly needs mpv (MAC-MPV-MISSING)";
        alert.informativeText = @"Install the Apple silicon Homebrew package with “brew install mpv”, then open Guidecast Nightly again.";
        [alert runModal];
        [NSApp terminate:nil];
        return;
    }
    NSMenu *bar = [NSMenu new];
    NSMenuItem *appMenu = [bar addItemWithTitle:@"Guidecast" action:nil keyEquivalent:@""];
    appMenu.submenu = [[NSMenu alloc] initWithTitle:@"Guidecast"];
    [appMenu.submenu addItemWithTitle:@"Hide Guidecast" action:@selector(hide:) keyEquivalent:@"h"];
    [appMenu.submenu addItemWithTitle:@"Quit Guidecast" action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenuItem *edit = [bar addItemWithTitle:@"Edit" action:nil keyEquivalent:@""];
    edit.submenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [edit.submenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit.submenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit.submenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit.submenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    NSApp.mainMenu = bar;
    NSRect frame = NSScreen.mainScreen.visibleFrame;
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
        NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable;
    self.window = [[NSWindow alloc] initWithContentRect:frame
                                             styleMask:style
                                               backing:NSBackingStoreBuffered
                                                 defer:NO];
    self.window.releasedWhenClosed = NO;
    self.window.title = @"Guidecast Nightly";
    self.mainFlutterWindow = self.window;
    NSString *path = [NSBundle.mainBundle.privateFrameworksPath
        stringByAppendingPathComponent:@"App.framework"];
    FlutterDartProject *project = [[FlutterDartProject alloc]
        initWithPrecompiledDartBundle:[NSBundle bundleWithPath:path]];
    self.window.contentViewController = [[FlutterViewController alloc] initWithProject:project];
    [self.window setFrame:frame display:NO];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
@end
int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        static GuidecastDelegate *delegate;
        delegate = [GuidecastDelegate new];
        app.delegate = delegate;
        [app run];
        (void)delegate;
    }
    return 0;
}
