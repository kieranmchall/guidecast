# Guidecast for Windows x64

Target Windows 10 and 11 with a standard local account. This is an **unsigned private build**. No publisher identity is verified. Windows may warn about an unknown publisher. Keep Windows security controls enabled. A matching SHA-256 checks integrity only when the expected digest came through a trusted channel.

## Build and check

Use x64 PowerShell 7.2+, Flutter 3.50.3 with Dart 3.14.3, Visual Studio 2022 Desktop development with C++ including the Windows SDK, CMake and x64 Visual C++ redistributable files. The synthetic TLS test requires OpenSSL on PATH. The host check uses Visual Studio’s x64 dumpbin to check the staged release executable and DLLs against the same dependency list as the installer. Start in a clean checkout at the repository root with no provider variables set.

```powershell
flutter pub get --enforce-lockfile
./apps/guidecast/windows/check.ps1
```

The helper runs all network, database and vault suites, including real SQLite migration and rollback, plus the host setup, catalogue and PIN tests. The Windows vault tests use disposable account handles, exercise a second process and check that deletion removes every fragment. Denial and interrupted cleanup use injected failures. In Windows CI a separate native test checks local persistence, DPAPI decryption with the correct target, refusal with a different target and cleanup. It addresses only one newly generated synthetic item.

Windows CI builds the [library scale benchmark](../test/LIBRARY_SCALE.md) as a standalone Dart AOT bundle. Run `dart apps/guidecast/test/windows_library_scale.dart` from the repository root to repeat it. Allow up to three minutes per build and five per invocation. The one-shot and pre-opened controls run separately from the Windows session reader. Its first search includes worker startup and its report records shutdown separately. Each run uses disposable SQLite storage and verifies 20,000 channels, 100,000 movies, 20,000 series and 1,000,000 programmes before and after refresh.

The report includes import and refresh times, database size, peak process memory, five Home reads, and three sets of 100 guide windows and searches. The second set runs alongside refresh. The third set starts after refresh and checks that results use the updated titles. The overlap count shows how many searches started before publication finished. Missing samples, no overlap or an unexpected report fail the check. These measurements cover storage and use cases only. Rendered latency and installed playback require separate evidence.

The Windows check warns for each series that misses the 500 ms target. For each slow search it reports the one-based input number, synthetic query class (0 programme, 1 movie, 2 next page, 3 absent, 4 channel), whether refresh was still running at dispatch, start, individual read durations, page validation and access checks, and total microseconds. Earlier read attempts were invalidated. A warning means the performance target was missed even when the functional job passes. Use the four publication start and finish pairs (channels, movies, series, guide) on the same refresh clock to check overlap. Overlap alone does not establish the cause of a delay.

For slow inputs, each `Slow snapshot` row splits one attempt into caller queueing before the adapter, grant capture and request preparation, worker dispatch, read-only open, session setup, query and result construction, transaction end (`end_us`), connection teardown (`close_us`), reply to the caller, and remaining page handling. The one-shot control ends the read transaction and closes the connection before delivery. Both persistent readers roll back the per-request transaction and verify the temporary grants are gone before returning each page. These are elapsed times. A slow reply includes scheduling and a slow query can include I/O or waiting. Neither identifies a particular lock. The separate final access checks still count toward the total. Only the synthetic benchmarks collect these timings.

The [Windows viewing suite](../test/windows_viewing_test.dart) runs the signed-in Flutter library with the Windows platform selected, a synthetic offline catalogue and a scripted player. A fixed 1920 × 1080 display gives 1920 × 1080 logical pixels at 100% and 1280 × 720 at 150%. It checks guide focus and a single session through pointer and keyboard expansion, then movie and episode playback, pause, keyboard and pointer seeking, and focus on return.

Run `flutter test --no-pub test/windows_viewing_test.dart` in `apps/guidecast`. To inspect the synthetic frames, set `GUIDECAST_EVIDENCE` to an existing private output directory. Each compressed RGBA capture is 1920 × 1080 and includes the scale, content type and action in its filename. The tests register the SDK's Roboto under the Windows theme's font family to make captures deterministic. Native font metrics, Windows display changes, decoding, GPU presentation and packaged playback require separate evidence.

System sleep can leave window visibility unchanged. The Windows runner forwards suspend to Flutter as hidden so that the existing host stops playback, saves progress and starts the PIN timeout. An automatic wake alone does not request a foreground transition. A visible window behind another app becomes inactive on user wake so it can conceal expired content before repainting. Its original PIN timeout continues until activation. A visible, active window can resume after a user wake or subsequent activation. Returning to the library does not automatically reopen the stream.

