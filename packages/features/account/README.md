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
login, guide and PIN are absent. It preserves the installation handle.
It rejects a linked installation folder and checks the handle again after
secure storage calls. The pending file becomes an opaque completion token
in one rename. A confirmation from a previous recovery screen cannot erase
the new account. A per-installation lock also covers ordinary sign-in,
Settings replacement and sign-out. Each commit advances the token before
touching the vault, so an interrupted write cannot revive a stale prompt.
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

## Verification

Run `./tool/check.sh`. The host uses a loopback simulator and synthetic input with the production Dio client. The macOS job also exercises the flow with an isolated Keychain account, checks the metadata, reopens the host offline and deletes the synthetic account. The vault suite separately checks process restart. The Linux job exercises the same flow with a memory vault and runs widget tests. Desktop and TV captures use simulated viewports with SDK fonts. They contain no credentials. Review intentional changes to the form and dialog by running `flutter test --update-goldens` in account_presentation on pinned Linux, then rerun normal checks.
