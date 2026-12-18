# Private playback review

Only the trusted Guidecast Cloud coordinator runs the private command. A reviewer asks for the exact Git revision and the cases below. Reviewers, workers, forks and GitHub Actions never receive the dedicated login. Keep the older restricted playback command and catalogue check separate. Neither provides this evidence.

## Before running

1. Verify the owner, same-repository branch, full commit SHA and clean candidate against current main. Review source, dependency lock, native build hooks, scripts, generated inputs and the harness for safety. Require independent code clearance. Use an isolated, fresh checkout, pinned Flutter and trusted native dependencies. A branch movement invalidates results. Stop any superseded process before proceeding.
2. Run `bash tool/check.sh` without credentials. Its fixture executable uses a synthetic revision, loopback server, generated media and a disposable home. Never use its output as private evidence. Run `GUIDECAST_TEST_HANDOFF=1 bash tool/check.sh` on a combined candidate containing #101 for additional synthetic HTTP handoff tests, including delegated 206 responses without an Accept-Ranges header, a direct range after a delegated open and a denied delegated range. The loopback cases also check a freshly validated host on a direct provider range redirect for a movie and a second-series episode. A change through an intermediate response, a change of port or scheme, and onward redirects remain blocked.
3. Verify that the environment permits the production player's public-address-pinned socket for the provider and any delegated media. The command refuses configured proxies before login. A mandatory proxy cannot currently be combined with the player's pinned socket. Do not remove proxy settings, change bypass lists or route around a refusal. Report a routing blocker and keep the PR open.
4. With all three provider variables absent, run `bash apps/guidecast/integration_test/build_private_playback.sh` from the repository root. The build checks the clean Git state on either side of compilation and embeds the commit. Use only the freshly built bundle from this reviewed tree. Never use a partial or stale build.

## One case per invocation

The outcome reviewer requests `liveHls` and `liveTs` for shared live transport, `movie` for films and `episode` for series. Request all four for shared player, resolver, policy or harness changes. For specific containers request `movieMp4`, `movieMkv`, `episodeMp4` or `episodeMkv`. Use `movieHandoff` and `episodeHandoff` for #101. Both require a validated delegated initial response and a validated delegated range response after an explicit seek. A direct stream or a direct seek cannot satisfy either case. Ordinary movie and episode cases prove playback only. Check affected behaviour on the actual candidate, including any further case-specific requirements. Validate this harness on its own reviewed candidate before relying on it.

Only the private runtime receives the dedicated `XTREAM_BASE_URL`, `XTREAM_USERNAME` and `XTREAM_PASSWORD` from the vault. No command arguments, shell tracing, logs, credential files or personal accounts. Set the non-secret `GUIDECAST_REVIEW_HEAD` to the independently verified 40-character candidate SHA and `GUIDECAST_PLAYBACK_CASE` to the single requested case. Disable core dumps, discard stderr and invoke only `build/private/bundle/bin/private_playback`. The runner rejects CI and a mismatched revision. Verify the head again before accepting output.

For an explicitly requested check of the second accessible series, set `GUIDECAST_TEST_SECOND_SERIES=1` for that invocation only. The only eligible cases are `episodeHandoff`, `episode`, `episodeMp4` and `episodeMkv`. Other cases and other values are refused before networking. Omit the variable for default selection. There is no arbitrary index, title, identifier or address input.

Selection counts visible series that pass group access checks in catalogue order. The opt-in requests details only for the second such series. A missing second series or lack of a suitable episode returns `missingMedia`. Failure stops the run. No first or alternative details request, retry or fallback is allowed. Require the same idle checks, seek and range evidence, including validated delegation for `episodeHandoff`. A separately requested second-series result cannot clear a failure on the first.

Serialise all provider work across jobs. Keep the usual private home and its shared `.guidecast-playback.lock` unchanged. Authentication must report zero active connections both before importing and immediately before tuning. Stop the batch on unavailable evidence, busy, unknown activity, backoff, refusal, denial or failure. Never retry a rejected login, trigger a fallback tune, disrupt an existing stream or proceed to another case after a refusal. On cancellation or supersession send SIGTERM, await cleanup and discard the result.

## Evidence

The command imports only the selected section in memory, checks catalogue visibility and group access and uses the application's production session, resolver and libmpv with silent audio. An explicitly configured HTTP provider grants consent for that origin alone. TLS, destination validation, DNS pinning and isolation stay in the player. The check accepts only new native video frames, at least two seconds of advancing playback and a selected audio track. An on-demand case also requires a seek to 90 seconds, another successful range response, fresh video and renewed advancement. A short or fully cached item cannot establish this evidence. Hardware picture, speakers and A/V sync require separate verification.

