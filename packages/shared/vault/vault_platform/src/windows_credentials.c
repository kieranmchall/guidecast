// Windows Credential Manager plus an independent current-user DPAPI envelope.
// No raw secret goes to CredWrite. Copying a blob even to another user's
// Credential Manager or a different target must fail to decrypt.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <sddl.h>
#include <strsafe.h>
#include <wincred.h>
#include <wincrypt.h>

// The only missing result is an absent WinCred target. Capture the native
// status before any cleanup, without propagating exception text or identifiers.
static DWORD target_error(void) {
    const DWORD error = GetLastError();
    return error == ERROR_NOT_FOUND ? MAXDWORD : error;
}

static DWORD user_target(LPCWSTR slot, LPWSTR target, size_t capacity) {
    HANDLE token = NULL;
    LPWSTR sid = NULL;
    DWORD needed = 0, result = ERROR_SUCCESS;
    union {
        TOKEN_USER user;
        BYTE buffer[sizeof(TOKEN_USER) + SECURITY_MAX_SID_SIZE];
    } current;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token))
        return GetLastError();
    if (!GetTokenInformation(token, TokenUser, &current, sizeof(current), &needed) ||
        !ConvertSidToStringSidW(current.user.User.Sid, &sid)) {
        result = GetLastError();
    } else {
        if (FAILED(StringCchPrintfW(target, capacity, L"Guidecast.v1/%s/%s", sid, slot)))
            result = ERROR_INVALID_PARAMETER;
        LocalFree(sid);
    }
    CloseHandle(token);
    return result;
}

__declspec(dllexport) DWORD gc_windows_credential(
    LPCWSTR slot, DWORD action, BYTE *bytes, DWORD *length) {
    WCHAR target[512];
    CREDENTIALW item = {0};
    PCREDENTIALW saved = NULL;
    DATA_BLOB input = {0}, output = {0}, context = {0};
    DWORD result = user_target(slot, target, ARRAYSIZE(target));
    if (result != ERROR_SUCCESS) return result;
    context.pbData = (BYTE *)target;
    context.cbData = (DWORD)(wcslen(target) * sizeof(WCHAR));

    // CRED_PERSIST_LOCAL_MACHINE is WinCred's *same user*, same computer,
    // subsequent logon sessions setting. It never grants other users access.
    // https://learn.microsoft.com/windows/win32/api/wincred/ns-wincred-credentialw
    // DPAPI uses its default user scope only, with interactive UI disabled.
    switch (action) {
    case 0:
        if (!CredReadW(target, CRED_TYPE_GENERIC, 0, &saved))
            return target_error();
        if (saved->Persist != CRED_PERSIST_LOCAL_MACHINE ||
            !saved->CredentialBlob || !saved->CredentialBlobSize) {
            result = ERROR_INVALID_DATA;
            break;
        }
        input.pbData = saved->CredentialBlob;
        input.cbData = saved->CredentialBlobSize;
        if (!CryptUnprotectData(&input, NULL, &context, NULL, NULL,
                                CRYPTPROTECT_UI_FORBIDDEN, &output)) {
            // A present, unreadable item can never mean missing.
            result = GetLastError();
        } else if (output.cbData == 0 || output.cbData > *length) {
            result = ERROR_INVALID_DATA;
        } else {
            *length = output.cbData;
            CopyMemory(bytes, output.pbData, *length);
        }
        break;
    case 1:
        input.pbData = bytes;
        input.cbData = *length;
        if (!CryptProtectData(&input, NULL, &context, NULL, NULL,
                              CRYPTPROTECT_UI_FORBIDDEN, &output)) {
            result = GetLastError();
            break;
        }
        if (output.cbData > CRED_MAX_CREDENTIAL_BLOB_SIZE) {
            result = ERROR_INVALID_DATA;
            break;
        }
        item.Type = CRED_TYPE_GENERIC;
        item.TargetName = target;
        item.Persist = CRED_PERSIST_LOCAL_MACHINE;
        item.CredentialBlob = output.pbData;
        item.CredentialBlobSize = output.cbData;
        if (!CredWriteW(&item, 0)) result = GetLastError();
        break;
    case 2:
        if (!CredDeleteW(target, CRED_TYPE_GENERIC, 0)) result = target_error();
        break;
    default:
        result = ERROR_INVALID_PARAMETER;
    }
    if (output.pbData) {
        SecureZeroMemory(output.pbData, output.cbData);
        LocalFree(output.pbData);
    }
    if (saved) CredFree(saved);
    return result;
}
