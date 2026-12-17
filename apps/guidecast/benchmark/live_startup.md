# Live startup measurement · #94

## Finding

Scheduling the fallback on the next event-loop turn brought the first picture forward by **980 ms at the median** when the synthetic fixture indicated HLS was unsupported and served MPEG-TS. The first matching picture appeared earlier in all 36 matched pairs. Individual savings ranged from 468 to 1,270 ms. This test isolates an application delay in that particular path. It cannot establish whether the owner's device takes that path.

Every selection starts with HLS. On an incompatible HLS event, `PlaybackSession` changes the format and calls `_reconnect`. The production timer waits one second before opening TS. The ordinary HLS samples never took that path. The HLS median time to picture on the fast source was 323 ms.

## Controlled timer comparison

For each round, delivery profile and keyframe interval the fixture ran an HLS control and two TS conditions. Both TS conditions received an explicit synthetic HTTP 415 response and requested the same generated TS content. The normal condition ran first in half the pairs. Each fresh session opened one channel and then switched to the other one. The 36 comparisons come from 18 pairs of sessions.

The test intercepts the one-second timer only during synchronous delivery of that fixture's HLS incompatibility event. Both conditions use the same observer. One preserves the requested delay and the other schedules a cancellable timer for the next event-loop turn. The session still selects the format and owns the retry budget, teardown and cancellation. The transport still performs all access checks. The clock, media pacing, player polling and other timers run normally. Authentication, refusal, rate limiting, redirect blocking and interruption events never qualify. No production code changed.

Times are milliseconds. Each picture column shows median / maximum from selection. The rightmost column is the median of within-pair differences. Profile and session rows group the same observations in two ways.

| Group | Pairs | Normal picture | Zero-delay picture | Paired saving |
| --- | ---: | ---: | ---: | ---: |
| Fast | 12 | 1318 / 1421 | 342 / 705 | 980 |
| Delayed | 12 | 1461 / 1778 | 452 / 846 | 1021 |
| Jitter | 12 | 1407 / 1500 | 546 / 895 | 887 |
| Cold | 18 | 1371 / 1566 | 429 / 895 | 986 |
| Warm | 18 | 1422 / 1778 | 476 / 846 | 976 |
| All | 36 | 1415 / 1778 | 454 / 895 | 980 |

From timer scheduling to the fallback engine open, median / maximum was 1001.0 / 1246.2 ms with normal timing and 0.4 / 26.1 ms with zero delay. From the unsupported notification to that open, the corresponding figures were 1001.1 / 1246.3 and 0.5 / 26.1 ms. Each TS selection used exactly two requests and two engine opens, one per format.

## Reproduce

From `apps/guidecast` with the pinned SDK, resolved workspace dependencies and the [player prerequisites](../../../packages/shared/player/README.md), run

```sh
flutter test --no-pub -r expanded test/live_startup_benchmark.dart
flutter test --no-pub -r expanded test/live_playback_test.dart --name 'switch releases the previous channel|native refusal|a removed channel cannot reopen|an expired segment|missing HLS endpoint|incompatible HLS'
```

The benchmark is opt-in. Its filename excludes it from automatic test discovery. It emits one `BENCH` JSON record per selection. All timestamps are monotonic microseconds from the live selection callback. Counts, sizes and GOP are unitless, bytes and frames respectively. For stage durations subtract the earlier timestamp from the later one **within each record** before computing the median or maximum. The warm observation immediately follows the cold one. For paired differences, match TS samples by `round`, `profile`, `gop` and `warm`, then subtract the `immediate: true` picture time from the `immediate: false` picture time. Keep runs on the same machine and compare like profiles. The run includes test warm-up and shared host contention. Debug timings are not a target-device service level.

