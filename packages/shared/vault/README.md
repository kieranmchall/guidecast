# Credential vault

The host owns one `CredentialVault` per session. Generate a random `VaultAccount` once and retain its opaque ID in account metadata for relaunch. Pass the same ID to `GuidecastSession` for corrections. The account repository authenticates a replacement with the provider before calling `replace`. Each replacement updates one item atomically. Identity switches require the separate confirmed account reset flow. Close obsolete scopes and discard stale results.

Keep all four secret types inside data operations. Pass only sanitised outcomes to application code, state, observers and diagnostics. A missing login requires sign-in. A missing verifier with active locks, denial, inaccessible storage or malformed data requires recovery. Never grant access based on an unsuccessful read. The protection feature supplies a salted slow verifier, never the PIN. The encoded item limit is 64 KiB.

Use `VaultKey.openSubtitles` for a separate OpenSubtitles session. Store only
the issued token and UTC expiry together. Check `isValidAt` with the injected
clock before use. An expired session requires a fresh connection. On
disconnect, await `delete(VaultKey.openSubtitles)` and surface any failure
before reporting success. Account erase uses `clear()` to remove every slot.

## Storage and reset

The macOS build hook uses Dart native assets, Clang, Foundation and Security.framework. The file-based Keychain APIs support the private macOS 12 target without requiring a provisioned access group. macOS has deprecated these APIs. Validate access prompts and upgrades with the packaged Mac app in the installer story. Other platforms report unavailability until their own adapters land.

The default Keychain holds only a random unlock key under an opaque account ID. Credentials live in a dedicated local Keychain under Application Support. The adapter requires the vault directory to be excluded from automatic backup before writing. No iCloud synchronisation, ordinary file, preferences or database fallback is used. Native work runs off the host isolate. Native buffers are cleared on release. Managed strings cannot be reliably zeroed, so keep their lifetime short.

Before requesting a reset the account owner must durably mark the entire account as resetting and withhold its projections. The adapter also writes an empty pending marker before removing the Keychain and unlock key. Interrupted cleanup blocks access until a successful retry. Preserve the account ID until cleanup succeeds, including if the OS cannot write the marker. Closing a session does not erase stored values.

## Verification

Run `./tool/check.sh` at the root. On macOS the platform tests use unique synthetic account IDs in the current user's Keychain, test a second Dart process and check the Time Machine exclusion. The macOS CI job additionally builds `test/interruption.m` to inject denial at the native update and interrupt deletion. The host test injects the fake and exercises the same consumer against the native adapter on Mac. No provider, signing identity or personal login is required.

## Reopening after a Mac update

A normal login-keychain authorisation can occur while reading the unlock item.
Guidecast supplies the private file password itself. During private open, unlock
and item access the adapter disables interactive prompts and restores the
previous setting before returning. A denied operation keeps the library closed.
Use a trusted build, unlock the login keychain and choose **Try again**.
Never enter a generated password, delete a vault or change item permissions.

The macOS Actions job compiles two distinct executables from
`vault_platform/test/upgrade.m` with Keychain UI disabled. Build A saves and
reopens four synthetic slots using a disposable login keychain. A read-only
build B replaces it at the same path. A is then restored to verify all four
original values, exercise injected failures and interrupted reset, and clean up.
The harness locks the private file before explicit unlock on every reopen.
A also simulates an initially interactive login session to check that the
adapter suppresses private prompts and restores the prior setting after
success, denial and cleanup. Actual Keychain interaction stays disabled.
B always observes the native interaction setting directly.

After recovery and cleanup the test reports a single changed-build result.
`opened private-item` means B read all four slots. `denied` or
`interaction-required` identifies the first failed native operation at
`login-item`, `private-open`, `private-unlock` or `private-item`. A refusal
can demonstrate correct fail-closed handling. It provides no evidence that a
trusted upgrade succeeded. The runner uses its default compiler settings,
without selecting a signing identity or changing permissions. A common path
or matching code requirement alone cannot establish Keychain authorisation.

For installed verification use a disposable Mac profile and synthetic data.
Save in build A, quit, reopen A, then install B at the same path. Check a
trusted upgrade and a changed identity separately. Verify offline restore,
PIN protection, blocked access, manual retry and absence of a private password
dialog. Record only the failing operation category and outcome.