If a video changes during playback, `subtitleOff` means the player rejected turning off old cues. `subtitleOffUnconfirmed` means the player could not confirm removal. Both stop the tune before replacement bytes reach the decoder. The separate `subtitleTimeout` result means the player did not acknowledge a subtitle switch before its deadline. These use the existing `result` field and do not indicate a rejected seek.

Terminal video output failures use the existing `result` field. The fixed categories are `videoRegistry`, `videoContext`, `videoTexture`, `videoRenderer`, `videoSurface`, `videoDraw` and `videoOutput` for an unknown cause. No renderer text is recorded. The headless software check cannot verify Flutter texture presentation.

### Authentication and account activity

The fixed `result` identifies where verification stopped. A failed sign-in ends the run immediately. The second idle check occurs only after successful initial authentication and catalogue selection. Never retry a rejection to diagnose it.

| Result | Stage |
| --- | --- |
| `configuration` or `invalidConfiguration` | A required local setting is missing or the login failed local validation. No authentication request was made. |
| `initialLoginRejected`, `initialLoginMalformed` and other `initialLogin` results | The first sign-in failed before import. |
| `preTuneLoginRejected`, `preTuneLoginMalformed` and other `preTuneLogin` results | The second sign-in failed before the player opened a stream. |
| `localLockBusy` | Another process holds the exclusive lock. No login request was sent. |
| `localLockUnavailable` | The lock could not be opened or acquired for an unclassified reason. Check access to the private home and lock file. |
| `initialActivityMissing` or `preTuneActivityMissing` | The sign-in response omitted the activity field. |
| `initialActivityInvalid` or `preTuneActivityInvalid` | A value was present but could not establish a reliable whole count. |
| `initialActivityActive` or `preTuneActivityActive` | The account reported active connections. Their owner and freshness are unknown. |
| `playerAuthentication` | The player reported an authentication failure after both idle checks. This alone cannot establish why playback was denied. |

Both login stages use only the fixed suffixes `Rejected`, `Expired`, `Unreachable`, `Certificate`, `Redirect`, `Malformed`, `Storage`, `AccessDenied`, `DifferentAccount` and `Cancelled`. Keep all response data, exception text and account details out of the record.

### Activity and channel switching

All lock and activity stops exit 77 with no tune. The initial check precedes catalogue import and the pre-tune check follows it. Only a reported integer zero or an unsigned decimal string representing zero with no nonzero fractional digits establishes idle. A JSON floating-point zero can also result from underflow, so the verifier treats it as unknown. Normal app sign-in remains independent of this optional field. Earlier `busy` records cannot distinguish these causes.

The signed-in app keeps a catalogue network client and one player for the library session. Selecting another channel immediately releases the previous tune and starts a fresh one. The private command holds the shared lock for one case, creates and closes a client per sign-in, uses a separate client for catalogue work and disposes its player before releasing the lock. Both paths use a per-tune HTTP client for media, request identity encoding and disable automatic redirects. Neither relies on cookies, forwarded authorization or a referrer. Delegated media requires the same destination checks and an isolated client. No address or user agent can establish ownership.

The [synthetic switch test](../test/live_switch_test.dart) keeps generated media in flight across each selection and checks reader cancellation, generation order and playback progress. It also switches from live into a movie or episode and back, checking that the live socket closes before the first on-demand request and the pending seek closes before the returning playlist request. The simulated account count remains stale throughout. The separate [navigation tests](../test/switch_navigation_test.dart) use a scripted player on desktop and TV to check live browser disposal, stale events and library shutdown.

The [verifier fixtures](private_playback_test.dart) separately model a delayed count after cleanup and an active client. Both observations must stop verification. A successful cleanup records local teardown only. Neither the time until the provider updates its count nor the reason for an earlier busy result can be inferred from a fixed wait. Keep the batch stopped. Distinguishing those causes needs separately authorised provider evidence.

### Catalogue and episode selection

For an episode case, `groups` identifies the series group import, `listings` identifies the series list import and `episodeMetadata` identifies the details request and episode validation for one visible series. The same group and listing stages apply to the selected section in other cases.

| Fixed suffix | Meaning |
| --- | --- |
| `Denied` | Access was denied. A denial alone does not establish that the login was invalid. |
| `Blocked` | An access, origin, redirect or TLS check prevented the operation. |
| `Unreachable` | Transport failed or the response status prevented a successful read. |
| `Malformed` | The response failed validation. This includes oversized details and a mismatched series identity. |

For example, `listingsMalformed` stops during import and `episodeMetadataMalformed` stops during details. Both stop before the second idle check and before opening a stream. Never request a different series after an error. In default mode, valid results without a supported episode permit checking at most five visible series in total. Exhausting the selection returns `missingMedia`.

