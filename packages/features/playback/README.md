# Live playback

Choose Live TV, a group and a current programme. The first activation
starts a preview in the guide. Activate the same channel again to expand
it, even while connecting. Moving focus leaves the current tune alone.
In full screen, tap, Enter or Select reveals the controls. Choose **Add to
favourites** or **Remove from favourites** to update the playing channel.
Focus stays on the action and the picture keeps playing. Switching channels
updates the label to match the new channel. Back dismisses
the overlay, then returns to the same guide row with playback continuing.
Back in the guide stops the preview. Leaving Live TV also stops playback.
Every tune rechecks visibility, including retries after catalogue refresh.
Relocking or backgrounding stops playback. An unavailable or incompatible
HLS manifest permits one direct MPEG-TS fallback. Up to two retries share the same
budget, including fallback. A buffering event gets five seconds to recover.
A refusal or authentication error ends the attempt immediately.

If a direct HLS playlist refresh from the provider changes only the media
host after playback has shown a picture, Guidecast discards the redirect.
An otherwise eligible interactive handoff can use the same retry budget
to request the channel afresh from the original provider. The new tune
checks access, consent, credentials and the new destination independently.
It joins the newest complete segment of a live playlist, keeping the preview
or full-screen view and the last successful channels. H226 identifies
exhausted retries after a host change. A fresh failure has its own code,
such as N1305 for an invalid redirect or N1318 for an onward redirect
from a media server. H127 covers a blocked redirect without further
detail. Retry asks the provider for the channel again. A server limit,
explicit backoff or authentication failure ends automatic recovery.

If the provider redirects without a Location header or sends an empty
one, playback stops. This can happen when opening a channel (N1303,
N1304) or refreshing a playing channel (N2303, N2304). Retry rechecks
access and asks the original provider again. After a failed refresh,
the new tune starts at the live edge. A port change (N2316), connection
type change (N2317) or restricted data in the address (N2319) stops an
ordinary refresh without automatic recovery.

Account settings displays the local account status. Credential changes
belong to #23.

## Movie and episode commands

With the picture focused, press Enter, OK, Select, Space or Play/Pause to
toggle playback. Left, Right, Rewind and Fast Forward preview a ten-second
skip. Tap to jump or hold to move the target, then release to seek once.
Keyboard and D-pad holds follow the device's existing repeat events. The
elapsed time follows player samples, including while paused. Down opens
the options row. Click the picture to reveal controls, or click or drag the
timeline to seek. Back cancels a menu or overlay before leaving playback.

The macOS host registers Play, Pause, Toggle, ten-second skips and held
seeking through MediaPlayer for the current permitted screening. Available
buttons depend on the device. Now Playing shows only Guidecast and playback
state. It receives no titles or artwork. The registration continues while
paused and ends when the session stops or access changes. No keyboard
monitor is installed. The window lifecycle policy determines when a hidden
window stops playback. A Mac registration failure leaves local controls
active. MC101 identifies an unavailable native binding, MC201 an unavailable
registration and MC299 an unknown registration failure. Platforms without
this integration continue using their in-app media keys without a warning.

Run the playback presentation tests on desktop and TV with synthetic events.
The host's `seek_commands_test.dart` checks actual timestamps and saved
positions with generated MP4 and MKV video. The Mac player suite compiles
the native registration and exercises it against local command doubles.
For device verification, switch to another app with the player visible,
then covered, while playing and paused. Check one response per command,
ordinary typing in the foreground app, and release on exit or relock.

## Audio and subtitles

Open the full-screen controls and select **Audio and subtitles**. The
chooser lists embedded tracks by number and adds a recognised language
when available. A check marks the current selection. Choose a track or
**Subtitles off** to return focus to the picture. Back cancels and
restores the control. For a resumed movie or episode, the player restores
confirmed choices from the same local checkpoint, including an explicit
**Subtitles off**. A new item or Start over uses the player defaults.

Embedded tracks are matched by an opaque fingerprint of language, title,
codec and other stable metadata. For indistinguishable copies, the same
number of copies and track ID must still be present. A missing match leaves
the player default in place and the chooser shows the actual selection.
If the player rejects a restore command, the chooser shows the affected
track type, recovery guidance and code until a selection is confirmed for
that type or a new tune begins. Missing tracks need no action.
Run the host tests in `resume_tracks_test.dart` and `resume_picker_test.dart`
for generated multi-track media, SQLite relaunch and Continue Watching.

A failed selection keeps the current track and position. The chooser
shows recovery guidance and a stable code. TRACK-101–TRACK-103 identify a stale
choice, loss of access or inactive playback. TRACK-104–TRACK-122 distinguish
player failures. TRACK-199 covers an unknown command failure. The player
confirms successful changes through track events.

For an installed check, play a generated movie with two audio tones
and embedded captions. Switch from the lower tone to the higher one,
turn subtitles on and off, and confirm the picture keeps advancing from
the same position. Then switch to a single-track item and verify that
no old choices remain.

