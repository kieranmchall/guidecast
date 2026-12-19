# Android TV setup

This host supports Android TV and Fire TV from Android 7.1 (API 25) on
32-bit and 64-bit ARM. The pinned Flutter toolchain keeps compile and target
SDKs at 36. Android release lint treats unguarded newer APIs as fatal.
The entry point is `lib/main_android.dart`. It opens the existing sign-in and
library screens through `GuidecastRoot`. The TV home screen uses the Leanback
launcher and banner. A touch screen is optional. Use Up and Down to move
between fields, Select to reopen the system keyboard, and Back to dismiss it.
Declining consent or retrying a rejected login keeps the editor contents.
The shared network policy still requires explicit approval for each HTTP
origin. Android framework cleartext traffic stays disabled.

This setup build supports browsing only. Selecting a channel or a movie
reports `VIDEO-OUTPUT` before resolving a media address or contacting a media
server. Press Back to return to the library. Android playback depends on the
separate TV player binding.

## Local data

Keep `com.kieranmchall.guidecast` and the authorized installation certificate
stable across updates. The account handle, per-library SQLite database and
sidecars, and vault directory live in `getNoBackupFilesDir()/guidecast`.
The manifest disables automatic and full backups. On Android 12+ the transfer
rules exclude every app data domain from both cloud and device migration.

The Android host exchanges bounded records over an in-process Flutter channel
on a serial background queue. Android Keystore creates one non-exportable
AES-256 key per random account ID. AES-GCM protects each slot with a fresh IV
and authenticates the account and slot. Only ciphertext, the IV and a version
byte reach the staged file. A synced write and atomic rename replace the old
record. A missing key for existing ciphertext, a damaged envelope or an
invalid GCM tag marks the record invalid. Denial and temporary unavailability
are separate errors. None generate a replacement key or fall back to a
plaintext store. An interrupted clear leaves a pending marker that blocks
reads and writes until cleanup succeeds. All supported versions use a secure
window to reduce disclosure through screenshots and recents. On API 26 and
later the activity also excludes its view tree from Android autofill.
Use a trusted system keyboard.

The setup host uses API 23 Android Keystore parameters and API 21
`android.system.Os` calls for file type checks, atomic rename and directory
sync. The JVM test backend alone uses `java.nio.file`. The release host
does not require a desugared filesystem provider.

## Local verification

Use Flutter 3.50.3, its bundled Dart 3.14.3, JDK 17 and Python 3.11 or newer.
After the usual locked workspace bootstrap, run these from the repository root.

```sh
python3 apps/guidecast/android/check.py
(cd apps/guidecast && flutter test --no-pub test/android_contracts_test.dart test/android_storage_test.dart test/android_reset_test.dart test/android_remote_test.dart test/android_playback_test.dart)
```

The Java checks use disposable JVM keys with the production encrypted file
store. They cover denial, missing keys, tampering, interrupted replacement
and repeated reset. The Flutter checks simulate the channel, text input and
remote. They exercise the shared vault, network and file-backed SQLite suites.
After a consented loopback sign-in, the tests stop the server and reopen the
TV host against the same files. They verify group order, hidden preferences,
PIN attempts, a favourite and watch progress. A movie in both a public and
a protected group stays inaccessible until unlocked, including through
search and favourites. A missing verifier keeps protection in force.

The remote test opens a seeded Android TV account offline. It checks focus
and Back through Settings and the three group editors. Holding Down across
a protected movie group must leave it locked. After unlocking, the test
simulates Android suspending timers and checks that the first frame after
five minutes away hides restricted titles and that returning requires a PIN.
This covers Flutter input and lifecycle events in a widget test.

The TV host stops its player and invalidates pending source lookups on Home,
sleep or detach. A late selection cannot start a new lookup until the app
resumes. Returning alone never reopens media. A restored session may
start while the app is already hidden. The lifecycle observer only reports
future transitions, so the Android player reads the current Flutter lifecycle
state before subscribing. The design checks permit only this scheduler
getter in that host file.