The [native contract](test/power_lifecycle_test.cpp) exercises synthetic power and activation messages in Windows CI. The [Flutter suite](../test/windows_sleep_test.dart) replays lifecycle messages against live preview, expanded live TV, a movie with a pending seek and a paused episode. It also checks foreground retuning and elapsed-time relocking before the first frame. These checks do not suspend the machine or measure native media teardown, OS delivery timing or compositor output.

### Texture registration and teardown

The [player adapter](../../../packages/shared/player/player_mpv/src/windows_texture.h) defines `RegisteredD3d11Texture` for a future Windows renderer. It binds the three functions in Flutter’s generated `flutter_texture_registrar.h`. One registration keeps the same positive 64-bit ID across size changes. It offers a completed BGRA surface before notifying Flutter. Missing registration, a rejected ID, invalid input and a failed notification have separate outcomes. A successful notification only schedules work. It cannot establish that Flutter displayed the frame.

The owner must keep the engine and registrar alive through teardown. Save the future from `Unregistered()` on a successful registration. Call `Stop()` before releasing the owner and observe completion asynchronously. Never block the platform or raster thread waiting for it. Stop rejects new publications and raster requests. In-flight notifications retain the registration until they return. The adapter transfers the callback state to Flutter’s unregistration completion so the raster thread can finish opening the surface it borrowed. Completion requires both the callback and return from the unregister function, which can invoke the callback inline.

The [Windows texture contract](../../../packages/shared/player/player_mpv/test/windows_texture_test.cpp) injects a registrar with Flutter’s C signatures. It checks failed registration and notification, a concurrent stop, inline and deferred completion, and replacement while the previous callback is pending. After the host build Windows CI uses the Windows SDK’s software D3D11 device (WARP) to draw alternating red and blue frames at 480p, 720p, 1080p and 2160p. It exercises both direct callbacks and the injected registrar, copies the returned textures to staging memory and checks pixels across the image. A held 4K frame must survive a resize and a burst of updates.

The Windows app still uses software presentation. The test does not run a Flutter engine, exercise a hardware GPU or load libmpv. Live registrar and engine shutdown ordering, graphics device interop, producer synchronization and actual display updates remain unverified. To repeat the native test on Windows after building the host, run these commands from the repository root.

```powershell
cmake -S apps/guidecast/windows/test -B apps/guidecast/build/windows/texture-test -G 'Visual Studio 17 2022' -A x64
cmake --build apps/guidecast/build/windows/texture-test --config Release --target windows_texture
./apps/guidecast/build/windows/texture-test/Release/windows_texture.exe
```

### Packaging and installer checks

The host test uses the Windows vault and a loopback server that shuts down before offline restore. It reopens the same data directory to simulate replacement of the app and exercises extra guide removal and database rollback. The helper checks the version, architecture and unsigned status of a release runner built from `lib/main_windows.dart`. That runner alone lacks the decoder. Do not distribute it.

Every staged host, including the release build in Windows CI, must contain the [player hook](../../../packages/shared/player/player_mpv/hook/build.dart) binding for `package:player_mpv/src/engine.dart` in the `windows_x64` section of `NativeAssetsManifest.json`. Staging requires exactly `["system", "guidecast_mpv.dll"]`. A missing entry, a different mode or name, or any directory in the name stops staging. Only the two storage bindings change in the staged copy. The host-only installer tests carry the player mapping without shipping a decoder or invoking playback.

[Packaging fixtures](test/packaging.ps1) use the same [validation and staging code](packaging.ps1) as the installer. They check SHA-256 verification, ZIP entries and traversal, AMD64 headers, staging in a new directory, preservation of unrelated native assets, bridge declarations, import and export tables, rejection of unbundled DLLs and sidecar contents using inert files. No decoder is loaded or installer generated during this check.

The separate [installer test](test/installer.ps1) runs only on a fresh GitHub-hosted Windows runner in the owner's pull request job. It uses Inno Setup 6.7.3 and the production installer script to package two versions of the unsigned x64 host. It checks both checksums, a clean per-user install, the Start shortcut, file hashes, an in-place upgrade, refusal of the older installer in both the same and a different folder, and uninstall. The test refuses any existing profile or installation.

The first launch creates a random installation handle. A [test-only fixture](../test/windows_installer_profile_test.dart) uses that empty Windows vault and a fresh library ID to seed a synthetic saved login, local SQLite catalogue, guide, favourite, hidden group and PIN protection. Its only origin is reserved on loopback for the whole test. Any pending connection fails the check.

