import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart' show FocusNode, GlobalKey, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/src/engine.dart'
    show Frame, FrameSequence, framesFor;
import 'package:player_mpv/surface.dart';

import 'fixtures.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

// Two coded 640x480 cards. The wide source has 4:3 pixels. The disk should
// be round in Auto, and the red registration marks touch all four corners.
Future<void> _card(Directory directory, bool wide) async {
  final name = wide ? 'wide' : 'square';
  // Keep the centreline clear of the caption's outline in every shape.
  const radius = 90;
  final pixels = BytesBuilder();
  pixels.add('P6\n640 480\n255\n'.codeUnits);
  for (var y = 0; y < 480; y++) {
    for (var x = 0; x < 640; x++) {
      final dx = (x - 320) * (wide ? 4 / 3 : 1);
      final dy = y - 240;
      final corner = (x < 32 || x >= 608) && (y < 32 || y >= 448);
      pixels.add(
        corner
            ? const [230, 20, 20]
            : dx * dx + dy * dy <= radius * radius
            ? const [20, 220, 55]
            : const [16, 32, 64],
      );
    }
  }
  await File('${directory.path}/card.ppm').writeAsBytes(pixels.takeBytes());
  // Repeat short cues so a non-seekable live input can join mid-programme.
  String stamp(int n) => '00:00:${n.toString().padLeft(2, '0')},000';
  for (final lines in [1, 2]) {
    final cue = lines == 1 ? 'Round 0000' : 'Upper line\nRound 0000';
    await File('${directory.path}/card-$lines.srt').writeAsString(
      [
        for (var i = 0; i < 45; i++)
          '${i + 1}\n${stamp(i)} --> ${stamp(i + 1)}\n$cue\n',
      ].join('\n'),
    );
  }
  final result = await Process.run('ffmpeg', [
    '-loglevel',
    'error',
    '-loop',
    '1',
    '-framerate',
    '8',
    '-i',
    'card.ppm',
    '-f',
    'lavfi',
    '-i',
    'sine=frequency=440:duration=45',
    '-i',
    'card-1.srt',
    '-i',
    'card-2.srt',
    '-map',
    '0:v',
    '-map',
    '1:a',
    '-map',
    '2:s',
    '-map',
    '3:s',
    '-vf',
    wide ? 'setsar=4/3' : 'setsar=1/1',
    '-t',
    '45',
    '-g',
    '160',
    '-b:a',
    '32k',
    '-c:v',
    'mpeg4',
    '-pix_fmt',
    'yuv420p',
    '-threads',
    '1',
    '-c:a',
    'aac',
    '-c:s',
    'srt',
    'card-$name.mkv',
  ], workingDirectory: directory.path);
  expect(result.exitCode, 0);
}

double _inspect(
  Uint8List pixels,
  int width,
  int height,
  double source,
  double ratio,
) {
  final w = min(width.toDouble(), height * ratio);
  final h = w / ratio;
  final left = (width - w) / 2, top = (height - h) / 2;
  int r(int x, int y) => pixels[(y * width + x) * 4];
  for (final x in [left.ceil() + 5, width - left.ceil() - 6]) {
    for (final y in [top.ceil() + 5, height - top.ceil() - 6]) {
      expect(r(x, y), greaterThan(175), reason: 'corner at $x,$y for $ratio');
    }
  }
  if (left > 4) {
    expect(r(left.floor() - 3, height ~/ 2), lessThan(8));
    expect(r(width - left.floor() + 2, height ~/ 2), lessThan(8));
  }
  if (top > 4) {
    expect(r(width ~/ 2, top.floor() - 3), lessThan(8));
    expect(r(width ~/ 2, height - top.floor() + 2), lessThan(8));
  }
  var minX = width, maxX = 0, minY = height, maxY = 0;
  var columns = 0, rows = 0;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final at = (y * width + x) * 4;
      final green = pixels[at + 1];
      if (green > 150 && pixels[at] < 80) {
        if (x == width ~/ 2) rows++;
        if (y == height ~/ 2) columns++;
      }
      if (green > 170 && pixels[at] > 170 && pixels[at + 2] > 170) {
        minX = min(x, minX);
        maxX = max(x, maxX);
        minY = min(y, minY);
        maxY = max(y, maxY);
      }
    }
  }
  expect(columns / rows, closeTo(ratio / source, 0.035));
  expect(maxX - minX, greaterThan(50), reason: 'visible embedded captions');
  expect(minY, greaterThan(height / 2));
  expect((maxX + minX) / 2, closeTo(width / 2, 4));
  expect(
    (top + h - maxY) / h,
    closeTo(0.05, 0.02),
    reason: 'last line measured from the fitted picture, excluding bars',
  );
  return (maxX - minX) / (maxY - minY);
}

