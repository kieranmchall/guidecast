# Live startup measurement · #94

## Findings

This baseline isolates two sources of delay in the Linux test runner. It cannot attribute the owner's delay to either one without comparable measurements on the affected device.

- On a synthetic HLS format mismatch, the median time from the unsupported event to the next engine open was **1,003 ms** (maximum 1,076 ms) across 36 fallback tunes. Every tune starts with HLS. In `PlaybackSession`, the incompatible event changes the format and calls `_reconnect`, whose first timer waits one second. This delay precedes any TS media bytes. It applies even to the fast local fixture.
- A switch synchronously releases the old player before publishing the loading state. The warm dispatch and stop columns below show how much of the callback went into that release. The interval includes input close and native destruction. The split between those calls is unknown.
- First picture followed the playing notification by **127 ms on HLS and 99 ms on TS at the median**. Switching to full screen after startup never reopened a stream. These data separate presentation from startup.
- The observed media transfer does not establish a fixed startup buffer. The native bridge's 512 KiB ring is a capacity limit, with reads allowed as soon as bytes are present. The 64 KiB feed size is a maximum chunk. Neither measures decoder occupancy. The benchmark counts bytes flushed by the server at the playing notification, including read-ahead and bytes in transit. For HLS the median was 552,344 bytes on fast and 281,266 bytes on jitter. For TS the respective medians were 552,344 and 336,340 bytes. No buffer changes are justified by this result.

## Reproduce

From `apps/guidecast` with the pinned SDK, resolved workspace dependencies and the [player prerequisites](../../../packages/shared/player/README.md), run

```sh
flutter test --no-pub -r expanded benchmark/live_startup.dart
flutter test --no-pub -r expanded test/live_playback_test.dart --plain-name 'switch releases the previous channel'
```

The explicit benchmark emits one `BENCH` JSON record per selection. All timestamps are monotonic microseconds from the live selection callback. Counts, sizes and GOP are unitless, bytes and frames respectively. For stage durations subtract the earlier timestamp from the later one **within each record** before computing the median or maximum. The warm observation immediately follows the cold one. Keep runs on the same machine and compare like profiles. The run includes test warm-up and shared host contention. Debug timings are not a target-device service level.

- Linux x64, Flutter 3.50.3, Dart 3.14.3, libmpv client API 2.5.0, FFmpeg 7.1.5. Benchmark revision `b82932cfea2fc91b2c78996a677adc05a207a07a` on production code `89a614e67b15c2ca8fd93d314683389175d73155`.
- Fresh session and engine for each cold tune. Warm means switching to another channel in the same session after expansion and return. The adapter creates a new native handle per tune. In-memory library and fake vault, one player, loopback-only fixture, no provider. Selection starts at the callback supplied by `LiveBrowser`, excluding input-device latency and guide navigation.
- FFmpeg generates two six-second sources at 384 × 216, 24 fps, MPEG-2 video with MP2 audio. Each starts on a keyframe. HLS serves three two-second segments. TS serves the concatenated transport stream after a synthetic 415 on the initial HLS request. Fast has no injected delay. Delayed adds 120 ms before each successful response. Jitter adds a repeating 4, 12, 6, 22 ms pattern before 16 KiB media chunks, resetting per segment.
- The Flutter test renderer advances in 8 ms steps with real waits between pumps. Feedback is the first pump showing a loading or reconnecting widget. The picture timestamp is the first sampled frame whose composited centre pixel matches the selected channel's distinct marker. The sample is timed before reading the image back. Readback, host scheduling and pumping limit resolution. No captures are saved. Expansion is timed from selecting the same channel again until its marker is visible in the modal. Returning to preview also checks the marker.

## Measurements

Three rounds × two GOPs × cold and warm = 12 selections per row. Times in milliseconds. Pairs show median / maximum. Media is the server's first flushed media chunk. Audio is **track selection only** with a silent sink.