The Android host takes media audio focus only after a source resolves and
before loading it. A failed initial request stops before media loading. The
viewer can retry manually. The message distinguishes a denial, missing audio
service, native error, broken channel, invalid response and timeout. No native
error details cross the bridge. After a grant, permanent loss, transient loss
and duck requests stop playback and cancel
live retries. A gain alone never reopens media. The shared player contract
and lifecycle tests exercise this guard with a scripted engine. JVM checks
cover ownership and stale callbacks. The setup build refuses playback before
resolving a source, so it never requests audio focus. Actual Android focus
delivery and audible output remain unverified until engine integration.

## Media3 session (disabled in the setup host)

Android TV and Fire TV use the same AndroidX Media3 1.6.1 ExoPlayer and HLS
dependencies. Their published manifests require API 21. Keep Guidecast at
API 25 and verify both ARM packages in CI. The app requests audio focus
with the listener overload on API 25 and uses AudioFocusRequest from API
26. Each grant can bind one session. Home, sleep, abandonment and focus
loss revoke the grant before closing its input and releasing the player.
A delayed callback cannot revoke a replacement with the same numeric ID.
A failed release blocks another grant until restart.

Media3Session binds the grant and input together before startup. It attaches
a valid surface, prepares one ExoPlayer and requests play. An accepted
command indicates dispatch only. The status snapshot separates buffering,
play intent, actual playback, seek capability and position in milliseconds.
An unknown duration is -1. Only bounded, seekable on-demand files accept
seeks. A missing duration never overrides the Media3 capability check.
Changing surfaces keeps the player and media source. Detaching pauses
audio too. Reattaching after a detach requires an explicit play request.

The playback host creates one FlutterVideoTexture per foreground grant.
It uses a 1 × 1 buffer until Media3 reports a video size. The allocation
limit is 4096 pixels per side and 4096 × 2160 pixels in total. Zero by zero
means unknown. A changed size resizes the same producer and fetches its
current surface. Cleanup detaches immediately. While detached the session
remembers the latest size and applies it when a surface is available.
A replacement surface never takes ownership of the stream or player.
Texture allocation, attachment and size callbacks do not prove frame
submission or display. A future player binding still needs to relay frame
delivery and the texture ID to Flutter.

TVM-ALLOCATE means producer allocation failed. TVM-TEXTURE means initial
producer configuration failed. TVM-TARGET identifies surface lookup. After startup,
TVP and TVR suffixes 74 through 79 identify unsafe dimensions, resize
failure, unavailable surface, rebind failure, pause failure on surface
loss and detach failure respectively. Release happens outside callback
dispatch on these failures. Teardown closes input and releases ExoPlayer
before releasing the producer and abandoning focus. A producer release
failure (TVM-TEXTURE-RELEASE) survives alongside player and audio cleanup
failures and blocks another grant until restart. Silent cancellation
retains these flags for subsequent blocked grants, including after
replacement, Home, focus loss and explicit abandonment. AndroidPlayback
exposes the exact blockedCleanup for the attempted tune. Live and
on-demand playback identify which resources failed to close and direct
the viewer to restart Guidecast. A blocked grant offers Exit without
Retry. Older adapters without cleanup details keep the generic code.

Stop and failed commands report cleanup independently of the operation.
Natural end and player error revoke the input immediately, defer release
until listener dispatch completes and deliver just one terminal event.
An earlier stop, replacement or grant loss suppresses later events. A
session cannot control a new grant even if the numeric ID is reused.

TVM-FACTORY, TVM-ENGINE, TVM-SURFACE and TVM-PREPARE identify the
startup stage. TVM-PLAY, TVM-PAUSE, TVM-SEEK and TVM-STATUS identify
failed operations. These failures end the session. Resolve cleanup failures
before retrying. TVM-STARTED rejects duplicate starts and TVM-NOTSTARTED
rejects premature controls. TVM-NOSURFACE requires reattachment before
play. TVM-INVALIDSURFACE ends an attempt with an invalid target.
TVM-SEQUENTIAL and TVM-UNSEEKABLE disable seeking for sequential inputs
and unsupported player timelines respectively. TVM-POSITION rejects an
invalid time without changing playback.

