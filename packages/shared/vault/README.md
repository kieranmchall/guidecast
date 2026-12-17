# Credential vault

The host owns one `CredentialVault` per session. Generate a random `VaultAccount` once and retain its opaque ID in account metadata for relaunch. Pass the same ID to `GuidecastSession` for corrections. The account repository authenticates a replacement with the provider before calling `replace`. Each replacement updates one item atomically. Identity switches require the separate confirmed account reset flow. Close obsolete scopes and discard stale results.

Keep all three secret types inside data operations. Pass only sanitised outcomes to application code, state, observers and diagnostics. A missing login requires sign-in. A missing verifier with active locks, denial, inaccessible storage or malformed data requires recovery. Never grant access based on an unsuccessful read. The protection feature supplies a salted slow verifier, never the PIN. The encoded item limit is 64 KiB.

## Storage and reset

The macOS build hook uses Dart native assets, Clang, Foundation and Security.framework. The file-based Keychain APIs support the private macOS 12 target without requiring a provisioned access group. macOS has deprecated these APIs. Validate access prompts and upgrades with the packaged Mac app in the installer story. Other platforms report unavailability until their own adapters land.

The default Keychain holds only a random unlock key under an opaque account ID. Credentials live in a dedicated local Keychain under Application Support. The adapter requires the vault directory to be excluded from automatic backup before writing. No iCloud synchronisation, ordinary file, preferences or database fallback is used. Native work runs off the host isolate. Native buffers are cleared on release. Managed strings cannot be reliably zeroed, so keep their lifetime short.

Before requesting a reset the account owner must durably mark the entire account as resetting and withhold its projections. The adapter also writes an empty pending marker before removing the Keychain and unlock key. Interrupted cleanup blocks access until a successful retry. Preserve the account ID until cleanup succeeds, including if the OS cannot write the marker. Closing a session does not erase stored values.

## Verification

Run `./tool/check.sh` at the root. On macOS the platform tests use unique synthetic account IDs in the current user's Keychain, test a second Dart process and check the Time Machine exclusion. The macOS CI job additionally builds `test/interruption.m` to inject denial at the native update and interrupt deletion. The host test injects the fake and exercises the same consumer against the native adapter on Mac. No provider, signing identity or personal login is required.