Before and after the upgrade, the test waits for the installed executable’s first Flutter frame and verifies that the host holds the profile lock and opens the saved database until clean exit. After both refused downgrades and uninstall, the fixture reopens the library through the Windows host, verifies the rows and preferences, checks wrong and correct PINs and exercises storage reset. Before seeding, the fixture checks the reset marker, every slot including the reserved subtitles slot, and both fragment banks without completing any pending deletions. Verification requires the synthetic login and PIN and rechecks ownership before reset. Cleanup requires the original installation handle, the fixture’s ownership marker and an empty vault. If verification fails with records left behind, the disposable runner retains them until teardown. Ordinary Flutter tests use a temporary directory and a fake vault for this fixture.

The offline verifier first checks that the upgraded library retains a manual station and its +25 minute correction (+30 minutes for the source, −5 for the channel). It temporarily selects the automatic match at the same offset, then restores the manual station with a −25 minute correction (−30 and +5). It rolls back a staged guide replacement. The installed host opens that library again and exits. A fresh verifier must find the earlier programme time and the last good schedule before restoring the original settings for the downgrade and uninstall checks.

At each step the guide and Search must agree, preserve the original UTC slot and reject stale results. Unlocking a movie group must leave a live group with the same ID locked. Unlocking the live group reveals its favourite and programme. Relocking hides both linked stations and invalidates the last result. The installed process proves that it opens and releases the saved library. The verifier checks the data through the Windows host adapter. It cannot establish what the installed window displays.

Before opening that database for verification or removing it after reset, the fixture checks its SQLite file, rollback journal, WAL and shared-memory file for its synthetic username, password and loopback origin in UTF-8 and UTF-16. It rejects files above 16 MiB for this tiny profile and never reports matching bytes. This check covers those markers in those files only. Rehearse the fixture with isolated SQLite and a fake vault using `flutter test --no-pub test/windows_installer_profile_test.dart` from `apps/guidecast`.

The two builds use the same database schema. This checks offline restore across an installer upgrade. Live sign-in, UI interaction, standard-user behaviour and playback with the reviewed media package need separate evidence.

## Create a local installer

Increment [version.txt](version.txt) for each new build. Use three numeric components plus a positive build number, such as `0.1.0+1`. The fourth Win32 version field is the build number. Keep the stable installer AppId and data location across upgrades. If the first install used a custom directory, use that same directory on upgrade. Setup refuses another destination while this user has a registered installation because both copies would share one profile.

Use Inno Setup 6.3+ and an x64 MinGW-w64 UCRT toolchain with GCC, static winpthreads and objdump. Supply a separately reviewed, SHA-256-pinned ZIP containing **only** the five files below, with forward slashes and no directory entries. Do not derive the trusted digest from an unverified archive. The repository supplies no third-party decoder binary. Confirm licence, notices and source distribution requirements for the exact build before sharing any installer.

```text
libmpv-2.dll
include/mpv/client.h
include/mpv/render.h
include/mpv/stream_cb.h
NOTICES.txt
```

Use matching libmpv client API 2 headers and a Windows x64 DLL with FFmpeg, codecs and other non-system media libraries linked in. Include all applicable notices and source information in NOTICES.txt. The packaging script checks the input hash, architecture and import tables, builds the [existing bridge](../../../packages/shared/player/player_mpv/src/bridge.c), stages only the app, runtime, media and notices, and calls Inno Setup. [The export check](../../../tool/windows_bridge_exports.dart) generates a temporary linker definition only when the [Dart native declarations](../../../packages/shared/player/player_mpv/lib/src/native.dart) and C `API` definitions agree on names and supported native types. It checks the compiled bridge’s GNU objdump address and name tables before packaging. Missing, extra, unnamed or forwarded exports stop the build.

Before Inno Setup runs, the checker also compares the compiled bridge’s named imports from `libmpv-2.dll`, including `mpv_create`, with the staged decoder’s exports. It requires a direct, nonzero address for each exact name. These static checks never load the supplied library. Windows loader behaviour and playback still need installed validation.

Every imported DLL must be staged or explicitly listed as a supported Windows system DLL or API contract. A runtime installed into System32 on the build PC does not establish availability on a clean machine. Verify a newly encountered dependency against Windows 10 and 11 before extending the allowlist. The installer requires no system mpv installation. It has no signing or upload step.