Both progressive and HLS
factories receive only Media3Input. Every open, including child playlists,
segments and byte ranges, must match an exact registered synthetic resource.
ControlledMedia registers at most 64 handles per attempt. Each handle
belongs to one role assigned by the host. Media3 requests HLS playlists
and segments through separate data sources. A playlist cannot reuse a
segment or progressive handle, even for a byte range. The request type
comes from Media3, independently of the filename. A mismatched role
(TVM-ROLE), HLS key request (TVM-KEY) or unsupported HLS load type
(TVM-LOAD) fails before a transfer starts. Media3 can create its key
data source for clear HLS without ever opening it.

Media3 1.6.1 supplies only the Icy-MetaData hint with value 1 for
progressive opens and seeks. Media3Input discards that exact hint locally.
No header crosses the channel. Other headers, altered hints and HLS
requests carrying the hint are refused (TVM-HEADERS).
ControlledMedia also refuses
unknown destinations, bodies, methods other than GET and invalid
ranges before asking for bytes. There is no delegate for network, files or
content providers. No redirect, license acquisition, fallback or automatic
retry is enabled.

A handle can supply a private snapshot (2 MiB total per attempt) or a
callback that generates bytes on demand. Known sizes support bounded
64-bit ranges. Unknown lengths allow only a sequential read from zero.
Each of up to eight readers stages at most 64 KiB. A blocked pull holds
no scope lock. Closing a reader signals its cancellation, and closing the
scope cancels every reader and clears the snapshots. A cancelled pull
keeps its slot until it returns. Its staged bytes are discarded. Callbacks
must honour cancellation and thread interruption.

The JVM tests drive Media3Input with simulated requests and transfer
listeners. They check short reads, large offsets, cancellation during a
blocked read, reuse of a data source and foreground grant loss. Invalid
counts (TVM-COUNT), premature EOF (TVM-SHORT), interruption
(TVM-INTERRUPTED) and unknown pull failures (TVM-PULL) stop that reader.
The earlier custom PCM and audio decoder fixtures live under test/legacy.

The native listener reports one terminal error for the current foreground
grant. It closes all readers, releases ExoPlayer and abandons audio focus
before reporting. Earlier cancellation or replacement suppresses the event.
A returning grant cannot reuse a failed session. When teardown fails, the
player release code (TVM-RELEASE) and focus abandonment code (TVM-ABANDON)
survive alongside the original error. Restart is required after either.

TVP identifies errors while preparing. TVR identifies errors after the
first ready event, even during later buffering. Readiness alone establishes
neither playback nor visible frames. Each pinned Media3 cause has a stable
two-digit suffix. Examples include 32 for a malformed manifest, 41 for
decoder startup and 52 for an audio write. TVP73 and TVR73 identify a
timeout detaching the old video surface. The surface command can return
closed immediately. The deferred terminal event carries the cause and
any separate release failure. Other timeout operations retain TVP18 or
TVR18. Unknown causes use 99 while
preserving the stage. Typed input refusals retain their separate TVM code.
Native exception text, raw error numbers and addresses stay out of the event.
The JVM fixture injects callbacks for both phases and simulates stale and
reentrant errors, source refusal, cancellation and cleanup failures.

The optional AndroidPlayback media policy gives the driver one
AndroidMediaReader after access checks and a successful focus grant. Its
start method opens the shared ProtectedMedia transport and reports the
validated length. Supported HLS manifests and redirects stay in Dart.
Use the progressive TS input for both clear HLS and direct TS, and the
MP4 or MKV input for files. The focus channel's read operation accepts
only the grant ID, position and requested count. It returns up to 64 KiB,
EOF or a fixed refusal. A failed transport pull returns PULL and retains
the typed cause on the reader for the Dart driver.

Media3Session.protectedInput restricts that path to one reader. A seek
closes the earlier reader before reopening the same source. If a Dart
read is still in flight, the new loader waits up to 15 seconds for its reply
(TVM-DRAIN on timeout). It discards late bytes and preserves a terminal
refusal. Revocation wakes the loader without waiting for the platform thread.

