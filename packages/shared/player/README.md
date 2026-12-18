# Playback engine

Use Clang, the libmpv development headers and shared library, FFmpeg for the synthetic media and OpenSSL for the TLS test. On Ubuntu install `clang libmpv-dev ffmpeg openssl`. On macOS use Xcode command-line tools and `brew install mpv ffmpeg`. The Dart native asset hook builds the small C bridge. Tests do not require a window server or speakers.

## Ownership

The host creates one `PlayerEngine` and binds `GuidecastVideo` once for the active session. Give the resulting surface to `GcVideoSlot` and reuse the slot key as its layout changes. The design system scales and letterboxes decoded frames and owns focus and actions. The player never builds controls.

Subscribe to typed events before opening. The playback repository supplies a per-tune resolver after checking access. Observe `Tune.cancelled` to abort resolution. Keep raw URLs inside data operations. Stop, replacement or disposal invalidates the generation, cancels transport, clears pixels and destroys that tune's native handle before resolving another. Changing layout issues no engine command. Track IDs belong only to that tune. Authentication, unlock policy and retry budgets remain with the caller.

## Transport and rendering limits

The adapter uses libmpv directly in place of the originally proposed media_kit binding. The native custom stream API allows Guidecast to withhold provider URLs from the decoder. A dedicated Dart IO media client enforces the same OriginPolicy as the application client. It validates system TLS, the initial URL, every redirect and every playlist segment, including refreshed playlists. HTTP requires origin-specific consent. Only [interactive live and on-demand playback](../../features/playback/README.md#playback-on-a-separate-media-host) may delegate anonymous HTTP media to a validated public destination for a single tune. No other origin receives forwarded provider requests. No credentials, paths, raw error strings or stream metadata are included in events.

The adapter passes only bytes through a bounded ring buffer. The decoder is restricted to the selected MPEG-TS, MOV or Matroska demuxer. Scripts, automatic file loading, external subtitles, disk cache and terminal logging are disabled. The FFmpeg protocol allowlist excludes files and network access.

- Direct MPEG-TS and unencrypted single-rendition HLS with contiguous MPEG-TS segments are supported. Master playlists, keys, discontinuities, byte ranges, separate renditions, external subtitles and other unrecognised HLS extensions are refused. Embedded tracks remain available.
- MP4 and MKV support on-demand seek when libmpv reports seekability and the response establishes byte-range support and a known length. On a validated interactive handoff the initial media GET requests the entire byte range. A matching 206 establishes support even without an Accept-Ranges header. A 200 needs an explicit byte-range advertisement and positive length to enable seek. Nonzero seeks require a matching 206 with the original total. A provider-issued replacement host must also return the same strong ETag if the opening response supplied one. The player compares it locally and sends no validator to the replacement. Live seek and other containers remain unsupported here.
- Hardware decoding is requested with copy-back and reported from the active decoder. Output selection is independent of the active decoder. Headless checks exercise the software renderer and cannot establish GPU presentation.

## Verification

Run `./tool/check.sh`. The shared suite covers the scripted fake and real adapter. Local synthetic video, two audio tracks and subtitles exercise seek, selection and cancellation. Renderer tests use a silent audio sink and verify a single active track, advancing position, changing image data, focus and one open across both layout transitions. To inspect the six synthetic captures, set `GUIDECAST_EVIDENCE` to an existing private directory when running the surface test. The raw RGBA dimensions are 1024×768 for desktop and 1280×720 for TV.

The Linux and Apple silicon macOS jobs use Flutter's test renderer. Neither verifies speaker output, actual hardware acceleration, packaged dynamic libraries, Intel macOS 12, Windows or 32-bit Android TV. Verify native dependencies and distribution licences before packaging. Android and Windows need their own native builds and device validation.

## Mac video output

The single-window macOS host registers a Flutter texture for each tune. libmpv renders with accelerated OpenGL into a bounded pool of BGRA IOSurfaces. Flutter consumes these as Metal textures. An update callback wakes the dedicated thread that owns the context. Only texture identity and display dimensions cross into the widget tree. One texture follows the session between preview and full screen. Stop wakes that thread, waits for renderer release and then unregisters the texture.

When there is no Flutter registry, accelerated context, texture registration, libmpv renderer or usable surface, the adapter selects software output. On a draw failure it attempts one software handoff on the same input. Only a fresh picture confirms the handoff. End of stream, a failed draw or three seconds without a fresh picture during active recovery ends the tune. Pausing suspends the timeout. The next explicit retry of that selection can use software once. Selecting different content clears this fallback. No automatic reconnect occurs. The Mac fallback bounds conversion to 1920 × 1080 and preserves source dimensions in playback information. The fixed diagnostics are `VIDEO-REGISTRY`, `VIDEO-CONTEXT`, `VIDEO-TEXTURE`, `VIDEO-RENDERER`, `VIDEO-SURFACE` `VIDEO-DRAW` and the unknown cause `VIDEO-OUTPUT`. No addresses or native error text are collected.

For a signed Mac release, run synthetic HD and UHD motion clips through the Flutter host. Include a 50 fps 10-bit HEVC clip and check orientation, colour and aspect. Read `MpvDiagnostics.output`, `decodedFrames` and `textureFrames` separately. The last measures distinct frames acquired on Flutter's raster thread. It cannot establish speaker output or physical display timing. Measure sustained progress and the longest gap, including during preview expansion, return, retune and stop. Repeat with software decoding and with the accelerated context unavailable. Force draw and surface failures before and after the first picture, during pause, during a switch and on stop. Check activity and cleanup on real hardware before claiming success.

## Live incompatibility diagnostics

Use `MpvDiagnostics.unsupportedResult` only for an isolated live failure. The adapter returns a fixed code for the format, operation, stage and cause. For example, `unsupported.hls.open.response.http415` describes the initial response and `unsupported.hls.refresh.manifest.invalidHeader` describes a later playlist. Unknown tags map to `unknownFeature` without retaining their contents. Player limits use `player.tracks.trackLimit` or `player.render.frameLimit` after the format prefix. The next tune clears the diagnostic before resolving the source.

For the private verifier, map a decode failure with a recorded player limit to the unsupported outcome. On that outcome alone use the fixed diagnostic as the existing `result` value, falling back to `unsupported` when absent. Preserve the other six fields, nonzero exit, redaction, cleanup and refusal rules. A generic historical result cannot distinguish these causes. An isolated TS success provides no evidence of an automatic switch or HLS success.

The host tests exercise the real live session with generated media and exercise the guide with a scripted decoder. They cover HLS success, a single switch to TS after incompatibility, terminal refusals, and returning to the same preview. On a candidate containing both current-programme activation and preview ownership, run the extra desktop and TV direct-click cases from `apps/guidecast` with `GUIDECAST_TEST_LIVE_PAIR=1 flutter test test/live_format_guide_test.dart`. All fixtures are synthetic.
