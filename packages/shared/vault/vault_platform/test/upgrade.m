// Disposable runner only. Each launch is a new process. The login item
// lives on a separate temporary keychain, never the viewer's default one.
#import <Foundation/Foundation.h>
#import <Security/Security.h>

enum Boundary { none, loginItem, privateOpen, privateUnlock, privateItem };
static enum Boundary target, last;
static OSStatus injected;
static BOOL unsafeUI;
static Boolean loginUI;
static const char *fixture;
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
    return status ? status : SecKeychainFindGenericPassword(chain, n, label, m,
                                                            account, size, data, item);
}

static OSStatus openPrivate(const char *path, SecKeychainRef *chain) {
    OSStatus status = step(privateOpen);
    if (!status) status = SecKeychainOpen(path, chain);
    // Even a trusted relaunch must be able to reopen a locked file.
    return status ? status : SecKeychainLock(*chain);
}

static OSStatus unlockPrivate(SecKeychainRef chain, UInt32 length,
                              const void *bytes, Boolean supplied) {
    OSStatus status = step(privateUnlock);
    return status ? status : SecKeychainUnlock(chain, length, bytes, supplied);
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
    if (target) printf("simulated refusal at %s\n", category());
    return YES;
}

static BOOL launch(const char *account, NSString *stage) {
    if ([stage isEqual:@"cleanup"])
        return attempt(account, "login", 3, ok, none, 0);
    for (NSString *slot in @[@"login", @"guide", @"verifier"]) {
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
    if (SecKeychainSetUserInteractionAllowed(false)) return NO;
    for (NSString *slot in @[@"login", @"guide", @"verifier"])
        if (!attempt(account, slot.UTF8String, 0, ok, none, 0)) return NO;
    return attempt(account, "login", 3, cleanupRequired, privateOpen, errSecInteractionNotAllowed)
        && attempt(account, "login", 0, cleanupRequired, none, 0) && last == none
        && attempt(account, "login", 1, cleanupRequired, none, 0) && last == none;
}

static BOOL child(NSString *stage, NSString *account, NSString *path) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments.firstObject];
    task.arguments = @[stage, account, path];
    if (![task launchAndReturnError:NULL]) return NO;
    [task waitUntilExit];
    return task.terminationStatus == 0;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc == 4) {
            fixture = argv[3];
            return launch(argv[2], [NSString stringWithUTF8String:argv[1]]) ? 0 : 1;
        }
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
        BOOL passed = child(@"save", name, path) && child(@"relaunch", name, path)
                      && child(@"upgrade", name, path);
        BOOL cleaned = child(@"cleanup", name, path);
        status = SecKeychainDelete(synthetic);
        CFRelease(synthetic);
        return passed && cleaned && !status ? 0 : 1;
    }
}
