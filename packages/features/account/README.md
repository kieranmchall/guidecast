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

## Sign out before the library opens

Use **Try again** to retry a saved-login read offline. **Sign out** uses
the full local reset policy from **Forgot PIN**. It never unlocks a group
or shows the old library. The confirmation lists what will be erased.
**Cancel** has initial focus. Back and Cancel return to retry without changes.

The installation has one local library at a time. An unreadable login may
hide its random identifier. After confirmation, Guidecast marks sign-out
pending for the installation, removes generated library files and SQLite
sidecars in its private folder, clears the vault and verifies that the
login, guide, PIN verifier and OpenSubtitles session are absent. A remaining
session or a failed verification keeps setup locked until cleanup succeeds.
Guidecast preserves the installation handle.
It rejects a linked installation folder and checks the handle again after
secure storage calls. The pending file becomes an opaque completion token
in one rename. A confirmation from a previous recovery screen cannot erase
the new account. A per-installation lock also covers ordinary sign-in,
Settings replacement, sign-out and subtitle session changes. Each commit
advances the token before touching the vault, so an interrupted write
cannot revive a stale prompt.
Validation and confirmation stay outside the lock. Initial setup and
cancellation create no recovery files. A failed check leaves setup locked.
The only additional persistent metadata is an empty lock file and a random
generation ID. Neither contains a login or a provider address.

After interruption, **Resume sign-out** asks for confirmation again.
Codes beginning with `SR` identify the stage and cause. The first digit
indicates interruption (0), inspection (1), marking (2), local files (3),
vault clear (4), verification (5), completion (6) or unknown (9). The
remaining digits distinguish pending (0), denial (1), unavailable storage
(2), invalid data (3), missing data (4), failed storage (5), closed
storage (6), incomplete cleanup (7), filesystem error (8), unknown (9), a stale request (10) or a reset in progress (11).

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

Guidecast checks the PIN and authenticates outside the installation lock.
Before connecting or disconnecting, it checks that the library and account
generation are still current and that no startup reset is pending. A stale
request leaves the saved grant untouched (AC110). An active change reports
OS404 or OS504. Pending cleanup reports OS425 or OS525. Guidecast holds
the lock through revocation and the vault's acknowledgement.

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

### Receiving a login reply

`OpenSubtitlesLoginResponse` in `account_data/subtitles.dart` consumes one
pending `NetworkCall`. It has no login fields or means of sending a request.
Only tests supply replies through a fixture authenticator. The caller must
establish the source of the reply and supply an independently trusted expiry.
The consumer accepts at most 24 hours of remaining validity. This local limit
does not establish a service lifetime. There is no default expiry.

The synthetic contract requires HTTP 200, UTF-8 JSON, integer `status` 200
and a single bearer token. Content encoding must be absent or `identity`
so an optional declared length can be checked against the received bytes.
Optional `user` and `base_url` metadata are discarded. Duplicate grant fields,
unexpected envelope fields and malformed tokens fail with OS307. The
repository also rejects a token equal to either sign-in field. This check
cannot detect embedded or transformed credentials.
The consumer limits the response to 64 KiB and the wait for headers and body
to 15 seconds. Cancellation and timeout discard partial or late replies.

HTTP 401 maps to OS305, 403 to OS317 and 429 to OS306. Redirects map to OS309,
408 and 504 to OS312, other server errors to OS316 and unexpected statuses
or invalid headers to OS315. These mappings, the payload shape and the source
of a trusted expiry still need verification against the service. The offline
tests exercise only the receiving and storage paths. The app has no service
endpoint, outgoing login implementation or application credentials.

The host test in apps/guidecast/test/subtitle_settings_test.dart exercises
desktop and TV input, expiry, storage access, cancellation, PIN checks,
disconnect and full erase. The account suites cover late results, typed
diagnostics and secure store failures.

## Verification

Run `./tool/check.sh`. The host uses a loopback simulator and synthetic input with the production Dio client. The macOS job also exercises the flow with an isolated Keychain account, checks the metadata, reopens the host offline and deletes the synthetic account. The vault suite separately checks process restart. The Linux job exercises the same flow with a memory vault and runs widget tests. Desktop and TV captures use simulated viewports with SDK fonts. They contain no credentials. Review intentional changes to the form and dialog by running `flutter test --update-goldens` in account_presentation on pinned Linux, then rerun normal checks.
