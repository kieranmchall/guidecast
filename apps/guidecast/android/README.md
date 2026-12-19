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

The native focus owner now holds one lazy PCM16 output per grant. Only
the current granted request can hand that output to a decoder. Home or
sleep stops the native output when the activity stops, even if Flutter
has yet to send its own stop. Returning only permits a new request.
Loss, replacement and explicit abandonment pause the track, discard queued
sound and release before relinquishing focus. A pending open cannot start
playing after cancellation. An unfinished or failed release blocks a
replacement. While allocation is finishing, `FOCUS-CLOSING` asks the
viewer to wait and retry. A failed release requires restarting Guidecast
(`FOCUS-RELEASE`). Neither case reaches the system focus request.

The Android AudioTrack adapter requests 100 to 250 ms of streaming buffer
for mono or stereo PCM16 at 8 to 48 kHz. A decoder can offer up to 20 ms
per nonblocking write and keeps the remaining bytes until accepted.
Natural completion waits for the playback head to reach the submitted
frame count. Unsupported buffer parameters and a failed minimum-size
query have separate codes. Both stop before opening a track.
A stalled write or drain fails after two seconds of polling.
JVM checks use a fake device for backpressure, cancellation, cleanup
ordering and fixed failure codes. Neither the silent probe nor the setup
player opens AudioTrack.

The native player can bind the output of one started synchronous audio
MediaCodec to the original foreground grant. Capture `MediaFocus.output`
on the platform thread before preparing the decoder. Pass that same grant
and an `AndroidAudioDecode` to `MediaFocus.bind` on the platform thread.
Only `STARTED` transfers responsibility for releasing the codec. The
input owner must serialize input on the same background Handler, stop
feeding on cancellation or completion and keep the worker running until
the decoder reports its result. The owner must discard stale completions.

Each turn polls without waiting or retries the unwritten suffix of one
direct buffer. The decoder checks the format on each data buffer, rejects
changes to sample rate or channel count and accepts at most 48,000 bytes
per buffer. Two seconds without output ends the attempt. Either a final
data buffer or an empty end marker can start the playback head check.
Loss stops the track on the platform thread. The worker returns any held
buffer and releases the codec before reporting completion. A pending or
failed codec release also prevents a new grant. The result keeps decoder
and device failure codes separate, even during cleanup. Each native codec
exception retains its operation, a fixed reclaimed, insufficient resource
or unknown cause, and any transient or recoverable flags. These flags
never trigger an automatic retry.

The JVM suite drives this adapter with simulated Android framework calls
outside the app source set. It covers both end markers, partial writes,
timeouts, concurrent loss, stale grants and independent release failures.
The protected input path, codec startup and propagation of these native
results through the player are still pending. This host exposes no new
channel input. Native execution, audible output and sync remain unverified.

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
