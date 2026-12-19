import 'dart:io';
import 'dart:math' show max;
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/src/engine.dart' show framesFor;
import 'package:player_mpv/surface.dart';

import 'fixtures.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

// With 10-bit libx265 and ffprobe installed, run this in player_mpv.
// flutter test --dart-define=GUIDECAST_HEVC_STRESS=true test/resolution_motion_test.dart
// Each viewport gets a 4.5 s window. Readbacks and shared CPU load affect
// the observed gaps. The headless renderer uses software presentation.
void main() {
  _Binding();
  const stress = bool.fromEnvironment('GUIDECAST_HEVC_STRESS');
  final fixtures = Fixtures();
  setUpAll(() async {
    await fixtures.startMotion(stress: stress);
    addTearDown(fixtures.close);
  });

  const description = stress
      ? 'HEVC Main 10 HLG at 50 fps keeps moving across resize, pause and retune'
      : 'live picture advances across 4K, 1080p and a 4K restart';
  testWidgets(description, (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final selection = Stopwatch();
    int? firstFrame, firstColour;
    final diagnostics = MpvDiagnostics()
      ..onFirstFrame = (_) => firstFrame = selection.elapsedMilliseconds;
    final player = createMpvPlayer(
      fixtures.policy,
      silent: true,
      diagnostics: diagnostics,
    );
    addTearDown(player.dispose);
    final events = <PlayerEvent>[];
    final subscription = player.events.listen(events.add);
    addTearDown(subscription.cancel);
    final surface = mpvSurface(player);
    // Retain dimensions only, never a queue of full-resolution frames.
    (int, int, int?)? raster;
    final frames = await tester.runAsync(
      () async => framesFor(player).listen((f) {
        raster = f == null ? null : (f.sourceRows, f.rows, f.textureId);
      }),
    );
    addTearDown(frames!.cancel);

    Future<Uint8List> capture() async {
      await tester.pump();
      final shot = captureImage(tester.element(find.byType(GcVideoPicture)));
      final bytes = await tester.runAsync(() async {
        final image = await shot;
        try {
          return (await image.toByteData())!.buffer.asUint8List();
        } finally {
          image.dispose();
        }
      });
      return bytes!;
    }

    // Sample only the actual picture. Require repeated substantial motion
    // at a fixed output size. Neither a resize nor a clock tick counts.
    Future<void> motion(Size size, Iterable<PlayerEvent> current) async {
      tester.view.physicalSize = size;
      await tester.pump();
      Uint8List? previous;
      final timer = Stopwatch()..start();
      final initialFrames = diagnostics.decodedFrames;
      final positions = current.whereType<PositionChanged>();
      final start = positions.lastOrNull?.position;
      const window = Duration(milliseconds: 4500);
      const interval = Duration(milliseconds: 250);
      var advances = 0, samples = 0, lastChange = 0, longestGap = 0;
      var maxLate = 0, maxCapture = 0;
      while (stress ? timer.elapsed < window : samples < 10) {
        samples++;
        final due = timer.elapsed + interval;
        await tester.runAsync(() => Future<void>.delayed(interval));
        final awake = timer.elapsed;
        maxLate = max(maxLate, (awake - due).inMilliseconds);
        await tester.pump(interval);
        final pixels = await capture();
        maxCapture = max(maxCapture, (timer.elapsed - awake).inMilliseconds);
        expect(pixels.length, size.width * size.height * 4);
        var coloured = 0, changed = 0;
        for (var i = 0; i < pixels.length; i += 4) {
          if ((pixels[i] - pixels[i + 1]).abs() > 120) coloured++;
          if (previous != null && (pixels[i] - previous[i]).abs() > 24) {
            changed++;
          }
        }
        if (coloured <= pixels.length ~/ 40) continue;
        if (previous == null || changed > pixels.length ~/ 800) {
          firstColour ??= selection.elapsedMilliseconds;
          final now = timer.elapsedMilliseconds;
          if (previous != null) advances++;
          longestGap = max(longestGap, now - lastChange);
          lastChange = now;
          previous = pixels;
          if (!stress && advances == 3) return;
        }
      }
      if (stress) {
        final elapsed = timer.elapsedMilliseconds;
        longestGap = max(longestGap, elapsed - lastChange);
        final clock =
            positions.last.position - (start ?? positions.first.position);
        stdout.writeln(
          '${size.width.toInt()}px over ${elapsed}ms: ${clock.inMilliseconds}ms clock, '
          '${diagnostics.decodedFrames - initialFrames} fresh frames, '
          '$advances changes in $samples captures, ${longestGap}ms longest gap, '
          '${maxLate}ms max timer delay beyond 250ms, ${maxCapture}ms max pump and capture',
        );
        expect(clock, greaterThan(Duration.zero));
        // Require motion throughout the sample, including its trailing edge.
        expect(longestGap, lessThan(window.inMilliseconds ~/ 2));
      }
      expect(advances, greaterThanOrEqualTo(3));
    }

    Future<void> stop() async {
      final timer = Stopwatch()..start();
      player.stop();
      timer.stop();
      if (stress) {
        stdout.writeln('Stop returned in ${timer.elapsedMilliseconds}ms');
      }
      expect(timer.elapsed, lessThan(const Duration(seconds: 5)));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(raster, isNull);
      if (stress) {
        // The captured repaint boundary includes the slot background.
        // Require a uniform surface without assuming its colour or opacity.
        final cleared = (await capture()).buffer.asUint32List();
        final background = cleared.first;
        expect(cleared.every((pixel) => pixel == background), isTrue);
      }
    }

    final generations = <int>[];
    for (final height in [2160, 1080, 2160]) {
      firstFrame = firstColour = null;
      selection
        ..reset()
        ..start();
      var paused = false;
      final generation = await tester.runAsync(
        () => player
            .open(
              MediaKind.live,
              fixtures.source(
                '/motion-$height.ts',
                StreamFormat.transportStream,
              ),
            )
            .timeout(const Duration(seconds: 10)),
      );
      generations.add(generation!);
      tester.view.physicalSize = const Size(480, 270);
      await tester.pumpWidget(
        GcApp(
          tv: false,
          home: GcVideoSlot(
            surface: surface,
            label: 'Motion',
            fullScreen: true,
            onPressed: () {
              paused = !paused;
              player.pause(paused);
            },
          ),
        ),
      );
      final current = events.where((event) => event.generation == generation);
      if (stress) stdout.writeln('${height}p');
      await motion(const Size(480, 270), current);
      if (stress) {
        expect(firstFrame, isNotNull);
        stdout.writeln(
          'First fresh frame ${firstFrame}ms, first coloured sample ${firstColour}ms',
        );
        for (final phase in [PlaybackPhase.paused, PlaybackPhase.playing]) {
          final timer = Stopwatch()..start();
          await tester.tap(find.byType(GcVideoSlot));
          while (current.whereType<PhaseChanged>().last.phase != phase &&
              timer.elapsed < const Duration(seconds: 5)) {
            const step = Duration(milliseconds: 20);
            await tester.runAsync(() => Future<void>.delayed(step));
            await tester.pump(step);
          }
          expect(timer.elapsed, lessThan(const Duration(seconds: 5)));
          expect(current.whereType<PhaseChanged>().last.phase, phase);
          stdout.writeln('Tap to ${phase.name} ${timer.elapsedMilliseconds}ms');
        }
      }
      final position = current.whereType<PositionChanged>().last.position;
      await motion(const Size(960, 540), current);
      expect(
        current.whereType<PositionChanged>().last.position,
        greaterThan(position),
      );
      final source = current.whereType<VideoChanged>().last.video;
      expect((source.width, source.height), (height * 16 ~/ 9, height));
      expect(source.codec, stress ? VideoEncoding.hevc : VideoEncoding.mpeg4);
      if (stress) expect(source.fps, closeTo(50, 0.01));
      final snapshots = current.whereType<TracksChanged>();
      final tracks = snapshots.last;
      if (stress) {
        final decoders = snapshots
            .map((e) => e.capabilities.hardwareDecoding)
            .toSet();
        final buffering = current
            .whereType<PhaseChanged>()
            .where((e) => e.phase == PlaybackPhase.buffering)
            .length;
        stdout.writeln(
          'Hardware decode observations $decoders, buffering events $buffering',
        );
      }
      expect(tracks.audio, isNotNull);
      expect(diagnostics.decodedFrames, greaterThanOrEqualTo(6));
      // Headless Flutter has no Mac texture registry. The fallback limits
      // the rendered raster on Mac only, never the original resolution.
      expect(
        diagnostics.output,
        Platform.isMacOS ? VideoOutput.noRegistry : VideoOutput.software,
      );
      expect(raster, (height, Platform.isMacOS ? 1080 : height, null));
      stdout.writeln(
        'Source ${height}p, output ${diagnostics.output!.name}, hardware decode ${tracks.capabilities.hardwareDecoding}',
      );
      // Switch directly on the first transition, then stop and restart.
      if (height == 1080) await stop();
    }
    await stop();
    expect(generations.toSet(), hasLength(3));
    if (stress) {
      expect(fixtures.requests, [
        '/motion-2160.ts',
        '/motion-1080.ts',
        '/motion-2160.ts',
      ]);
    }
    expect(events.whereType<PlaybackFailed>(), isEmpty);
    for (final phase in [PlaybackPhase.opening, PlaybackPhase.stopped]) {
      expect(
        events
            .whereType<PhaseChanged>()
            .where((e) => e.phase == phase)
            .map((e) => e.generation),
        generations,
      );
    }
  });
}
