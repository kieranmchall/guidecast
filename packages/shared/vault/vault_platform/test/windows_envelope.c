// CI-only, built separately from the application. Use a unique synthetic
// target, never enumerate credentials or print native details.
#include "../src/windows_credentials.c"
#include <objbase.h>
#include <string.h>

static BOOL absent(LPCWSTR target) {
    PCREDENTIALW record = NULL;
    if (!CredReadW(target, CRED_TYPE_GENERIC, 0, &record))
        return GetLastError() == ERROR_NOT_FOUND;
    CredFree(record);
    return FALSE;
}

static void release(DATA_BLOB *blob) {
    if (blob->pbData) {
        SecureZeroMemory(blob->pbData, blob->cbData);
        LocalFree(blob->pbData);
    }
}

int main(void) {
    GUID id;
    WCHAR unique[40], slot[80], target[512], wrong[512];
    BYTE sample[] = "synthetic Windows storage fixture";
    DWORD length = sizeof(sample);
    PCREDENTIALW record = NULL;
    DATA_BLOB encrypted = {0}, entropy = {0}, decoded = {0}, other = {0};
    int result = 1;

    if (FAILED(CoCreateGuid(&id)) ||
        !StringFromGUID2(&id, unique, ARRAYSIZE(unique)) ||
        FAILED(StringCchPrintfW(slot, ARRAYSIZE(slot), L"test/%s", unique)) ||
        user_target(slot, target, ARRAYSIZE(target)) != ERROR_SUCCESS ||
        FAILED(StringCchPrintfW(wrong, ARRAYSIZE(wrong), L"%s/other", target)) ||
        !absent(target)) return 1;

    if (gc_windows_credential(slot, 1, sample, &length) != ERROR_SUCCESS)
        return 1;
    if (!CredReadW(target, CRED_TYPE_GENERIC, 0, &record) ||
        record->Type != CRED_TYPE_GENERIC ||
        record->Persist != CRED_PERSIST_LOCAL_MACHINE ||
        !record->CredentialBlob || record->CredentialBlobSize <= sizeof(sample))
        goto cleanup;

    encrypted.pbData = record->CredentialBlob;
    encrypted.cbData = record->CredentialBlobSize;
    entropy.pbData = (BYTE *)target;
    entropy.cbData = (DWORD)(wcslen(target) * sizeof(WCHAR));
    if (!CryptUnprotectData(&encrypted, NULL, &entropy, NULL, NULL,
                            CRYPTPROTECT_UI_FORBIDDEN, &decoded) ||
        decoded.cbData != sizeof(sample) ||
        memcmp(decoded.pbData, sample, sizeof(sample))) goto cleanup;

    // Change only the target entropy. No second credential is read or created.
    entropy.pbData = (BYTE *)wrong;
    entropy.cbData = (DWORD)(wcslen(wrong) * sizeof(WCHAR));
    if (CryptUnprotectData(&encrypted, NULL, &entropy, NULL, NULL,
                           CRYPTPROTECT_UI_FORBIDDEN, &other)) goto cleanup;
    result = 0;
cleanup:
    release(&decoded);
    release(&other);
    if (record) CredFree(record);
    if (gc_windows_credential(slot, 2, sample, &length) != ERROR_SUCCESS ||
        !absent(target)) result = 1;
    return result;
}
