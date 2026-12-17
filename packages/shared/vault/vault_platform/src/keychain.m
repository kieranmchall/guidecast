#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <sys/stat.h>
#import <pthread.h>

// Use a dedicated local macOS Keychain so its entire database can be excluded
// from automatic backups. Only its random unlock key lives in the default
// Keychain. No credential or provider identifier appears in item attributes.
static const char service[] = "guidecast.local.unlock.v1";
static const char entries[] = "guidecast.local.secret.v1";

enum Result { ok, missing, inaccessible, denied, failed, cleanupRequired };

static int classify(OSStatus status) {
    switch (status) {
        case errSecSuccess: return ok;
        case errSecItemNotFound: return missing;
        case errSecNotAvailable:
        case errSecInteractionNotAllowed:
        case errSecNoDefaultKeychain:
        case errSecNoSuchKeychain: return inaccessible;
        case errSecAuthFailed:
        case errSecUserCanceled:
        case errSecMissingEntitlement: return denied;
        default: return failed;
    }
}

static OSStatus find(SecKeychainRef chain, const char *label, const char *account,
                     UInt32 *length, void **data, SecKeychainItemRef *item) {
    return SecKeychainFindGenericPassword(chain, (UInt32)strlen(label), label,
        (UInt32)strlen(account), account, length, data, item);
}

static OSStatus add(SecKeychainRef chain, const char *label, const char *account,
                    UInt32 length, const void *data) {
    return SecKeychainAddGenericPassword(chain, (UInt32)strlen(label), label,
        (UInt32)strlen(account), account, length, data, NULL);
}

static OSStatus removeItem(SecKeychainRef chain, const char *label, const char *account) {
    SecKeychainItemRef item = NULL;
    OSStatus status = find(chain, label, account, NULL, NULL, &item);
    if (status == errSecSuccess) {
        status = SecKeychainItemDelete(item);
        CFRelease(item);
    }
    return status == errSecItemNotFound ? errSecSuccess : status;
}

static void releaseBytes(void *bytes, UInt32 length) {
    if (bytes) {
        memset_s(bytes, length, 0, length);
        SecKeychainItemFreeContent(NULL, bytes);
    }
}

// File keychains can ask for their generated password even after an
// explicit unlock (for example when an item ACL requires interaction).
// Keep normal login-keychain authorisation. Never enable UI that was off.
static int silencePrivateStore(BOOL *restore) {
    Boolean allowed = false;
    if (SecKeychainGetUserInteractionAllowed(&allowed) != errSecSuccess)
        return inaccessible;
    if (allowed) {
        if (SecKeychainSetUserInteractionAllowed(false) != errSecSuccess)
            return inaccessible;
        *restore = YES;
    }
    return ok;
}

static int restoreInteraction(BOOL *restore) {
    if (!*restore) return ok;
    if (SecKeychainSetUserInteractionAllowed(true) != errSecSuccess)
        return inaccessible;
    *restore = NO;
    return ok;
}

// Never create a new key for an existing store. An absent or inaccessible
// unlock key is a recovery condition, not an empty account.
static int openStore(NSURL *path, SecKeychainRef login, const char *account,
                     BOOL create, SecKeychainRef *chain, BOOL *restore) {
    UInt32 length = 0;
    void *bytes = NULL;
    OSStatus status = find(login, service, account, &length, &bytes, NULL);
    if (status == errSecItemNotFound && create) {
        uint8_t key[32];
        status = SecRandomCopyBytes(kSecRandomDefault, sizeof(key), key);
        if (status == errSecSuccess)
            status = add(login, service, account, sizeof(key), key);
        memset_s(key, sizeof(key), 0, sizeof(key));
        if (status == errSecSuccess)
            status = find(login, service, account, &length, &bytes, NULL);
    }
    if (status == errSecSuccess && length != 32) status = errSecDecode;
    if (status == errSecSuccess && silencePrivateStore(restore) != ok)
        status = errSecInteractionNotAllowed;
    if (status == errSecSuccess) {
        if (create) {
            status = SecKeychainCreate(path.fileSystemRepresentation, length, bytes,
                                       false, NULL, chain);
        } else {
            status = SecKeychainOpen(path.fileSystemRepresentation, chain);
            if (status == errSecSuccess)
                status = SecKeychainUnlock(*chain, length, bytes, true);
        }
    }
    releaseBytes(bytes, length);
    return status == errSecItemNotFound ? inaccessible : classify(status);
}

