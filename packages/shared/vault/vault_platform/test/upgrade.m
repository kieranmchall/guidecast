// Disposable runner only. Each launch is a new process. The login item
// lives on a separate temporary keychain, never the viewer's default one.
#import <Foundation/Foundation.h>
#import <Security/Security.h>

enum Boundary { none, loginItem, privateOpen, privateUnlock, privateItem };
static enum Boundary target, last;
static OSStatus injected, observed;
static BOOL unsafeUI;
static Boolean loginUI;
static const char *fixture;

#ifndef CHANGED_BUILD
// The restored A tests an initially interactive login session without ever
// allowing Security.framework to present UI. B uses the real APIs throughout.
static BOOL simulateUI;
static Boolean logicalUI;
static OSStatus getInteraction(Boolean *enabled) {
    OSStatus status = SecKeychainGetUserInteractionAllowed(enabled);
    if (status) return status;
    if (*enabled) {
        unsafeUI = YES;
        return errSecInteractionNotAllowed;
    }
    if (simulateUI) *enabled = logicalUI;
    return errSecSuccess;
}

static OSStatus setInteraction(Boolean enabled) {
    if (!simulateUI) {
        if (!enabled) return SecKeychainSetUserInteractionAllowed(false);
        unsafeUI = YES;
        return errSecInteractionNotAllowed;
    }
    logicalUI = enabled;
    return errSecSuccess;
}
#define SecKeychainGetUserInteractionAllowed getInteraction
#define SecKeychainSetUserInteractionAllowed setInteraction
#endif

static OSStatus step(enum Boundary op) {
    last = op;
    Boolean enabled = true;
    if (SecKeychainGetUserInteractionAllowed(&enabled) != errSecSuccess ||
        enabled != (op == loginItem ? loginUI : false)) {
        unsafeUI = YES;
        return errSecInteractionNotAllowed;
    }
    return op == target ? injected : errSecSuccess;
}

static OSStatus lookup(SecKeychainRef chain, UInt32 n, const char *label,
                       UInt32 m, const char *account, UInt32 *size, void **data,
                       SecKeychainItemRef *item) {
    OSStatus status = step(strcmp(label, "guidecast.local.unlock.v1") == 0
                           ? loginItem : privateItem);
    if (status) return status;
    observed = SecKeychainFindGenericPassword(chain, n, label, m, account, size, data, item);
    return observed;
}

static OSStatus openPrivate(const char *path, SecKeychainRef *chain) {
    OSStatus status = step(privateOpen);
    if (status) return status;
    observed = SecKeychainOpen(path, chain);
    if (observed) return observed;
    // Even a trusted relaunch must be able to reopen a locked file.
    return SecKeychainLock(*chain);
}

static OSStatus unlockPrivate(SecKeychainRef chain, UInt32 length,
                              const void *bytes, Boolean supplied) {
    OSStatus status = step(privateUnlock);
    if (status) return status;
    observed = SecKeychainUnlock(chain, length, bytes, supplied);
    return observed;
}

static OSStatus loginFixture(SecKeychainRef *chain) {
    return SecKeychainOpen(fixture, chain);
}

#define SecKeychainCopyDefault loginFixture
#define SecKeychainFindGenericPassword lookup
#define SecKeychainOpen openPrivate
#define SecKeychainUnlock unlockPrivate
#import "../src/keychain.m"

static const char *category(void) {
    switch (last) {
        case loginItem: return "login-item";
        case privateOpen: return "private-open";
        case privateUnlock: return "private-unlock";
        case privateItem: return "private-item";
        default: return "setup";
    }
}

static BOOL attempt(const char *account, const char *slot, int action, int expected,
                    enum Boundary boundary, OSStatus status) {
    last = none;
    target = boundary;
    injected = status;
    uint8_t value = action == 1 ? slot[0] : 0;
    UInt32 length = sizeof(value);
    Boolean before, after;
    if (SecKeychainGetUserInteractionAllowed(&before)) return NO;
    loginUI = before;
    int result = guidecast_vault(account, action, slot, &value, &length, sizeof(value));
    if (SecKeychainGetUserInteractionAllowed(&after) || before != after || unsafeUI ||
        result != expected || (target && last != target) ||
        (action == 0 && expected == ok && value != slot[0])) {
        fprintf(stderr, "vault regression at %s\n", category());
        return NO;
    }
    return YES;
}

