# Live startup measurement · #94

## Findings

This baseline isolates two sources of delay in the Linux test runner. It cannot attribute the owner's delay to either one without comparable measurements on the affected device.

- On a synthetic HLS format mismatch, the median time from the unsupported event to the next engine open was **1,003 ms** (maximum 1,378 ms) across 36 fallback tunes. Every tune starts with HLS. In `PlaybackSession`, the incompatible event changes the format and calls `_reconnect`, whose first timer waits one second. This delay precedes any TS media bytes. It applies even to the fast local fixture.
- A switch synchronously releases the old player before publishing the loading state. The warm dispatch and stop columns below show how much of the callback went into that release. The interval includes input close and native destruction. The split between those calls is unknown.
- First picture followed the playing notification by **96 ms on HLS and 89 ms on TS at the median**. Switching to full screen after startup never reopened a stream. These data separate presentation from startup.
- The observed media transfer does not establish a fixed startup buffer. The native bridge's 512 KiB ring is a capacity limit, with reads allowed as soon as bytes are present. The 64 KiB feed size is a maximum chunk. Neither measures decoder occupancy. The benchmark counts bytes flushed by the server at the playing notification, including read-ahead and bytes in transit. For HLS the median was 552,344 bytes on fast and 336,152 bytes on jitter. For TS the respective medians were 552,344 and 374,636 bytes. No buffer changes are justified by this result.

## Reproduce

From `apps/guidecast` with the pinned SDK, resolved workspace dependencies and the [player prerequisites](../../../packages/shared/player/README.md), run

```sh
flutter test --no-pub -r expanded test/live_startup_benchmark.dart
flutter test --no-pub -r expanded test/live_playback_test.dart --plain-name 'switch releases the previous channel'
```

The explicit benchmark emits one `BENCH` JSON record per selection. All timestamps are monotonic microseconds from the live selection callback. Counts, sizes and GOP are unitless, bytes and frames respectively. For stage durations subtract the earlier timestamp from the later one **within each record** before computing the median or maximum. The warm observation immediately follows the cold one. Keep runs on the same machine and compare like profiles. The run includes test warm-up and shared host contention. Debug timings are not a target-device service level.

- Linux x64, Flutter 3.50.3, Dart 3.14.3, libmpv client API 2.5.0, FFmpeg 7.1.5. Benchmark revision `100961b6bca99376fa60d644ff75ba56dca84b75` on production code `89a614e67b15c2ca8fd93d314683389175d73155`.
- Fresh session and engine for each cold tune. Warm means switching to another channel in the same session after expansion and return. The adapter creates a new native handle per tune. In-memory library and fake vault, one player, loopback-only fixture, no provider. Selection starts at the callback supplied by `LiveBrowser`, excluding input-device latency and guide navigation.
- FFmpeg generates two six-second sources at 384 × 216, 24 fps, MPEG-2 video with MP2 audio. Each starts on a keyframe. HLS serves three two-second segments. TS serves the concatenated transport stream after a synthetic 415 on the initial HLS request. Fast has no injected delay. Delayed adds 120 ms before each successful response. Jitter adds a repeating 4, 12, 6, 22 ms pattern before 16 KiB media chunks, resetting per segment.
- The Flutter test renderer advances in 8 ms steps with real waits between pumps. Feedback is the first pump showing a loading or reconnecting widget. The picture timestamp is the first sampled frame whose composited centre pixel matches the selected channel's distinct marker. The sample is timed before reading the image back. Readback, host scheduling and pumping limit resolution. No captures are saved. Expansion is timed from selecting the same channel again until its marker is visible in the modal. Returning to preview also checks the marker.

## Measurements

Three rounds × two GOPs × cold and warm = 12 selections per row. Times in milliseconds. Pairs show median / maximum. Media is the server's first flushed media chunk. Audio is **track selection only** with a silent sink.