bool _hasCaption(Uint8List rgba) {
  for (var i = rgba.length ~/ 2; i < rgba.length; i += 4) {
    if (rgba[i] > 170 && rgba[i + 1] > 170 && rgba[i + 2] > 170) return true;
  }
  return false;
}

({int width, int height, int bottom}) _captionBounds(
  Uint8List pixels,
  int width,
  int bottom,
) {
  var minX = width, maxX = 0, minY = bottom, maxY = 0;
  final height = pixels.length ~/ (4 * width);
  for (var y = height ~/ 3; y < bottom; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      if (pixels[i] > 170 && pixels[i + 1] > 170 && pixels[i + 2] > 170) {
        minX = min(minX, x);
        maxX = max(maxX, x);
        minY = min(minY, y);
        maxY = max(maxY, y);
      }
    }
  }
  return (width: maxX - minX, height: maxY - minY, bottom: maxY);
}

void main() {
  _Binding();
  test('redraws wait for the first fresh frame of each tune', () {
    for (var tune = 0; tune < 2; tune++) {
      final pictures = FrameSequence();
      // Successful draws with known dimensions, while the first picture
      // is delayed. Neither resize nor caption updates can end the wait.
      expect(pictures.present(fresh: false), isFalse);
      expect(pictures.present(fresh: false), isFalse);
      expect(pictures.decoded, 0);
      expect(pictures.present(fresh: true), isTrue);
      expect(pictures.decoded, 1);
      // Paused resize and repeat are visible without claiming a decode.
      expect(pictures.present(fresh: false), isTrue);
      expect(pictures.present(fresh: false), isTrue);
      expect(pictures.decoded, 1);
      expect(pictures.present(fresh: true), isTrue);
      expect(pictures.decoded, 2);
    }
  });
  final fixtures = Fixtures();
  setUpAll(() async {
    await fixtures.start();
    final fonts =
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
    await (FontLoader('Roboto')
          ..addFont(
            File('$fonts/Roboto-Regular.ttf')
                .readAsBytes()
                .then(ByteData.sublistView),
          )
          ..addFont(
            File('$fonts/Roboto-Medium.ttf')
                .readAsBytes()
                .then(ByteData.sublistView),
          ))
        .load();
    for (final wide in [false, true]) {
      await _card(fixtures.directory, wide);
    }
  });
  tearDownAll(fixtures.close);
  for (final tv in [false, true]) {
    for (final wide in [false, true]) {
      final name = wide ? 'wide' : 'square';
      final layout = tv ? 'tv' : 'desktop';
      testWidgets(
        '$layout $name preserves corners, captions and one audio track',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = tv
              ? const Size(1280, 720)
              : wide
              ? const Size(1280, 800)
              : const Size(1920, 720);
          addTearDown(tester.view.reset);
          final diagnostics = MpvDiagnostics();
          final player = createMpvPlayer(
            fixtures.policy,
            silent: true,
            diagnostics: diagnostics,
          );
          addTearDown(player.dispose);
          final events = <PlayerEvent>[];
          final changes = player.events.listen(events.add);
          addTearDown(changes.cancel);
          Frame? last;
          var premature = false;
          Frame? firstCue;
          final frames = await tester.runAsync(
            () async => framesFor(player).listen((f) {
              if (f != null && diagnostics.decodedFrames == 0) premature = true;
              if (firstCue == null &&
                  f?.rgba != null &&
                  _hasCaption(f!.rgba!)) {
                firstCue = f;
              }
              last = f;
            }),
          );
          addTearDown(frames!.cancel);
          final source = fixtures.source('/card-$name.mkv', StreamFormat.mkv);
          var opens = 0;
          final id = await tester.runAsync(
            () =>
                player.open(wide ? MediaKind.live : MediaKind.onDemand, (tune) {
                  opens++;
                  return source(tune);
                }),
          );
          expect(id, isNotNull);
          player.select(TrackKind.subtitle, 1);
          final surface = mpvSurface(player);
          final original = wide ? 16 / 9 : 4 / 3;
          final slot = GlobalKey();
          final launcher = FocusNode();
          addTearDown(launcher.dispose);
          Future<void> save(String stage, Uint8List pixels) async {
            final directory = Platform.environment['GUIDECAST_EVIDENCE'];
            if (directory != null) {
              await tester.runAsync(
                () =>
                    File('$directory/$layout-$name-$stage.rgba')
                        .writeAsBytes(pixels),
              );
            }
          }

          Future<Uint8List> capture() async {
            final shot = captureImage(tester.element(find.byType(GcApp)));
            return (await tester.runAsync(() async {
              final image = await shot;
              final data = (await image.toByteData())!.buffer.asUint8List();
              image.dispose();
              return data;
            }))!;
          }

          // Flutter can still be displaying the previous raised cue while
          // the renderer processes a control dismissal or an aspect change.
          Future<Uint8List> unobstructed(double ratio) async {
            final size = tester.view.physicalSize;
            final height = min(size.height, size.width / ratio);
            final expected = (size.height + height) / 2 - height * 0.05;
            late Uint8List pixels;
            for (var attempt = 0; attempt < 25; attempt++) {
              await tester.pump();
              pixels = await capture();
              final bounds = _captionBounds(
                pixels,
                size.width.toInt(),
                size.height.toInt(),
              );
              if ((bounds.bottom - expected).abs() <= height * 0.02) break;
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 80)),
              );
            }
            return pixels;
          }

          Future<void> show(
            GcPictureShape mode, {
            bool full = true,
            bool controls = false,
          }) async {
            final video = controls
                ? events.whereType<VideoChanged>().last.video
                : null;
            if (video != null) {
              expect((video.width, video.height), (640, 480));
              expect(video.codec, VideoEncoding.mpeg4);
            }
            final picture = GcVideoSlot(
              key: slot,
              surface: surface,
              label: 'Card',
              information: video == null
                  ? null
                  : (
                      title: wide ? 'Synthetic broadcast' : 'Synthetic film',
                      format:
                          '${video.codec!.label} · ${video.width} × ${video.height} · ${video.fps} fps',
                    ),
              controlFocus: controls,
              controls: controls
                  ? GcTransportBar(
                      actions: [
                        for (final label in [
                          'Pause',
                          'Back 10 seconds',
                          'Forward 10 seconds',
                          'Aspect ratio · ${mode.label}',
                          'Exit playback',
                        ])
                          GcButton(
                            label: label,
                            focusNode: label.startsWith('Aspect')
                                ? launcher
                                : null,
                            kind:
                                label.startsWith('Aspect') ||
                                    label == 'Exit playback'
                                ? GcButtonKind.secondary
                                : GcButtonKind.primary,
                            onPressed: () => fail('Unexpected action'),
                          ),
                      ],
                    )
                  : null,
              shape: mode,
              fullScreen: full,
              onPressed: () => fail('Unexpected tap'),
            );
            await tester.pumpWidget(
              GcApp(
                tv: tv,
                home: full ? picture : GcPage(title: 'Preview', body: picture),
              ),
            );
          }

          int? initialBottom;
          int? lineHeight;
          double? caption;
          int? started;
          for (final mode in [
            ...GcPictureShape.values,
            GcPictureShape.automatic,
          ]) {
            await show(mode);
            final ratio = mode.ratio ?? original;
            // Deliver native events on the real clock, then let the Flutter
            // binding drain the frame and pixel decode callbacks.
            for (var attempt = 0; attempt < 100; attempt++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 50)),
              );
              await tester.pump();
              if (last case final frame?) {
                if ((frame.columns / frame.rows - ratio).abs() < 0.005 &&
                    events.whereType<TracksChanged>().last.subtitle == 1 &&
                    events.whereType<PhaseChanged>().last.phase ==
                        PlaybackPhase.playing &&
                    _hasCaption(frame.rgba!))
                  break;
              }
            }
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 150)),
            );
            await tester.pump();

            expect(
              last!.sourceColumns / last!.sourceRows,
              closeTo(original, 0.005),
            );
            expect(last!.columns / last!.rows, closeTo(ratio, 0.005));
            final pixels = await unobstructed(ratio);
            await save(started == null ? 'first' : mode.name, pixels);
            started ??= events.length;
            final size = tester.view.physicalSize;
            final glyphs = _inspect(
              pixels,
              size.width.toInt(),
              size.height.toInt(),
              original,
              ratio,
            );
            caption ??= glyphs;
            expect(
              glyphs,
              closeTo(caption, caption * 0.10),
              reason: 'caption proportions in ${mode.name}',
            );
            // Capture the actual transport over the running picture. The cue
            // must fit entirely above it at the same size and proportions.
            await show(mode, controls: true);
            launcher.requestFocus();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            final top = tester
                .getTopLeft(find.byType(GcTransportBar))
                .dy
                .floor();
            final width = size.width.toInt();
            final height = size.height.toInt();
            final bare = _captionBounds(pixels, width, height);
            initialBottom ??= bare.bottom;
            lineHeight ??= bare.height;
            late Uint8List combined;
            for (var attempt = 0; attempt < 15; attempt++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 80)),
              );
              await tester.pump();
              combined = await capture();
              final bounds = _captionBounds(combined, width, top);
              if ((bounds.width - bare.width).abs() <= 3 &&
                  (bounds.height - bare.height).abs() <= 2)
                break;
            }
            await save('${mode.name}-controls', combined);
            expect(launcher.hasPrimaryFocus, isTrue);
            final visible = _captionBounds(combined, width, top);
            expect(
              visible.width,
              closeTo(bare.width, 3),
              reason: 'complete caption above transport for ${mode.name}',
            );
            expect(visible.height, closeTo(bare.height, 2));
            expect(visible.bottom, lessThan(top - 2));
            if (mode == GcPictureShape.cinema) {
              final active = tester.element(find.byType(GcVideoPicture));
              await show(mode, full: false);
              expect(tester.element(find.byType(GcVideoPicture)), same(active));
              expect(
                tester.getSize(find.byType(GcVideoPicture)).height,
                lessThan(size.height),
              );
              tester.view.physicalSize = const Size(1440, 800);
              await show(mode);
              expect(tester.element(find.byType(GcVideoPicture)), same(active));
              expect(last!.columns / last!.rows, closeTo(ratio, 0.005));
              final resized = await unobstructed(ratio);
              await save('resized', resized);
              _inspect(resized, 1440, 800, original, ratio);
              tester.view.physicalSize = size;
            }
          }
          // Inspect the first native cue separately so a later layout
          // callback cannot hide a stale startup position.
          final first = firstCue!;
          final native = _captionBounds(first.rgba!, first.columns, first.rows);
          expect(native.bottom / first.rows, closeTo(0.95, 0.02));
          // The generated card contains no white pixels except the cue.
          // Hide the transport so white button labels cannot mimic subtitles.
          await show(GcPictureShape.automatic);
          expect(find.byType(GcTransportBar), findsNothing);
          for (final subtitle in <int?>[null, 1, 2]) {
            player.select(
              TrackKind.subtitle,
              subtitle,
              expected: events.whereType<TracksChanged>().last,
            );
            var displayed = false;
            for (var i = 0; i < 60 && !displayed; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 50)),
              );
              await tester.pump();
              if (events.whereType<TracksChanged>().last.subtitle == subtitle) {
                final pixels = await capture();
                final middle =
                    pixels.length ~/ 2 +
                    tester.view.physicalSize.width.toInt() * 2;
                displayed =
                    pixels[middle + 1] > 150 &&
                    pixels[middle] < 80 &&
                    _hasCaption(pixels) == (subtitle != null) &&
                    _hasCaption(last!.rgba!) == (subtitle != null);
                if (displayed && subtitle == 2) {
                  final size = tester.view.physicalSize;
                  final both = _captionBounds(
                    pixels,
                    size.width.toInt(),
                    size.height.toInt(),
                  );
                  displayed = both.height > lineHeight! * 2;
                  if (displayed) {
                    expect(both.bottom, closeTo(initialBottom!, 1));
                    await save('two-lines', pixels);
                  }
                }
              }
            }
            expect(
              displayed,
              isTrue,
              reason: 'subtitle visibility after selecting $subtitle',
            );
          }
          expect(opens, 1);
          expect(events.every((e) => e.generation == id), isTrue);
          expect(events.whereType<PlaybackFailed>(), isEmpty);
          expect(
            events.whereType<TracksChanged>().map((e) => e.audio).toSet(),
            {1},
          );
          final times = events
              .skip(started!)
              .whereType<PositionChanged>()
              .map((e) => e.position);
          expect(times.last, greaterThan(times.first));
          expect(events.skip(started).whereType<PhaseChanged>(), isEmpty);
          // Explicit pause comes after the uninterrupted switching checks.
          // A stopped frame must redraw even without a decoder update.
          // The adapter samples phase before position. Pausing at an
          // arbitrary point after the expensive image readback can leave a
          // queued 8 fps frame straddling those two observations. Pause on
          // the next position notification, in the real playback zone,
          // before another pump or screenshot can stall the test isolate.
          late final int requestedPause;
          await tester.runAsync(() async {
            await player.events
                .firstWhere((e) => e is PositionChanged && e.generation == id)
                .timeout(const Duration(seconds: 4));
            requestedPause = events.length;
            player.pause(true);
          });
          Future<void> waitFor(bool Function() condition) async {
            for (var i = 0; i < 80 && !condition(); i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 50)),
              );
              await tester.pump();
            }
            expect(condition(), isTrue);
          }

          await waitFor(
            () =>
                events.whereType<PhaseChanged>().last.phase ==
                PlaybackPhase.paused,
          );
          // Include events delivered in the same pump after the first pause
          // acknowledgement. Merely sampling the last position misses those.
          final pausedAt = events.indexWhere(
            (e) => e is PhaseChanged && e.phase == PlaybackPhase.paused,
            requestedPause,
          );
          expect(pausedAt, greaterThanOrEqualTo(requestedPause));
          final position = events
              .take(pausedAt)
              .whereType<PositionChanged>()
              .last
              .position;
          final decoded = diagnostics.decodedFrames;
          expect(decoded, greaterThan(0));
          final paused = events.length;
          void stillPaused(String stage) {
            final changes = events.skip(pausedAt);
            expect(
              changes.whereType<PositionChanged>().map((e) => e.position),
              everyElement(position),
              reason: 'position changed during $stage',
            );
            expect(
              changes.whereType<PhaseChanged>().map((e) => e.phase),
              everyElement(PlaybackPhase.paused),
              reason: 'playback resumed during $stage',
            );
            expect(events.whereType<PlaybackFailed>(), isEmpty);
            expect(events.every((e) => e.generation == id), isTrue);
          }

          // Observe the paused player before any overlay or aspect change.
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 300)),
          );
          await tester.pump();
          stillPaused('pause before redraw');
          // Check the initial unoccluded position as well as repeated
          // dismissals. The native startup option and Dart's restored value
          // must agree, including when no new decoder frame is arriving.
          Future<int> pausedBottom(bool controls, {double inset = 0}) async {
            // A deep safe inset requires more clearance than the normal bar.
            tester.view.padding = FakeViewPadding(bottom: inset);
            await show(GcPictureShape.automatic, controls: controls);
            await tester.pump();
            final size = tester.view.physicalSize;
            final bottom = controls
                ? tester.getTopLeft(find.byType(GcTransportBar)).dy.floor()
                : size.height.toInt();
            var y = 0;
            final limit = min(bottom, size.height - inset);
            for (var i = 0; i < 30; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 50)),
              );
              await tester.pump();
              final rendered = await capture();
              final bounds = _captionBounds(
                rendered,
                size.width.toInt(),
                bottom,
              );
              y = bounds.bottom;
              if (bounds.height > lineHeight! * 2 &&
                  (limit < initialBottom!
                      ? y < limit && (controls || y > limit - size.height * 0.1)
                      : y == initialBottom)) {
                await save(
                  controls
                      ? 'two-lines-controls'
                      : inset > 0
                      ? 'safe'
                      : 'dismissed',
                  rendered,
                );
                return y;
              }
            }
            fail('Expected both lines above $limit, last pixel at $y');
          }

          expect(await pausedBottom(false), initialBottom);
          stillPaused('initial caption placement');
          expect(await pausedBottom(true), inExclusiveRange(0, initialBottom!));
          stillPaused('showing controls');
          expect(await pausedBottom(false), initialBottom);
          stillPaused('hiding controls');
          final controls = await pausedBottom(true, inset: 180);
          expect(controls, inExclusiveRange(0, initialBottom));
          stillPaused('showing controls with a safe inset');
          final safe = await pausedBottom(false, inset: 180);
          expect(
            safe,
            inExclusiveRange(controls, tester.view.physicalSize.height - 180),
          );
          stillPaused('hiding controls with a safe inset');
          expect(await pausedBottom(false), initialBottom);
          stillPaused('removing the safe inset');
          await show(GcPictureShape.cinema);
          await waitFor(
            () => (last!.columns / last!.rows - 2.39).abs() < 0.005,
          );
          expect(premature, isFalse);
          expect(diagnostics.decodedFrames, decoded);
          stillPaused('cinema aspect redraw');
          expect(events.whereType<PositionChanged>().last.position, position);
          // Catch even a temporary resume or movement during the redraws.
          expect(events.skip(paused).whereType<PositionChanged>(), isEmpty);
          expect(events.skip(paused).whereType<PhaseChanged>(), isEmpty);
          expect(events.whereType<PlaybackFailed>(), isEmpty);
          expect(
            events.whereType<PhaseChanged>().last.phase,
            PlaybackPhase.paused,
          );
          expect(_hasCaption(last!.rgba!), isTrue);
          expect(opens, 1);
          await tester.runAsync(frames.cancel);
          player.dispose();
          await tester.pump();
        },
      );
    }
  }
}