- Linux x64, Flutter 3.50.3, Dart 3.14.3, libmpv client API 2.5.0, FFmpeg 7.1.5. Benchmark revision `f907bb639e382d55508f7a6fba50a6a6dda1e2df` on production code `879fb0d025ed2e836c1b6f004d41aee42ee7a054`.
- Fresh session and engine for each cold tune. Warm means switching to another channel in the same session after expansion and return. The adapter creates a new native handle per tune. In-memory library and fake vault, one player, loopback-only fixture, no provider. Selection starts at the callback supplied by `LiveBrowser`, excluding input-device latency and guide navigation.
- FFmpeg generates two six-second sources at 384 × 216, 24 fps, MPEG-2 video with MP2 audio. Each starts on a keyframe. HLS serves three two-second segments. TS serves the concatenated transport stream after a synthetic 415 on the initial HLS request. Fast has no injected delay. Delayed adds 120 ms before each successful response. Jitter adds a repeating 4, 12, 6, 22 ms pattern before 16 KiB media chunks, resetting per segment.
- The Flutter test renderer advances in 8 ms steps with real waits between pumps. Feedback is the first pump showing a loading or reconnecting widget. The picture timestamp is the first sampled frame whose composited centre pixel matches the selected channel's distinct marker. The sample is timed before reading the image back. Readback, host scheduling and pumping limit resolution. No captures are saved. Expansion is timed from selecting the same channel again until its marker is visible in the modal. Returning to preview also checks the marker.

## Selection and presentation

Three rounds × two GOPs × cold and warm = 12 selections per row. All values below are median / maximum milliseconds. The default TS rows retain the one-second timer. Only the final three profile rows and the final two session rows use the experimental delay. Media is the first flushed media chunk at the server. Audio means **track selection only** with the silent sink.

| Format | Profile | Feedback | Media | Audio | Playing | Picture | Expansion |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| HLS | Fast | 44 / 84 | 48 / 187 | 285 / 558 | 285 / 558 | 323 / 646 | 41 / 121 |
| HLS | Delayed | 36 / 290 | 293 / 696 | 519 / 944 | 519 / 944 | 616 / 1033 | 43 / 96 |
| HLS | Jitter | 48 / 84 | 69 / 160 | 447 / 613 | 447 / 613 | 499 / 675 | 36 / 210 |
| TS | Fast | 31 / 66 | 1025 / 1065 | 1284 / 1332 | 1284 / 1332 | 1318 / 1421 | 31 / 87 |
| TS | Delayed | 33 / 306 | 1153 / 1463 | 1409 / 1718 | 1409 / 1718 | 1461 / 1778 | 29 / 113 |
| TS | Jitter | 28 / 56 | 1032 / 1077 | 1355 / 1459 | 1355 / 1459 | 1407 / 1500 | 42 / 397 |
| TS zero delay | Fast | 44 / 150 | 26 / 230 | 291 / 643 | 291 / 644 | 342 / 705 | 39 / 66 |
| TS zero delay | Delayed | 24 / 74 | 136 / 264 | 401 / 520 | 401 / 522 | 452 / 846 | 40 / 65 |
| TS zero delay | Jitter | 31 / 293 | 47 / 345 | 471 / 852 | 471 / 852 | 546 / 895 | 36 / 98 |

Across all profiles and GOPs there are 18 selections per row. Dispatch includes the synchronous stop. Resolve includes the fake vault read, library check and source creation. A switch releases the previous player before publishing the loading state. The stop interval includes input close and native destruction. Their individual contributions are unknown.

| Format | Session | Dispatch | Stop | Resolve | Picture |
| --- | --- | ---: | ---: | ---: | ---: |
| HLS | Cold | 0.5 / 4.8 | <0.1 / <0.1 | 0.4 / 2.1 | 520 / 1033 |
| HLS | Warm | 22.3 / 244.1 | 21.9 / 243.5 | 0.6 / 2.3 | 529 / 976 |
| TS | Cold | 0.5 / 1.0 | <0.1 / 0.1 | 0.4 / 0.8 | 1371 / 1566 |
| TS | Warm | 23.9 / 248.6 | 23.5 / 248.0 | 0.6 / 9.6 | 1422 / 1778 |
| TS zero delay | Cold | 0.4 / 1.7 | <0.1 / <0.1 | 0.4 / 0.6 | 429 / 895 |
| TS zero delay | Warm | 27.5 / 248.5 | 27.0 / 248.0 | 0.7 / 24.4 | 476 / 846 |

## Stages and limitations

Each column contains 36 observations. The last column uses the experimental timer.

| Interval | HLS | TS normal | TS zero delay |
| --- | ---: | ---: | ---: |
| Socket start to first request at server | 4.9 / 56.3 | 4.0 / 32.1 | 4.7 / 51.5 |
| Manifest request to reply preparation | 0.5 / 134.8 | <0.1 / <0.1 | <0.1 / <0.1 |
| Reply preparation to first media request | 30.3 / 108.2 | 1008.5 / 1294.8 | 10.0 / 76.7 |
| First media request to first media flush | 5.1 / 520.7 | 5.4 / 142.6 | 5.9 / 162.7 |
| First media flush to playing | 248.4 / 481.6 | 265.6 / 382.0 | 276.7 / 818.3 |
| Playing to first matching picture | 45.6 / 291.9 | 43.9 / 117.6 | 52.4 / 348.8 |

