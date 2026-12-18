# Playback during macOS window changes

The [#132 investigation](https://github.com/kieranmchall/guidecast/issues/132) needs two independent captures from a real macOS host. Native full screen and switching Spaces may emit different lifecycle events. Keep the [library policy](../lib/library.dart) unchanged until those events have been correlated with playback.

## Controlled baseline

From `apps/guidecast`, run `flutter test --no-pub test/visibility_test.dart`. The [fixture](visibility_test.dart) uses the signed-in library, a memory catalogue, an offline transport and a scripted player. It injects individual lifecycle callbacks to isolate their effects. It makes no claim about the callback sequence sent by macOS.

| Input | Expected observation on the current base |
| --- | --- |
| Two inactive → resumed cycles with window resizing | One open and no stop. Paused movies and episodes stay paused. |
| Hidden, paused or detached in isolation | Live preview, movie and episode each stop. Resume does not reopen them. |
| Group relocked while inactive | Playback stops before resume. The group stays locked. |
| Hidden followed by five minutes of elapsed time | The grant has expired on resume, even without timer delivery. |
| Explicit stop or library teardown | Exactly one release. Library teardown closes the player event stream. |

The hidden case documents a possible cause of the report. If the visibility policy changes, retain the negative controls and split genuine backgrounding from the confirmed transient sequence.

## Native capture

1. In a local test build of the Mac host, attach the [observer](visibility_trace.dart) to the session's player before starting a synthetic fixture. For example, create `final trace = VisibilityTrace(session.player);` in the test host after Flutter binding initialisation. Keep the probe out of release code. Do not use a provider account.
2. Play a continuously moving synthetic live channel with a visible clock and audio. Start a fresh trace for each case. Use the green window control or Control–Command–F to enter and exit native full screen. In a separate run, swipe away to another Space, wait briefly and return. Repeat each transition twice with a movie and an episode, both playing and paused. Include explicit stop, quit, account reset and protected playback expiry controls.
3. Inspect `trace.records` locally after callbacks settle. Before ending the run, check `trace.truncated` and discard incomplete samples. Call `await trace.close();` at the end. The trace keeps at most 64 lifecycle and player state callbacks with elapsed milliseconds. `player.closed` records stream closure. A second `player.opening` signals a new open. Compare ordering with the first observed stop and verify that synthetic server request counts stay consistent with one tune.
4. Record only fixed event labels, elapsed times and pass/fail observations per case. Check audible continuity, advancing position, picture placement on resize, return to a current frame, persistent pause and Back independently. Callback receipt time alone cannot establish any of these outcomes. Keep addresses, identifiers, account data and media out of results.

Native full screen, Spaces, display, audio and network continuity remain unverified until those Mac checks are performed.