TVM-POST means the platform queue rejected a task. TVM-DISPATCH means
posting threw. TVM-SEND identifies a failed channel invocation, TVM-CHANNEL
an error reply, TVM-HANDLER an absent handler and TVM-REPLY an unexpected
reply. These codes never include platform exception text or reply contents.
The Flutter loopback and JVM channel tests exercise the
two sides separately. The JVM session suite uses scripted Media3,
Android and Flutter interfaces to check native commands and lifecycle.
MainActivity installs the setup-only Media3Host. It accepts focus requests
and rejects every media command. The separate playback constructor needs
a Flutter TextureRegistry. No Flutter message can enable this constructor
or supply a surface. Keep the setup player disabled until the
PlayerEngine binding, rendering, integrated runtime checks and user-facing
recovery are ready.

AndroidMediaReader.startSession follows a successful reader start. The
caller supplies a positive command deadline. The
focus channel carries only the increasing grant ID, format (ts for live
TS and supported HLS, mp4 or mkv for files) and validated byte count or
-1 for sequential input. Play, pause, status and stop take only the ID.
Seek adds a millisecond position. Android checks each command against
the active grant. A replacement, abandonment, focus loss, Home or detach
retires the previous session. A pending command is cancelled on the Dart
side and its late response cannot affect a subsequent tune.

Observe the reader's terminal future before startup. A PENDING reply means
teardown is in progress and the terminal event owns the result. The event
contains the grant ID, player code, optional input refusal and cleanup.
A natural end has no player or input code. A cancelled future result is
null. Preserve the typed Dart reader failure for transport errors. Separate
codes identify surface lookup failure (TVM-TARGET), command delivery
failure (TVM-COMMAND), an expired command deadline (TVM-DEADLINE),
a missing terminal event after PENDING (TVM-ENDTIMEOUT),
an invalid response (TVM-RESPONSE) or terminal payload (TVM-TERMINAL).
The first PENDING reply starts a separate wait of one command deadline.
Close the protected input immediately and wake in-flight commands.
Further polls stay local and cannot replace the event or extend the wait.
Home and detach cancel that wait immediately.
Discard the grant on these failures before starting another tune. The
channel translates unknown duration to null for the Dart player.

The separate debug probe below exercises the existing
surface and lifecycle tests. It does not establish Media3 playback,
hardware rendering, speaker output or sync.

The video output owns one Flutter texture across preview and full screen.
It binds the renderer to a fresh surface after Android reclaims the previous
one. Cleanup invalidates outstanding frame callbacks before unbinding. Late
subscribers receive only the current texture. JVM tests use disposable
targets and delays, including loss before submission, replacement and
exceptional cleanup. The Flutter tests simulate the platform messages.

Only a debuggable host registers the video probe. It accepts a numeric request
ID and opens one generated 478-byte WebM from memory. The codec worker
uses Android MediaExtractor with a private MediaDataSource. It requires one
160 × 96 VP8 track with exactly two sync samples at zero and 500 ms.
It checks both sample sizes and SHA-256 digests against the original
keyframes before sending either to MediaCodec. The synthetic pictures
alternate every five frames at ten frames per second.

A second MediaCodec receives one generated G.711 mu-law packet per
picture. Each 100 ms packet contains 800 mono samples at 8 kHz. The
400 Hz square wave changes polarity on each packet boundary. A silent
sink checks the output format, timestamp and each signed PCM16 sample
while Android owns the buffer. It never opens a speaker or sends audio
data to Flutter. A busy video input retains its paired audio packet
without submitting it again. The decoder can have at most 16 packets
of unconsumed audio. Both tracks drain independently and close on the
same worker before a replacement can start.

Natural completion also requires audio end-of-stream and exactly 96,000
validated samples for the current binding. The debug channel reports
only that count and the lease ID. A missing, duplicate, stale or partial
count fails the integration check. Audio decode, timestamps, format,
sample content, completion and release have distinct failure stages.
The JVM suite simulates both codecs with a reference mu-law expansion.
The Android integration target still needs native execution. This
does not establish audible output, device sync or production playback.

Unbinding closes the reader immediately. Native reads can copy at most
the clip size and hold no lock during extraction. The worker releases the
extractor on every path before any decoding. JVM tests simulate the
extractor to check short reads, invalid ranges, interrupted access, corrupt
samples and failed cleanup. Running the integration target on Android
exercises the platform extractor as well as the codec.