#ifdef CHANGED_BUILD
// B is read-only. Only attribute an access failure when the native call
// itself returned that status and the adapter failed closed consistently.
static BOOL inspectUpdate(const char *account) {
    for (NSString *slot in @[@"login", @"guide", @"verifier", @"subtitles"]) {
        last = none;
        observed = errSecSuccess;
        uint8_t value = 0;
        UInt32 length = sizeof(value);
        int result = guidecast_vault(account, 0, slot.UTF8String, &value, &length, sizeof(value));
        Boolean enabled = true;
        if (unsafeUI || SecKeychainGetUserInteractionAllowed(&enabled) || enabled)
            return NO;
        if (result == ok) {
            if (observed || last != privateItem || length != 1 || value != slot.UTF8String[0])
                return NO;
            continue;
        }
        if (value || last == none) return NO;
        if (result == inaccessible && observed == errSecInteractionNotAllowed)
            printf("interaction-required %s\n", category());
        else if (result == denied && classify(observed) == denied)
            printf("denied %s\n", category());
        else
            return NO;
        return YES;
    }
    puts("opened private-item");
    return YES;
}
#else
static BOOL launch(const char *account, NSString *stage) {
    simulateUI = [stage isEqual:@"upgrade"] || [stage isEqual:@"cleanup"];
    logicalUI = simulateUI;
    if ([stage isEqual:@"cleanup"])
        return attempt(account, "login", 3, ok, none, 0);
    for (NSString *slot in @[@"login", @"guide", @"verifier", @"subtitles"]) {
        if ([stage isEqual:@"save"] &&
            !attempt(account, slot.UTF8String, 1, ok, none, 0)) return NO;
        if (!attempt(account, slot.UTF8String, 0, ok, none, 0)) return NO;
    }
    if (![stage isEqual:@"upgrade"]) return YES;
    // Model a changed identity at each ACL boundary. No signing or ACL edits.
    if (!attempt(account, "login", 0, denied, loginItem, errSecUserCanceled) ||
        !attempt(account, "login", 0, inaccessible, loginItem, errSecItemNotFound) ||
        !attempt(account, "login", 0, denied, loginItem, errSecAuthFailed) ||
        !attempt(account, "login", 0, inaccessible, privateOpen, errSecInteractionNotAllowed) ||
        !attempt(account, "login", 0, inaccessible, privateUnlock, errSecInteractionNotAllowed) ||
        !attempt(account, "login", 0, denied, privateItem, errSecAuthFailed) ||
        !attempt(account, "login", 0, inaccessible, privateItem, errSecInteractionNotAllowed))
        return NO;
    // Repeat with real, disabled interaction and no logical override.
    if (!logicalUI) return NO;
    simulateUI = NO;
    for (NSString *slot in @[@"login", @"guide", @"verifier", @"subtitles"])
        if (!attempt(account, slot.UTF8String, 0, ok, none, 0)) return NO;
    return attempt(account, "login", 3, cleanupRequired, privateOpen, errSecInteractionNotAllowed)
        && attempt(account, "login", 0, cleanupRequired, none, 0) && last == none
        && attempt(account, "login", 1, cleanupRequired, none, 0) && last == none;
}

static BOOL child(NSString *executable, NSString *stage, NSString *account, NSString *path) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:executable];
    task.arguments = @[stage, account, path];
    if (![task launchAndReturnError:NULL]) return NO;
    [task waitUntilExit];
    return task.terminationStatus == 0;
}

// Both builds run from one disposable location. The controller stays
// outside it, so A can perform cleanup even after a failed B launch.
static BOOL exercise(NSString *name, NSString *path) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *a = NSProcessInfo.processInfo.arguments.firstObject;
    NSString *b = [a stringByAppendingString:@".next"];
    NSString *subject = [a stringByAppendingPathExtension:NSUUID.UUID.UUIDString];
    if (![files copyItemAtPath:a toPath:subject error:nil]) return NO;
    BOOL saved = child(subject, @"save", name, path) &&
                 child(subject, @"relaunch", name, path);
    BOOL replaced = saved && !rename(b.fileSystemRepresentation, subject.fileSystemRepresentation);
    BOOL checked = replaced && child(subject, @"inspect", name, path);
    BOOL restored = !replaced || ([files removeItemAtPath:subject error:nil] &&
                                   [files copyItemAtPath:a toPath:subject error:nil]);
    // Reopen every slot with A before running the interrupted reset tests.
    BOOL recovered = saved && restored && child(subject, @"upgrade", name, path);
    BOOL cleaned = child(restored ? subject : a, @"cleanup", name, path);
    return checked && recovered && cleaned;
}
#undef SecKeychainGetUserInteractionAllowed
#undef SecKeychainSetUserInteractionAllowed
#endif

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (SecKeychainSetUserInteractionAllowed(false)) return 1;
#ifdef CHANGED_BUILD
        if (argc != 4 || strcmp(argv[1], "inspect")) return 1;
        fixture = argv[3];
        return inspectUpdate(argv[2]) ? 0 : 1;
#else
        if (argc == 4) {
            fixture = argv[3];
            NSString *stage = [NSString stringWithUTF8String:argv[1]];
            if ([stage isEqual:@"inspect"]) return 1;
            return launch(argv[2], stage) ? 0 : 1;
        }
        if (argc != 1) return 1;
        NSString *name = [[NSUUID.UUID.UUIDString lowercaseString]
                          stringByReplacingOccurrencesOfString:@"-" withString:@""];
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                          [name stringByAppendingString:@".keychain"]];
        SecKeychainRef synthetic = NULL;
        uint8_t random[32];
        if (SecRandomCopyBytes(kSecRandomDefault, sizeof(random), random)) return 1;
        OSStatus status = SecKeychainCreate(path.fileSystemRepresentation, sizeof(random),
                                            random, false, NULL, &synthetic);
        memset_s(random, sizeof(random), 0, sizeof(random));
        if (status) return 1;
        BOOL passed = exercise(name, path);
        status = SecKeychainDelete(synthetic);
        CFRelease(synthetic);
        return passed && !status ? 0 : 1;
#endif
    }
}
