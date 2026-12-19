import 'dart:io';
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

void main() {
  _Binding();
  final fixtures = Fixtures();
  setUpAll(() async {
    await fixtures.startMotion();
    addTearDown(fixtures.close);
  });

  testWidgets('live picture advances across 4K, 1080p and a 4K restart', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final diagnostics = MpvDiagnostics();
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
      const interval = Duration(milliseconds: 250);
      await tester.runAsync(() => Future<void>.delayed(interval));
      await tester.pump(interval);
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
    Future<void> motion(Size size) async {
      tester.view.physicalSize = size;
      await tester.pump();
      Uint8List? previous;
      var advances = 0;
      for (var attempt = 0; attempt < 10; attempt++) {
        final pixels = await capture();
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
          if (previous != null) advances++;
          previous = pixels;
          if (advances == 3) return;
        }
      }
      fail('Expected three visible picture changes, observed $advances');
    }

    Future<void> stop() async {
      final timer = Stopwatch()..start();
      player.stop();
      expect(timer.elapsed, lessThan(const Duration(seconds: 5)));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(raster, isNull);
    }

    final generations = <int>[];
    for (final height in [2160, 1080, 2160]) {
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
            onPressed: () {},
          ),
        ),
      );
      final current = events.where((event) => event.generation == generation);
      await motion(const Size(480, 270));
      final position = current.whereType<PositionChanged>().last.position;
      await motion(const Size(960, 540));
      expect(
        current.whereType<PositionChanged>().last.position,
        greaterThan(position),
      );
      final source = current.whereType<VideoChanged>().last.video;
      expect((source.width, source.height), (height * 16 ~/ 9, height));
      expect(source.codec, VideoEncoding.mpeg4);
      final tracks = current.whereType<TracksChanged>().last;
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
