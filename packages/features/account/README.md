# Account setup

The Mac entry point is `apps/guidecast/lib/main.dart`. The host creates one random installation handle in Application Support. Only the opaque ID belongs in that file. An unreadable handle or inaccessible Keychain blocks restoration. A missing login opens setup. Windows, Android TV vaults and native distribution are separate stories.

The presentation package uses bloc and flutter_bloc. An attempt owns a short-lived candidate. Bloc events, state, effects and traces never contain the password, username, provider response or API request. The confirmation effect carries only the HTTP origin for display. The shared dialog defaults to refusal. Input remains editable after an error and clears on success.

The domain normalises the base address and defaults to HTTPS. The use case asks for consent before an HTTP attempt. The repository checks that origin again before creating a temporary network client. It appends player_api.php beneath the supplied path and sends no action parameter. Redirect and certificate checks remain in the network adapter. Validation accepts a successful auth flag with Active status and no elapsed expiry. Responses larger than 1 MiB are refused. The repository never trusts returned server URLs.

Only successful validation replaces the vault record. A saved HTTP login records the consent inherent in that specific approved address. An offline relaunch restores the policy for its exact origin from the vault. No provider request or new approval is needed to restore. The host starts [library import](../catalogue/README.md) after sign-in. Each new validated login has an opaque library identifier stored alongside it in the vault. Restoring a login reuses that identifier. Older records without one use the installation handle.

## Signing in again

If secure storage denies access to the saved login, **Try again** retries offline.
**Sign in again** opens an empty provider form. Back discards the draft and
returns to recovery. Keychain access must still be allowed. Guidecast checks
the saved server and username before making a request and rechecks the
saved record after validation. A different identity, unreadable record or
failed validation leaves the library locked. A successful recovery retains
the original library identifier, guide and PIN protections. No private
keychain password is requested by the form.

## OpenSubtitles in Settings

The account editor exposes a separate **OpenSubtitles account** screen.
**Check status** reads only the local session expiry. It cannot detect early
server revocation. **Disconnect** removes the session on this device after
the existing Guidecast PIN check. It keeps the provider login and guide
source. An invalid subtitle record (OS124 in Settings or OS624 in search)
can be removed with **Disconnect** or replaced with **Connect OpenSubtitles**
when available. Both operations use the same PIN check. Denied or inaccessible
storage does not enable either action. Account replacement, sign-out and full
reset clear the entire vault.

Settings revokes saved subtitle access before changing a grant. A status
check that finds a missing, expired or unreadable grant also retires replay
permissions without changing the saved account. OS130–OS136 during status
checks, OS430–OS436 when connecting and OS530–OS536 when disconnecting
identify a failure at this local step.

The shipped host has no OpenSubtitles authenticator. It reports OS301 and
offers no credential fields. The connection form is exercised with a
synthetic authenticator in tests. No service request, application key or
external subtitle file is included. A production connection still needs a
verified service contract and an approved way to supply application credentials.
It must isolate the subtitle login from the provider and local PIN, bound
requests through the network contract and reject redirects and late results.
The [playback host](../playback/README.md#audio-and-subtitles) can use the
saved grant for an explicitly requested search with an injected trusted
adapter. The shipped app has no service integration.

The host test in apps/guidecast/test/subtitle_settings_test.dart exercises
desktop and TV input, expiry, storage access, cancellation, PIN checks,
disconnect and full erase. The account suites cover late results, typed
diagnostics and secure store failures.

## Verification

Run `./tool/check.sh`. The host uses a loopback simulator and synthetic input with the production Dio client. The macOS job also exercises the flow with an isolated Keychain account, checks the metadata, reopens the host offline and deletes the synthetic account. The vault suite separately checks process restart. The Linux job exercises the same flow with a memory vault and runs widget tests. Desktop and TV captures use simulated viewports with SDK fonts. They contain no credentials. Review intentional changes to the form and dialog by running `flutter test --update-goldens` in account_presentation on pinned Linux, then rerun normal checks.