The socket interval includes request scheduling. Neither DNS nor redirects occur on the numeric loopback origin. There is no TLS handshake. Native initialization can overlap transport work. Timing at the server cannot isolate client receipt, probing, time to a decodable keyframe, decoding or frame submission.

At 12 versus 48 frames per GOP (0.5 versus 2 seconds), baseline median startup was 475 versus 527 ms on HLS and 1,420 versus 1,392 ms on TS. Each group has 18 samples. Both streams begin on keyframes, so this cannot isolate the effect of joining midway through a GOP.

The server measured bytes flushed by the playing notification, including read-ahead and bytes in transit. For HLS the median was 552,344 bytes on fast and 363,186 on jitter. For normal TS it was 552,344 and 424,024 respectively. The native bridge's 512 KiB ring limits capacity, permits immediate reads and takes at most 64 KiB per feed call. These figures do not establish decoder occupancy or justify changing buffer sizes.

## Checks

All 108 selections produced the correct picture in preview, full screen and preview again. Expansion never reopened playback. There were no buffering notifications in the short observation window. HLS opened once per tune. No extra engine opens were observed beyond the format switches. The runner printed font-cache warnings. Host load varied across the run.

- Stale requests for another run, channel or invalid resource returned 404 without adding request or media timings. A separate test verified timer eligibility across every live event and both formats.
- The rapid-switch test selected a second channel as soon as the first reported reconnecting. The queued zero-delay fallback was cancelled before opening TS. The first channel made only its playlist request and sent no media. The replacement reached playing.
- All 15 selected live playback tests and seven playback application tests passed, including cancellation, access removal, retry limits, refusal handling and interruption backoff. The benchmark passed analysis. The unchanged design checker passed for 176 sources and 88 fixtures.

## Joining between keyframes

Run `flutter test --no-pub -r expanded test/live_startup_benchmark.dart --name 'join aligned or between keyframes'` from `apps/guidecast` with FFmpeg and ffprobe installed. This separate experiment keeps the production one-second HLS 415 fallback in both conditions. It feeds the existing 24 fps synthetic MPEG-TS media at frame deadlines. The server remuxes without re-encoding and checks the packet timestamps, 48-frame keyframe spacing and program tables at every video packet. Both starts have program information. The aligned stream starts on frame 48. The midway stream starts on frame 24 and reaches the same keyframe at frame 48 one second later.

Two rounds reverse the condition order. Each condition has one cold selection and one warm switch per round. Match on `round` and `warm` within the records containing `join`. The measurements below show median / maximum milliseconds across four selections per condition on Linux x64, using production code `80a4a9db`.

| From → to | Aligned | Midway |
| --- | ---: | ---: |
| Selection → first matching picture | 2231.0 / 2252.1 | 2600.6 / 2779.3 |
| First media flush → keyframe flush | 0.0 / 0.0 | 999.5 / 1000.3 |
| First media flush → first matching picture | 1179.4 / 1222.7 | 1407.8 / 1418.1 |
| Keyframe flush → first matching picture | 1179.4 / 1222.7 | 408.3 / 417.8 |

Joining midway added a median 226.0 ms from first media flush to picture across the matched pairs. Flush times describe the server. The player may be probing and buffering during that interval. These samples cannot separate those stages, show the instant of decoding or justify changing a buffer limit. Shared host load and the small sample count limit generalisation.

All eight selections displayed the expected marker in preview, full screen and after Back. Each had two opens and two requests, an active audio track and zero buffering events during observation. The test awaited both synthetic response writers after each pair. The silent sink cannot verify speaker output.

## Remaining work

- Measure actual first audio, A/V sync, target-device presentation and sustained stalls. Track selection and advancing position cannot verify audible output.
- Measure bridge occupancy, decoder cache duration and native initialization, probing and frame events with redacted monotonic probes.
- Limit any future optimization to a verified format mismatch. The current transport also maps decode errors to the incompatible event. Preserve explicit backoff, cancellation, the single-stream rule and the retry budget. Never retry a refusal or rejected login. Validate separately before changing runtime behavior.