static int accessSlot(SecKeychainRef chain, const char *slot, int action,
                      uint8_t *buffer, UInt32 *size, UInt32 capacity) {
    if (action == 2) return classify(removeItem(chain, entries, slot));
    if (action == 1) {
        SecKeychainItemRef item = NULL;
        OSStatus status = find(chain, entries, slot, NULL, NULL, &item);
        if (status == errSecItemNotFound)
            return classify(add(chain, entries, slot, *size, buffer));
        if (status == errSecSuccess) {
            // A single Keychain update leaves the old value intact on failure.
            status = SecKeychainItemModifyAttributesAndData(item, NULL, *size, buffer);
            CFRelease(item);
        }
        return classify(status);
    }
    void *bytes = NULL;
    UInt32 length = 0;
    OSStatus status = find(chain, entries, slot, &length, &bytes, NULL);
    if (status == errSecSuccess) {
        if (!length || length > capacity) status = errSecDecode;
        else {
            memcpy(buffer, bytes, length);
            *size = length;
        }
    }
    releaseBytes(bytes, length);
    return classify(status);
}

static int exists(NSURL *url) {
    struct stat info;
    if (lstat(url.fileSystemRepresentation, &info) == 0)
        return S_ISREG(info.st_mode) ? 1 : -1;
    return errno == ENOENT ? 0 : -1;
}

static int perform(NSString *account, int action, const char *slot,
                   uint8_t *buffer, UInt32 *size, UInt32 capacity, BOOL *restore) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *base = [files URLForDirectory:NSApplicationSupportDirectory
                                inDomain:NSUserDomainMask appropriateForURL:nil
                                  create:YES error:nil];
    NSURL *directory = [base URLByAppendingPathComponent:@"Guidecast/Vault" isDirectory:YES];
    if (![files createDirectoryAtURL:directory withIntermediateDirectories:YES
                           attributes:@{NSFilePosixPermissions: @0700} error:nil])
        return inaccessible;
    NSURL *marker = [directory URLByAppendingPathComponent:
                      [account stringByAppendingString:@".pending"]];
    if (action == 3) {
        if (![[NSData data] writeToURL:marker options:NSDataWritingAtomic error:nil])
            return cleanupRequired;
    } else if (exists(marker) != 0) {
        return cleanupRequired;
    }

    NSURL *path = [directory URLByAppendingPathComponent:
                    [account stringByAppendingString:@".keychain"]];
    // macOS appends "-db" when creating modern file-based keychains.
    int modern = exists([directory URLByAppendingPathComponent:
                         [account stringByAppendingString:@".keychain-db"]]);
    int legacy = exists(path);
    if (modern < 0 || legacy < 0 || (modern && legacy)) return inaccessible;
    BOOL present = modern || legacy;
    if (action != 3) {
        NSNumber *excluded = nil;
        if (![directory setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil] ||
            ![directory getResourceValue:&excluded forKey:NSURLIsExcludedFromBackupKey error:nil] ||
            !excluded.boolValue) return inaccessible;
    }
    SecKeychainRef login = NULL, chain = NULL;
    int result = classify(SecKeychainCopyDefault(&login));
    if (result != ok) return result;
    const char *identifier = account.UTF8String;
    if (action == 3) {
        if (present) {
            result = silencePrivateStore(restore);
            if (result == ok)
                result = classify(SecKeychainOpen(path.fileSystemRepresentation, &chain));
            if (result == ok) result = classify(SecKeychainDelete(chain));
        }
        // Login-item deletion may require ordinary user authorisation.
        if (result == ok) result = restoreInteraction(restore);
        if (result == ok) result = classify(removeItem(login, service, identifier));
        if (result == ok && ![files removeItemAtURL:marker error:nil])
            result = cleanupRequired;
    } else if (!present && action != 1) {
        result = action == 2 ? ok : missing;
    } else {
        result = openStore(path, login, identifier, !present, &chain, restore);
        if (result == ok) result = accessSlot(chain, slot, action, buffer, size, capacity);
    }
    if (chain) CFRelease(chain);
    CFRelease(login);
    return result;
}

__attribute__((visibility("default")))
int guidecast_vault(const char *account, int action, const char *slot,
                    uint8_t *buffer, UInt32 *size, UInt32 capacity) {
    @autoreleasepool {
        // This setting is shared by Security.framework. Serialize across
        // isolates and restore on every exit, including Objective-C errors.
        static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
        if (pthread_mutex_lock(&lock) != 0)
            return action == 3 ? cleanupRequired : inaccessible;
        BOOL restore = NO;
        int result = failed;
        @try {
            result = perform([NSString stringWithUTF8String:account], action,
                             slot, buffer, size, capacity, &restore);
        } @catch (NSException *exception) {
            result = failed;
        } @finally {
            if (restoreInteraction(&restore) != ok)
                result = inaccessible;
            pthread_mutex_unlock(&lock);
        }
        return action == 3 && result != ok ? cleanupRequired : result;
    }
}
