# Playback engine

Use Clang, the libmpv development headers and shared library, FFmpeg for the synthetic media and OpenSSL for the TLS test. On Ubuntu install `clang libmpv-dev ffmpeg openssl`. On macOS use Xcode command-line tools and `brew install mpv ffmpeg`. The Dart native asset hook builds the small C bridge. Tests do not require a window server or speakers.

## Ownership

The host creates one `PlayerEngine` and binds `GuidecastVideo` once for the active session. Give the resulting surface to `GcVideoSlot` and reuse the slot key as its layout changes. The design system scales and letterboxes decoded frames and owns focus and actions. The player never builds controls.

Subscribe to typed events before opening. The playback repository supplies a per-tune resolver after checking access. Observe `Tune.cancelled` to abort resolution. Keep raw URLs inside data operations. Stop, replacement or disposal invalidates the generation, cancels transport, clears pixels and destroys that tune's native handle before resolving another. Changing layout issues no engine command. Track IDs belong only to that tune. Authentication, unlock policy and retry budgets remain with the caller.

## Transport and rendering limits

The adapter uses libmpv directly in place of the originally proposed media_kit binding. The native custom stream API allows Guidecast to withhold provider URLs from the decoder. A dedicated Dart IO media client enforces the same OriginPolicy as the application client. It validates system TLS, the initial URL, every redirect and every playlist segment, including refreshed playlists. HTTP requires origin-specific consent. Only [interactive live playback](../../features/playback/README.md#playback-on-a-separate-media-host) may delegate anonymous HTTP media to a validated public destination for a single tune. No other origin receives forwarded provider requests. No credentials, paths, raw error strings or stream metadata are included in events.

The adapter passes only bytes through a bounded ring buffer. The decoder is restricted to the selected MPEG-TS or MOV demuxer. Scripts, automatic file loading, external subtitles, disk cache and terminal logging are disabled. The FFmpeg protocol allowlist excludes files and network access.

- Direct MPEG-TS and unencrypted single-rendition HLS with contiguous MPEG-TS segments are supported. Master playlists, keys, discontinuities, byte ranges, separate renditions, external subtitles and other unrecognised HLS extensions are refused. Embedded tracks remain available.
- MP4 supports on-demand seek when the server advertises byte ranges and a length. Range requests require the expected response interval. Live seek, MKV and other containers remain unsupported here.
- Hardware decoding is requested with copy-back and reported from the active decoder. The software render context produces RGBA frames for Flutter. This path needs release performance measurements, particularly for high resolutions.

## Verification

Run `./tool/check.sh`. The shared suite covers the scripted fake and real adapter. Local synthetic video, two audio tracks and subtitles exercise seek, selection and cancellation. Renderer tests use a silent audio sink and verify a single active track, advancing position, changing image data, focus and one open across both layout transitions. To inspect the six synthetic captures, set `GUIDECAST_EVIDENCE` to an existing private directory when running the surface test. The raw RGBA dimensions are 1024×768 for desktop and 1280×720 for TV.

The Linux and Apple silicon macOS jobs use Flutter's test renderer. Neither verifies speaker output, actual hardware acceleration, packaged dynamic libraries, Intel macOS 12, Windows or 32-bit Android TV. Verify native dependencies and distribution licences before packaging. Android and Windows need their own native builds and device validation.

## Live incompatibility diagnostics

Use `MpvDiagnostics.unsupportedResult` only for an isolated live failure. The adapter returns a fixed code for the format, operation, stage and cause. For example, `unsupported.hls.open.response.http415` describes the initial response and `unsupported.hls.refresh.manifest.invalidHeader` describes a later playlist. Unknown tags map to `unknownFeature` without retaining their contents. Player limits use `player.tracks.trackLimit` or `player.render.frameLimit` after the format prefix. The next tune clears the diagnostic before resolving the source.

For the private verifier, map a decode failure with a recorded player limit to the unsupported outcome. On that outcome alone use the fixed diagnostic as the existing `result` value, falling back to `unsupported` when absent. Preserve the other six fields, nonzero exit, redaction, cleanup and refusal rules. A generic historical result cannot distinguish these causes. An isolated TS success provides no evidence of an automatic switch or HLS success.

The host tests exercise the real live session with generated media and exercise the guide with a scripted decoder. They cover HLS success, a single switch to TS after incompatibility, terminal refusals, and returning to the same preview. On a candidate containing both current-programme activation and preview ownership, run the extra desktop and TV direct-click cases from `apps/guidecast` with `GUIDECAST_TEST_LIVE_PAIR=1 flutter test test/live_format_guide_test.dart`. All fixtures are synthetic.