From `packages/shared/player/player_mpv`, run
`flutter test --no-pub test/track_output_test.dart test/aspect_test.dart`
for the generated output checks. A test-only libmpv filter measures decoded
tones at 330 Hz, 660 Hz and back at 330 Hz before silent output. The adapter
test checks for moving frames as captions change from off to a short cue,
then to a wider cue on a second subtitle track and back to off. It requires
one advancing timeline. These checks use no audio device.

## Verification

Run `./tool/check.sh` with the pinned SDK and the [native playback test
dependencies](../../shared/player/README.md). The suite uses generated
fixtures and checks the standalone smoke command with a loopback server.
Review the [simulated desktop and TV captures](playback_presentation/test/goldens)
for player and retry focus and the [host captures](../../../apps/guidecast/test/goldens)
for the selected group and focused live channel. The fixture renderer and silent sink cannot
verify speaker output or an installed Mac application.

Keep provider checks paused while the Cloud refusal remains unresolved.
Use only the synthetic loopback scenarios for diagnostics. Once there is
new actionable evidence and the exact revision has been validated, run `build/playback/bundle/bin/xtream_playback` separately from metadata
validation. Run only in the single trusted job with the dedicated account.
Supply only `XTREAM_BASE_URL`, `XTREAM_USERNAME` and `XTREAM_PASSWORD` at
runtime. Use HTTPS whenever available. An explicit HTTP base grants consent
only for its origin and exposes credentials in transit. Never enable tracing,
record media or forward native diagnostics.

Run this command only with trusted network settings. Like the metadata
client, the smoke player honours the managed Cloud proxy and bypass list.
A proxy can read the full request for a plaintext HTTP origin. Never supply
an untrusted proxy. TLS checks and the origin policy apply on every hop.
The app continues to use direct media connections by default.

All private playback checks must share the exclusive lock in the same private
home directory and must never run concurrently across machines. The smoke
command requires a reported idle account. It fetches live metadata into
memory, selects the first live channel and attempts one direct stream without
retry. It stops after observing playback progress or a 20 second timeout,
on cancellation and on failure. An unavailable live endpoint returns a
format failure. A client refusal or explicit server backoff stops the
attempt. The smoke check distinguishes failure to connect (`connection`),
failure while awaiting headers (`headers`), an unexpected HTTP response
such as a server error without backoff (`response`), interrupted media
transfer (`stream`) and early end of playback (`ended`). These labels
describe where playback stopped. They do not identify the cause or change
app retry behaviour. A skip (exit 77) is not a pass. Record only the
revision and redacted outcome.

### Playback on a separate media host

Interactive live HLS and MPEG-TS streams and on-demand MP4 and MKV
movies and episodes can follow a provider-issued
handoff to a checked public media origin. An HTTP provider must have
explicit sign-in consent. An anonymous HTTP destination can be delegated
for the active playback only. This does not grant general HTTP access to it.
On-demand byte ranges start at the provider and use the same checks on
each seek. Only a direct response from the original provider can select a
replacement for a single range. A positive offset can move to a different
public host on the opening media scheme and port. An HTTPS opening with a
strong ETag also permits a provider-selected unprivileged HTTPS port or a
replacement at byte zero. The player validates and pins the destination
afresh, then checks the partial response, original size and strong ETag
before using any bytes. It never sends the validator to the replacement.
The replacement cannot redirect again. The unattended command cannot
delegate media.

A request timeout (408, N1324 at open or N6324 at resume) or a server
error such as 503 (N1313 or N6313) offers a manual Retry with a fresh
access check. A denial (including 451), rate limit or explicit backoff
does not. Retry preserves the saved position.

When the server cannot satisfy the saved range (N6326), keep the checkpoint
and offer Start over. Recheck access before clearing progress. Explicit
backoff (N6309) suppresses this action. A missing file validator (N6325)
is distinct from a changed one (N6323).

The player pins a validated address and sends no login, cookies or provider
headers. Reject a downgrade, user information, a copied login, a query, an
unsolicited playlist host or any onward change of origin. HLS segments stay
on the manifest origin. A local redirect refusal and a server limit stop
the tune with distinct messages. Metadata and artwork keep their existing
policies. On-demand playback distinguishes access restrictions, local policy,
unsupported format, cancellation, server refusal and login rejection. A
refusal by an anonymous media endpoint cannot diagnose the provider login.

The unattended smoke reports fixed refusal reasons for local policy, TLS,
missing, empty or invalid redirects, changed origins, same-origin policy,
redirect limits, explicit backoff, rate limits and restricted responses.
A permitted same-origin redirect continues the same tune. The unattended
command never approves a new destination. Exit 77 is a skip. Stop on
refusal and keep all diagnostic reproduction on synthetic loopback fixtures.
