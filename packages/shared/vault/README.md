# Credential vault

The host owns one `CredentialVault` per session. Generate a random `VaultAccount` once and retain its opaque ID in account metadata for relaunch. Pass the same ID to `GuidecastSession` for corrections. The account repository authenticates a replacement with the provider before calling `replace`. Each replacement updates one item atomically. Identity switches require the separate confirmed account reset flow. Close obsolete scopes and discard stale results.

Keep all three secret types inside data operations. Pass only sanitised outcomes to application code, state, observers and diagnostics. A missing login requires sign-in. A missing verifier with active locks, denial, inaccessible storage or malformed data requires recovery. Never grant access based on an unsuccessful read. The protection feature supplies a salted slow verifier, never the PIN. The encoded item limit is 64 KiB.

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

The macOS Actions job runs `vault_platform/test/upgrade.m` with a disposable
login keychain and a random synthetic account. It launches three processes
to save, reopen and simulate a trusted update, locks the file on reopen and
injects failures at login-item, private-open, private-unlock and private-item.
It verifies recovery of all three slots and tests interrupted reset. The
changed-identity cases model Security framework decisions. They cannot
identify the cause of a particular installed build’s prompt.

For installed verification use a disposable Mac profile and synthetic data.
Save in build A, quit, reopen A, then install B at the same path. Check a
trusted upgrade and a changed identity separately. Verify offline restore,
PIN protection, blocked access, manual retry and absence of a private password
dialog. Record only the failing operation category and outcome.
