import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:network_core/network_core.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/surface.dart';

import 'visibility_host.dart' show MotionFeed;

class _MotionBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _MotionBinding();
  late MotionFeed feed;
  setUpAll(() async {
    feed = await MotionFeed.start(seconds: 40);
    addTearDown(feed.close);
  });

  for (final kind in ['live', 'movie', 'series']) {
    testWidgets('$kind shows changing frames before and after uncover', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      const small = Size(640, 360);
      tester.view.physicalSize = small;
      addTearDown(tester.view.reset);
      final video = MpvDiagnostics();
      final player = createMpvPlayer(
        OriginPolicy(consentedHttp: [feed.base]),
        silent: true,
        diagnostics: video,
      );
      addTearDown(player.dispose);
      final live = kind == 'live';
      final path = live
          ? '1.m3u8'
          : kind == 'movie'
          ? '1.mp4'
          : '2.mp4';
      final source = MediaSource(
        feed.base.resolve('/$kind/demo/local/$path'),
        live ? StreamFormat.hls : StreamFormat.mp4,
      );
      final events = <PlayerEvent>[];
      final sub = player.events.listen(events.add);
      addTearDown(sub.cancel);
      final before = feed.starts;
      final tune = await tester.runAsync(
        () => player.open(
          live ? MediaKind.live : MediaKind.onDemand,
          (_) async => source,
        ),
      );
      expect(tune, isNotNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        GcApp(
          tv: false,
          home: GcVideoSlot(
            surface: mpvSurface(player),
            label: 'Motion',
            fullScreen: true,
            onPressed: () {},
          ),
        ),
      );

      Future<void> tick() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 340)),
        );
        await tester.pump(const Duration(milliseconds: 340));
        await tester.pump();
      }

      Duration position() => events.whereType<PositionChanged>().last.position;
      Future<Uint8List> sample(String step) async {
        await tick();
        expect(
          tester.getSize(find.byType(GcVideoSlot)),
          tester.view.physicalSize,
        );
        final shot = captureImage(tester.element(find.byType(GcApp)));
        final bytes = await tester.runAsync(() async {
          final image = await shot;
          final data = (await image.toByteData())!.buffer.asUint8List();
          image.dispose();
          final dir = Platform.environment['GUIDECAST_EVIDENCE'];
          if (dir != null)
            await File('$dir/$kind-$step.rgba').writeAsBytes(data);
          return data;
        });
        // The colour bars cover much of the picture. Blank frames and a
        // moving focus edge cannot satisfy the area and motion thresholds.
        var coloured = 0;
        for (var i = 0; i < bytes!.length; i += 4) {
          if ((bytes[i] - bytes[i + 1]).abs() > 120) coloured++;
        }
        expect(coloured, greaterThan(bytes.length ~/ 40));
        return bytes;
      }

      void moved(Uint8List a, Uint8List b) {
        expect(a.length, b.length);
        var changes = 0;
        for (var i = 0; i < a.length; i += 4) {
          if ((a[i] - b[i]).abs() > 12) changes++;
        }
        expect(changes, greaterThan(a.length ~/ 800));
      }

      final start = await sample('start');
      final first = position();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      final partial = await sample('partial');
      moved(start, partial);
      expect(position(), greaterThan(first));
      final covered = position();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tick();
      expect(position(), greaterThan(covered));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      final back = await sample('uncovered');
      moved(partial, back);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(960, 540);
      final expanded = await sample('expanded');
      moved(expanded, await sample('playing'));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tick();
      tester.view.physicalSize = small;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      moved(back, await sample('return'));
      expect(events.whereType<TracksChanged>().last.audio, isNotNull);
      expect(video.decodedFrames, greaterThanOrEqualTo(4));
      expect(events.whereType<PlaybackFailed>(), isEmpty);
      expect(events.map((e) => e.generation).toSet(), {tune});
      expect(feed.starts, before + 1);
      player.stop();
      await tester.pump();
    });
  }
}
