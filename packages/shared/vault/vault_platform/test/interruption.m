// Compile only in the native test executable. Inject failures at the exact
// Security.framework operation without changing the user's Keychain policy.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
static BOOL reject = NO;
#define SecKeychainItemModifyAttributesAndData(...) \
    (reject ? errSecAuthFailed : SecKeychainItemModifyAttributesAndData(__VA_ARGS__))
#define SecKeychainDelete(...) (reject ? errSecInteractionNotAllowed : SecKeychainDelete(__VA_ARGS__))
#import "../src/keychain.m"

int main(void) {
    @autoreleasepool {
        NSString *name = [[NSUUID.UUID.UUIDString lowercaseString]
                          stringByReplacingOccurrencesOfString:@"-" withString:@""];
        uint8_t bytes[] = {1,2,3};
        UInt32 size = sizeof(bytes);
        int result = 1;
        #define call(action) guidecast_vault(name.UTF8String, action, "guide", bytes, &size, sizeof(bytes))
        if (call(1) != ok) goto cleanup;
        reject = YES;
        bytes[0] = 5;
        if (call(1) != denied) goto cleanup;
        if (call(0) != ok || bytes[0] != 1) goto cleanup;
        if (call(3) != cleanupRequired) goto cleanup;
        reject = NO;
        if (call(0) != cleanupRequired || call(1) != cleanupRequired) goto cleanup;
        if (call(3) != ok || call(0) != missing) goto cleanup;
        result = 0;
    cleanup:
        reject = NO;
        return call(3) == ok ? result : 1;
    }
}