The probe accepts no external bytes, files or URLs. The integration test
drives it through the same Android playback and media focus guard as the
app. Run it on an idle test target, since the guard requests audio focus
even though the fixture is silent.
A single codec worker serialises release and rebind without blocking the
UI thread. It tracks at most 16 outstanding timestamps across accepted
inputs and submitted pictures. These ordered VP8 samples do not require
frame reordering. A busy input keeps its sample and timestamp while the
worker continues polling output. Only a matching rendered callback retires
that timestamp and any earlier submissions.

After 120 accepted pictures the worker submits one end marker. MediaCodec
can signal the end on the last picture or in a separate empty buffer.
Natural completion requires that signal, the final rendered timestamp
and successful release. Two seconds of input backpressure or an unfinished
two-second drain fail the probe. The debug channel distinguishes input
timeout, end submission, end output and drain timeout. Stop, surface loss
and backgrounding cancel pending work. The integration contract exercises
both explicit Stop and natural completion at 12 seconds of media time.

The close reply waits for queued codec releases, including those from earlier
bindings. Release failure, engine detachment and a two-second release timeout
are separate outcomes. A failed extractor or codec release on a retired
surface stops the entire session. The worker records the failure before
the next binding can start, even if the platform has yet to process the
failure message. A failed session cannot report natural completion or be
reused. A different session owns its own release state.

The test-only player opens after two distinct synthetic pictures reach
the surface. It checks rendered timestamps, one tune and one texture at
each step from preview to full screen and back. Losing the surface puts
the player into buffering until a fresh binding makes progress. Stalls
fail the tune. A replacement waits for successful native release.
Flutter tests cover Home while opening, focus loss and denial, stale
callbacks, failure after startup and replacement during release.

Android sends rendered timestamps to the player as they arrive. These
callbacks measure delivery to the output surface. They cannot verify
the composited picture, GPU acceleration, audio sync, sustained performance
or fallback. The JVM and Flutter tests use simulated codec events and
platform messages. The normal setup player still
refuses playback before requesting any provider media.

The reset test reopens a library with a pending reset, interrupts the first
vault clear and uses Select to retry. It checks for a clean setup on relaunch
and republishes the same IDs to detect stale preferences or history.
These checks use one app revision. Installation of a signed update remains
a separate device check. The SDK integration test dependency is development-only.

## Unsigned build

Install Android command-line tools under `cmdline-tools/latest`, platform 36,
build tools 36.0.0 and NDK 28.2.13676358. Set `ANDROID_HOME`. Flutter supplies
the Gradle wrapper. The wrapper verifies the pinned Gradle 9.5.0 distribution.
The build also needs the pinned Android engine artifacts, Gradle dependencies
and the two hash-checked SQLite native assets. A populated Dart package cache
is required for locked offline dependency resolution.

```sh
bash apps/guidecast/android/build_unsigned.sh 1
```

Use a larger positive build number for each update. Both splits use that
number as the version code, with Flutter's ABI offsets disabled. The helper
requires minimum SDK 25 and target SDK 36 in each merged manifest. It also
checks that TV Home can resolve an enabled, exported activity without a
caller permission, URI or MIME type. Touchscreen
and simulated touch (`faketouch`) must be explicitly optional at the top level,
as must any direct multitouch declarations. Android requires every member
of a feature group. If groups are present, at least one must work without
touch or simulated touch. Any device configurations must also offer an
alternative that needs neither a finger nor a stylus.

Each split must contain one copy each of `libapp.so`, `libflutter.so` and
`libsqlite3.so` directly under `lib/<abi>/`. The helper checks the ARM ELF
headers of all native libraries and the absence of signing blocks. It checks
the Android ELF notes in Flutter and SQLite for a minimum API of 25 or lower.
The pinned Flutter engine reports 21 on ARMv7 and 24 on ARM64. Both SQLite
3.9.3 assets report 24. These are link-time requirements. They do not
establish runtime behaviour on the Fire TV.
For each APK, AAPT2 resolves the manifest's transfer policy through the
compiled resource table. The check requires a single default XML file and
verifies all nine domain exclusions for both cloud backup and device
transfer using APK Analyzer. The helper clears stale unsigned checksums
before inspection. Only after both packages pass does it write
`SHA256SUMS.unsigned` beside `app-armeabi-v7a-release.apk` and
`app-arm64-v8a-release.apk` in
`apps/guidecast/build/app/outputs/flutter-apk/`. Finally, the build checks
that SDK `apksigner verify` explicitly rejects each unsigned output. A missing
tool, an execution error or a certificate mismatch cannot pass that test.