```powershell
./apps/guidecast/windows/package.ps1 `
  -MediaArchive 'D:\reviewed\mpv-x64.zip' `
  -MediaSha256 $reviewedArchiveSha256 `
  -MinGWBin 'C:\msys64\ucrt64\bin' `
  -InnoCompiler 'C:\Program Files (x86)\Inno Setup 6\ISCC.exe'
```

Find `Guidecast-<version>-windows-x64-unsigned.exe` and its `.exe.sha256` alongside each other in `apps/guidecast/build/windows/installer/`. In that directory, compare the following output with the trusted digest and check the signature status is `NotSigned` before installing.

```powershell
$file = 'Guidecast-0.1.0+1-windows-x64-unsigned.exe'
(Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash
(Get-AuthenticodeSignature -LiteralPath $file).Status
```

Close Guidecast and run the installer as the same standard user. Launch Guidecast from Start. The installer updates binaries under `%LOCALAPPDATA%\Programs\Guidecast` and refuses older versions. Uninstall removes program files. For an intentional data wipe, complete the app's confirmed reset **before** uninstalling.

## Storage and recovery

Before starting Flutter, the Windows runner loads the credential and SQLite DLLs from its own directory and verifies their locations. Dependencies resolve only from that directory and Windows System32. A loaded DLL alone cannot establish account restoration. The installer check also requires the host to open the specific library named by the saved login.

The native runner resolves the current profile's Local AppData known folder and locks the Guidecast directory against a second process. It accepts no command-line storage override. The random installation handle, per-library SQLite database and settings reside in `%LOCALAPPDATA%\Guidecast`. They need no Mac data, cloud identity or roaming profile.

Windows Credential Manager holds the provider login, optional guide address and salted PIN verifier. Each target includes the current user SID, an opaque handle and a fixed slot. WinCred's [local persistence](https://learn.microsoft.com/windows/win32/api/wincred/ns-wincred-credentialw) retains records for later sessions of the same user on this machine. The adapter first encrypts each value with current-user DPAPI bound to its exact target. No plaintext fallback exists. As with other same-user storage, this does not protect against malicious software running as that user.

Short values use one atomic write. Longer values up to the vault's encoded 64 KiB limit switch between two bounded sets of encrypted pieces with a single final write. A failed or interrupted replacement can leave inactive encrypted pieces. Individual deletion first replaces the active item with an encrypted deletion marker. The adapter sweeps both sets and removes the marker last. After an interruption the next read retries cleanup and treats the value as missing. A database rollback can restore the old value. Full reset requires every deletion to succeed. The existing database reset barrier and an encrypted pending marker prevent partial cleanup from exposing the old library. Retry after restoring storage access. Do not remove account metadata manually. An empty database and opaque installation handle may remain after a completed reset.

For a startup failure, quote only the displayed code. Its optional suffix identifies profile lookup (`P`), folder creation (`D`), folder validation (`I`), the instance lock (`L`), the credential component (`V`) or SQLite (`B`). For example, `W103L` means another instance holds the lock, `W104L` means access was denied and `W110L` indicates a drive or I/O error. Component errors identify missing files (`W111`), invalid files or locations (`W112`) and denied access (`W113`). Unknown errors retain the stage under `W114` for loading a component or `W107` for opening a profile. No path or raw Windows error appears in the code.

## Installed validation still required

On **both Windows 10 and Windows 11 x64**, use a disposable standard account with no development tools or system decoder. Record OS, version and redacted outcomes only. A host build or simulated reopen alone cannot establish these checks.

1. Verify installer integrity and unsigned status. Install build A without elevation. Check the Start shortcut, local launch, app-local runtime and media DLL loading, including when launched from a different working directory.
2. Sign in to a synthetic loopback service and import all sections. Save a favourite, set a PIN and protect a group. Disconnect the simulator, quit and reopen. Confirm the favourite is available and protected titles remain hidden after a wrong PIN. Verify the correct PIN unlocks only that group.
3. Reboot, check offline restore, then install newer build B while offline. Verify the same account, library, settings, progress and PIN restrictions. Verify a second Windows user starts empty. Test an attempted downgrade and a denied vault read on a disposable profile. Restore access and retry.
4. Cancel reset and verify data survives. Confirm reset, quit and reopen. Check setup returns, the old catalogue, preferences, restrictions and history are absent, and the synthetic vault records are gone. Repeat with an interrupted reset and verify recovery completes before any old projection appears.
5. Exercise generated media separately. The current Windows bridge uses software presentation. Native picture delivery, audio, acceleration and display scaling require Windows validation. See [playback limits](../../../packages/shared/player/README.md) and the [release checks](../../../PLAN.md#release-checks).