| Format | Profile | Feedback | Media | Audio | Playing | Picture | Expansion |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| HLS | Fast | 104 / 326 | 188 / 698 | 489 / 1033 | 496 / 1033 | 734 / 1218 | 119 / 254 |
| HLS | Delayed | 63 / 451 | 402 / 812 | 668 / 1081 | 668 / 1081 | 805 / 1210 | 102 / 210 |
| HLS | Jitter | 77 / 362 | 178 / 520 | 674 / 1031 | 674 / 1032 | 797 / 1161 | 111 / 218 |
| TS | Fast | 89 / 307 | 1133 / 1358 | 1539 / 1782 | 1544 / 1784 | 1642 / 1895 | 87 / 196 |
| TS | Delayed | 64 / 310 | 1247 / 1625 | 1629 / 2064 | 1629 / 2065 | 1721 / 2269 | 103 / 409 |
| TS | Jitter | 60 / 519 | 1109 / 1547 | 1565 / 1934 | 1565 / 1934 | 1708 / 2014 | 100 / 229 |

Across all profiles and GOPs, 18 selections per row. Dispatch includes the synchronous stop. Resolve includes the vault read, library check and source creation.

| Format | Session | Dispatch | Stop | Resolve | Picture |
| --- | --- | ---: | ---: | ---: | ---: |
| HLS | Cold | 0.6 / 33.1 | <0.1 / 1.1 | 0.4 / 22.5 | 773 / 1148 |
| HLS | Warm | 48.7 / 357.1 | 46.5 / 356.2 | 0.9 / 5.3 | 854 / 1218 |
| TS | Cold | 0.4 / 8.8 | <0.1 / <0.1 | 0.4 / 29.9 | 1617 / 2269 |
| TS | Warm | 56.2 / 472.0 | 55.1 / 471.1 | 0.9 / 6.5 | 1766 / 2055 |

Stage details, 36 selections per format, in milliseconds.

| Interval | HLS | TS via fallback |
| --- | ---: | ---: |
| Initial socket start to first server request | 36.6 / 205.6 | 10.9 / 160.4 |
| Manifest request to server reply preparation | 2.8 / 192.3 | <0.1 / 0.2 |
| Reply preparation to first media request | 95.4 / 424.6 | 1026.3 / 1397.0 |
| First media request to first media flush | 22.1 / 158.1 | 7.9 / 492.6 |
| First media flush to playing | 310.2 / 587.0 | 380.0 / 897.7 |
| Playing to first matching picture | 127.2 / 770.9 | 98.6 / 236.6 |

The socket interval includes first request scheduling. The next media request follows playlist preparation for HLS or the failed probe and retry timer for TS. Neither DNS nor redirects occur on this numeric loopback origin. There is no TLS handshake. Native initialization can overlap transport work. Timing at the server cannot isolate client receipt, demux probing, time to a decodable keyframe, decoding or frame submission.

At 12 versus 48 frames per GOP (0.5 versus 2 seconds), median startup was 797 versus 789 ms on HLS and 1650 versus 1680 ms on TS. Each group has 18 samples. There is no consistent direction across formats.

All 72 selections produced the expected picture in preview, full screen and preview again. There were zero buffering notifications during observation. HLS opened once per tune, with the playlist and two or three segments requested by the end of the observation. TS opened twice per tune, once per format. The separate rapid-switch tests passed with the scripted and native adapters, including cancellation before the superseded channel made a media request. The analyzer found no issues in the benchmark. The runner printed font-cache warnings.

## Remaining work

- Capture actual first audio, A/V sync, on-device presentation and sustained stalls on a target build. The short synthetic observation window ends after the return to preview. Track selection and advancing position do not measure audible output.
- Measure bridge occupancy, decoder cache duration and native initialization, probing and frame events with redacted monotonic probes. Include a stream joined between keyframes. Both current GOP variants begin on a keyframe.
- Compare a narrowly scoped experiment removing the incompatible-format timer under the same matrix. Preserve cancellation, the retry budget, single ownership and normal backoff for interruptions. Never retry a refusal or rejected login. This baseline changes no runtime behavior and contains no before/after claim.