No variant configures a signing identity. The unsigned outputs cannot be
installed directly. Keep signing material and the stable certificate record
outside this repository. A separately authorized private distribution must
verify that certificate and generate new checksums over the final signed
bytes. Never distribute a debug build, credentials, logs or test data.

## Verify a privately signed update

For a separately authorized update, put the two final APKs with the names
above in a private directory outside this checkout. Set `ANDROID_HOME` to
the absolute path of the trusted SDK described above. Take the previous
build number and the public signing certificate's SHA-256 digest from the
independent installation record. Use 64 hex digits without separators.
Never derive the trusted digest from the APKs under test or supply key
material. Take the expected new build number from the build record.

For example, to check an update from build 1 to build 2, run

```sh
python3 -B apps/guidecast/android/verify_update.py "$APK_DIRECTORY" 1 2 "$CERTIFICATE_SHA256"
```

The read-only helper checks for an increasing version, reruns the package,
TV manifest, native library and transfer policy checks on both files, and
requires a single matching certificate. It verifies the v2 signer on API 25
and checks API 25 and later together to detect a changed signer on newer TVs.
It rejects rotation, ambiguous SDK reports and changes during inspection.
Success prints two `SHA256SUMS` lines for the final bytes. Keep these with
the corresponding private downloads and verify them before installation.
On failure, withhold both APKs and recheck the build and certificate records.

The local tests use synthetic ZIPs and simulated SDK reports. The unsigned
job exercises only actual rejection. A signed pair, private distribution
and an in-place device upgrade remain unverified until tested separately.

## Post-merge device checks

Repeat the following on the API 25 armeabi-v7a Fire TV Stick 4K and a newer
arm64-v8a Android TV. Keep #228 open until the owner records the results.
Private signing and delivery are tracked separately in #192.
Use an isolated lab profile, synthetic fixtures and an authorized external
test signing setup. The unsigned build helper cannot perform these steps.

1. Run the full integration target on each device in the lab's externally
   signed **debug** harness. Set `DEVICE_ID` to the lab device identifier
   and run the following from `apps/guidecast`.

   ```sh
   flutter test --no-pub --reporter expanded -d "$DEVICE_ID" integration_test/android_contracts_test.dart
   ```

   Flutter uses debug key names to simulate Select during reset. Collect the
   full Flutter runner result and check its exit status. Some instrumentation
   result maps list only `testWidgets` cases. Confirm that the plain Dart
   `test` cases for the vault, loopback network, SQLite, offline reopen and
   Keystore ciphertext placement all ran and passed alongside the reset
   and retry widget test. Record missing results as unverified. Check an
   actual Keystore denial separately and verify that restoration stays blocked.
2. For the separate release check, install a trusted release build on an
   empty profile. Launch from TV Home using a basic physical remote.
   Enter synthetic details through the system keyboard. Close
   and reopen the keyboard, decline an insecure origin and confirm zero
   requests, then sign in and finish the initial import from a controlled
   fixture. Save a movie, change the group order, hide a group and
   protect the movie's group.
   Use a disposable fixture with seeded progress for the history check
   because this setup build has no playback binding.
3. Stop the app, disconnect the fixture, reopen and confirm the local library.
   Update in place with the next build using the same identity. Preserve app
   data during the update and verify the login, saved item, group order,
   hidden preferences, progress and locks offline. Check a wrong PIN, a
   correct PIN and relocking with the same protected favourite.
4. Confirm cloud backup and device transfer exclude the installation. A fresh
   destination must open setup without the account, catalog or verifier.
   Interrupt a staged vault replacement on a disposable profile and check
   that the previously committed record still opens. Exercise reset only on
   that profile and verify a clean relaunch.

Record only revision, OS, ABI, build number, stage and sanitized outcomes.
Physical remote input, native Keystore behavior, signed upgrades, backup
transport and playback remain separate device checks. The Android player
binding belongs to the full TV viewing story.
