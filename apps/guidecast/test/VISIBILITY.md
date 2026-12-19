# Playback during macOS window changes

[Issue #132](https://github.com/kieranmchall/guidecast/issues/132) affects ordinary app switching as well as native full screen and Spaces. Use only the generated media below. No personal account, passwords, network service or installed profile is needed.

## Automated checks

From `apps/guidecast` with the pinned SDK, workspace dependencies, ffmpeg and libmpv installed, run

```sh
flutter test --no-pub test/visibility_test.dart test/visibility_media_test.dart
```

The [signed-in tests](visibility_test.dart) exercise the real library policy and playback controls with a scripted player. They send lifecycle messages through Flutter's channel, including changes faster than a frame. The [motion test](visibility_media_test.dart) separately checks a loopback live feed, film and episode through the production player. It checks start counts, generation, audio selection, decoded frames and advancing time.

The pinned engine at `493b58a7f9` handles activation and application occlusion in `FlutterEngine.mm`. A key-window change alone does not establish that a window was hidden. Resigning active sends inactive when visible and hidden otherwise. Losing the visible occlusion flag also sends hidden. Becoming active can recover visibility from the window. Flutter can add intermediate inactive events. Before the fix, hidden alone stopped both players. A delayed return of focus to the picture could also disturb Flutter's parked focus while the controls timed out.

On a hosted Mac runner, the [AppKit probe](visibility_macos.m) opens two temporary windows in separate processes. It transfers activation with a partial cover, fully covers the first window, uncovers it before returning focus, then requests native full screen and exit. It never sends global keystrokes, enumerates other apps or captures the desktop. Each line contains elapsed milliseconds, a fixed event, and four bits for app active, window key, app visible and window visible. Compare the key and app events. Confirm loss of activation while visible, invisibility while covered, a return to visible before activation, and both full-screen notifications separately. Record transitions without those observations as unverified.

[Replay](visibility_macos.dart) maps the observed notifications using the pinned engine rules. This exercises the signed-in Flutter tests, separate from the probe windows. Neither event replay nor a player clock establishes continuity of a displayed picture or audible sound. A runner without a usable window session cannot establish native behaviour. On an isolated Mac desktop the probe can also be selected explicitly with `flutter test --no-pub --dart-define=GUIDECAST_TEST_WINDOWS=true test/visibility_test.dart`.

## Idle sleep during focused playback

The Mac entry point observes the shared engine through the signed-in session.
A playing phase and a fresh picture from the same tune are both required.
Only a resumed app holds the display and system idle activity. Losing focus
or visibility releases it even when playback continues. Pause, buffering,
failure, stop, end, replacement and session close also release it. This
does not change power settings, simulate input or override explicit sleep
or lock. The setup-only hosts do not install this binding.

Run `flutter test --no-pub test/playback_activity_test.dart test/visibility_test.dart`
from `apps/guidecast`. The signed-in tests check live preview, expanded
playback, films and episodes, including the AppKit event replay above.
From `packages/shared/player/player_mpv`, run
`flutter test --no-pub test/playback_activity_test.dart` on macOS.
The native checks resolve both production symbols and verify the exact
options, refusal, ownership and release using a substitute process object.
They do not make the runner sleep or establish physical display behaviour.

A failed idle request leaves playback running. Open **Settings** to see
the problem and its code under **Library and navigation**. No message
appears over video. For `AW101` update Guidecast to restore Mac sleep
controls. If the Mac declines the request (`AW102`) or Guidecast could
not start it (`AW100`), start playback again and keep Guidecast in focus.
Opening Settings can stop live playback. Select the channel again or
resume the movie or episode. On a new tune the warning clears after a
fresh picture and a successful request. If a release fails (`AW103`),
quit and reopen Guidecast. A new request cannot confirm release of the
previous one. Report the code if the problem recurs.

The signed-in Settings tests check each remedy, accessible code and retry
using a synthetic player. The [desktop](goldens/desktop_playback_activity.png)
and [compact TV](goldens/tv_playback_activity.png) captures exercise both
layouts with the same injected Mac binding failure.

## One-window playback check

Use a disposable Flutter macOS debug runner with a window session, loopback access, libmpv and ffmpeg. Use [test/visibility_host.dart](visibility_host.dart) as the debug target instead of the installed app entry point. In an already configured runner the target argument is `--target=test/visibility_host.dart`. The repository's headless test shell alone cannot run this check. Do not modify signing, entitlements or network policy to run it.

The target creates an in-memory library, a moving clock and a quiet generated tone. Each feed lasts two minutes. Use a fresh launch per transition and media type. Select **Live TV → Motion**, **Movies → Motion → Play** or **Series → Motion → Season 1 → Episode 1 → Play episode**. Wait until a moving picture and one opening are visible. Capture a baseline for five seconds. Do each action twice, then repeat rapidly with controls showing and hidden.

| Action | Observe independently |
| --- | --- |
| Switch to another app on the same desktop with part of Guidecast visible | Picture and tone continue. Typing stays in the other app. Return without any playback action. |
| Cover the entire window, wait five seconds and uncover before switching back | The tone and playback time continue. The newly visible frame shows the current time before focus returns. |
| Use the green window control or Control–Command–F to enter and leave native full screen | The picture fits both sizes, with one tone. Expanding an in-app preview is a separate control. |
| Switch to another Space for five seconds and return | Audio and time advance. The picture immediately shows the current frame without another open. |

Repeat with a paused film and episode. Neither should start playing. Check explicit Stop, quit, account reset and protected-group expiry separately with the automated negative controls. Hidden macOS playback retains only authorised content. Paused or detached lifecycle events and hidden events on other platforms still stop playback. System sleep is a separate observation from a Space change.

For each case report the revision, macOS and SDK versions, media type, controls and pause state, timed app/player event order, start and range count deltas, generation stability, time before and after, and whether sound and the visible clock continued. There must be no stop, close, second opening, extra start or generation change during the transition. Record texture and decoded counts separately. Audio selection does not prove speaker output. Discard a truncated trace or one exceeding the three-minute observation window. Use only the fixed [trace](visibility_trace.dart) fields and pass, fail or unverified observations. Omit paths, hostnames, video, screenshots and raw logs.