| Format | Profile | Feedback | Media | Audio | Playing | Picture | Expansion |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| HLS | Fast | 86 / 491 | 187 / 801 | 629 / 1057 | 629 / 1057 | 735 / 1302 | 125 / 867 |
| HLS | Delayed | 51 / 298 | 397 / 741 | 683 / 1016 | 683 / 1016 | 795 / 1454 | 105 / 579 |
| HLS | Jitter | 64 / 877 | 141 / 1010 | 553 / 1404 | 553 / 1404 | 620 / 1493 | 76 / 274 |
| TS | Fast | 72 / 382 | 1115 / 1475 | 1498 / 1829 | 1498 / 1829 | 1644 / 2182 | 88 / 298 |
| TS | Delayed | 63 / 514 | 1277 / 1692 | 1693 / 2174 | 1693 / 2174 | 1808 / 2295 | 80 / 212 |
| TS | Jitter | 55 / 704 | 1113 / 1748 | 1509 / 2160 | 1510 / 2161 | 1590 / 2248 | 74 / 117 |

Across all profiles and GOPs, 18 selections per row. Dispatch includes the synchronous stop. Resolve includes the vault read, library check and source creation.

| Format | Session | Dispatch | Stop | Resolve | Picture |
| --- | --- | ---: | ---: | ---: | ---: |
| HLS | Cold | 0.4 / 7.2 | <0.1 / 0.4 | 0.4 / 7.2 | 691 / 1493 |
| HLS | Warm | 36.8 / 303.7 | 36.4 / 297.4 | 1.0 / 9.4 | 806 / 1454 |
| TS | Cold | 0.4 / 6.4 | <0.1 / 0.2 | 0.4 / 4.9 | 1667 / 2295 |
| TS | Warm | 44.0 / 669.1 | 43.5 / 643.8 | 1.4 / 94.1 | 1617 / 2248 |

Stage details, 36 selections per format, in milliseconds.

| Interval | HLS | TS via fallback |
| --- | ---: | ---: |
| Initial socket start to first server request | 11.5 / 883.3 | 9.4 / 301.0 |
| Manifest request to server reply preparation | 1.8 / 165.0 | <0.1 / 0.1 |
| Reply preparation to first media request | 77.1 / 526.0 | 1018.7 / 1495.9 |
| First media request to first media flush | 30.5 / 186.3 | 7.5 / 196.9 |
| First media flush to playing | 342.6 / 1036.6 | 350.0 / 995.2 |
| Playing to first matching picture | 96.3 / 558.8 | 88.6 / 437.9 |

The socket interval includes first request scheduling. The next media request follows playlist preparation for HLS or the failed probe and retry timer for TS. Neither DNS nor redirects occur on this numeric loopback origin. There is no TLS handshake. Native initialization can overlap transport work. Timing at the server cannot isolate client receipt, demux probing, time to a decodable keyframe, decoding or frame submission.

At 12 versus 48 frames per GOP (0.5 versus 2 seconds), median startup was 735 versus 716 ms on HLS and 1828 versus 1587 ms on TS. Each group has 18 samples. Because both start on keyframes this comparison cannot isolate the effect of joining between keyframes.

A separate regression test confirmed that requests for a previous channel, another run or an invalid resource return 404 without adding request or media timings. Every fixture route is specific to a run and channel. All 72 selections produced the expected picture in preview, full screen and preview again. There were zero buffering notifications during observation. HLS opened once per tune, with the playlist and two or three segments requested by the end of the observation. TS opened twice per tune, once per format. The separate rapid-switch tests passed on the same production code with the scripted and native adapters, including cancellation before the superseded channel made a media request. The analyzer found no issues in the benchmark. The runner printed font-cache warnings. Shared-host noise was large enough for the jitter profile to have a lower median than fast. The profile order was fixed and these differences cannot establish a speedup.

## Remaining work

- Capture actual first audio, A/V sync, on-device presentation and sustained stalls on a target build. The short synthetic observation window ends after the return to preview. Track selection and advancing position do not measure audible output.
- Measure bridge occupancy, decoder cache duration and native initialization, probing and frame events with redacted monotonic probes. Include a stream joined between keyframes. Both current GOP variants begin on a keyframe.
- Compare a narrowly scoped experiment removing the incompatible-format timer under the same matrix. Preserve cancellation, the retry budget, single ownership and normal backoff for interruptions. Never retry a refusal or rejected login. This baseline changes no runtime behavior and contains no before/after claim.