An absent, null or non-collection episodes field is malformed. A valid empty list or map is empty only after checking for errors. An explicit denial, including an authentication failure or a 401 or 403 code inside an HTTP 200 response, takes precedence over a misleading empty collection. A reported error without a denial gives `episodeMetadataUnreachable`. An empty errors list is harmless. The verifier checks structured status, authentication and error fields, including errors in a list. It never interprets message text as a denial. A failed refresh or empty replacement preserves previously saved episodes.

Local import failures use `catalogueSetup`, `catalogueStorage`, `catalogueUnexpectedEmpty`, `cataloguePublication` or `catalogueCancelled`. The empty-update guard protects previously saved data and cannot fire on a fresh import. Details have separate `episodeMetadataStorage`, `episodeMetadataUnexpectedEmpty` and `episodeMetadataCancelled` results. Retain only the fixed result, never the affected item, request or response.

### Blocked redirects

A blocked redirect fails the check. Stop immediately, even when audio was selected or cleanup succeeded. Never retry a refusal. The existing `result` field records only fixed categories.

* `blockedRedirect.open.response.provider.invalidRedirect` means the player rejected a malformed redirect while opening the stream.
* `blockedRedirect.open.response.delegated.crossOrigin.onwardRedirect` means the delegated server returned a blocked cross-origin redirect during open.
* `blockedRedirect.seekRead.response.provider.crossOrigin.providerHostChange` means the provider returned a different media host on a reposition started after the seek command. A change of scheme on the same host ends in `providerSchemeChange`. A port-only change ends in `providerPortChange`. These observations grant no additional trust. The host-change result describes a refused handoff, including an indirect one. A successful, freshly validated direct handoff still needs complete post-seek playback evidence.
* `unsafeReference` identifies forbidden redirect syntax such as a query. This check precedes origin comparison. A generic `crossOrigin` alone cannot identify a host change.

The operation is captured at request start. `open` covers initial loading, `read` covers continued reads, `reposition` covers native repositioning before an explicit seek and `seekRead` covers repositioning started after the command. The last category does not prove the command succeeded. The verifier clears decoded and advancement evidence when it seeks. A selected audio track can remain set across that reset.

The response stage identifies the responding side as `provider` or `delegated`. Fixed refusal reasons are `missingRedirect`, `emptyRedirect`, `invalidRedirect`, `crossOrigin`, `sameOriginPolicy` and `redirectLimit`. A local policy refusal during connection or header processing ends in `connection.localPolicy` or `headers.localPolicy`. Missing or inconsistent diagnostics retain `blockedRedirect`. Never infer a specific stage from an older generic result.

### Isolated live incompatibility

For a known incompatibility, `result` contains `unsupported.<format>.<operation>.<stage>.<cause>`. The player supplies only [fixed categories](../../../packages/shared/player/README.md#live-incompatibility-diagnostics). For example, `unsupported.hls.open.response.http415` identifies the initial response. A master playlist produces `unsupported.hls.open.manifest.masterPlaylist`. Track and frame limits use the player operation. An unknown cause without a fixed mapping retains `unsupported`. Never include a tag, address or exception in the result.

An isolated HLS failure ends that check. A successful isolated TS check cannot explain the HLS failure or demonstrate that the guide switched formats automatically. Keep the two records separate and verify transitions with the controlled guide tests.

### Seek checks

The 40-second playback deadline covers initial playback, late native seek capability, one seek and playback after the seek. An opening range never counts as the later range. All of these results block review.

| Result | Evidence |
| --- | --- |
| `missingHandoff` | The handoff case opened directly. |
| `seekUnavailable` | Initial playback passed, but seek capability was unavailable when needed. No command was issued. |
| `seekCommand` | The 90-second seek command failed immediately, received a negative native reply or lacked a successful reply by the deadline. |
| `missingRange` | After the command, no validated range arrived by the deadline, or a handoff case used a direct range. |
| `postSeekTimeout` | A qualifying range arrived, but playback at or beyond the destination did not meet every requirement by the deadline. |

A player failure such as a refused request retains its specific failure category. Stop the batch at the first failure. Never infer a provider cause from the result.

Retain only the JSON fields `revision`, `case`, `decoded`, `advanced`, `audio`, `cleanup` and `result`. Never retain raw logs, provider data, media or screenshots. Accept only exit 0 with the requested SHA and case, all four boolean fields true and `result` equal to `passed`. Exit 64 indicates refusal or a stale revision, 77 indicates unavailable evidence and 1 indicates failure. Any missing, extra, invalid or stale output blocks the merge. The outcome reviewer must inspect the redacted record and explicitly clear each requested case. Repeat the review and required checks whenever the candidate changes.
