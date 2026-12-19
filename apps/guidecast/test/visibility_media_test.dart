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

// The colour bars cover much of the picture. Blank frames and a moving
// focus edge cannot satisfy the area and motion thresholds.
bool _hasBars(Uint8List bytes) {
  var coloured = 0;
  for (var i = 0; i < bytes.length; i += 4) {
    if ((bytes[i] - bytes[i + 1]).abs() > 120) coloured++;
  }
  return coloured > bytes.length ~/ 40;
}

// Playing can precede Flutter's first conversion and paint. Only startup
// has a readiness window. A blank picture after uncover must fail at once.
Future<Uint8List> _firstPicture(
  Future<Uint8List> Function() capture,
  Duration Function() elapsed,
) async {
  const limit = Duration(seconds: 3);
  while (elapsed() < limit) {
    final bytes = await capture();
    if (elapsed() > limit) break;
    if (_hasBars(bytes)) return bytes;
  }
  throw StateError('No visible colour bars within three seconds of opening');
}

void main() {
  _MotionBinding();
  late MotionFeed feed;
  setUpAll(() async {
    feed = await MotionFeed.start(seconds: 40);
    addTearDown(feed.close);
  });

  test(
    'startup accepts late colour bars but rejects a missed deadline',
    () async {
      // A focus edge at exactly the area threshold cannot count as video.
      final edge = Uint8List(40)..[0] = 255;
      final bars = Uint8List(40)
        ..[0] = 255
        ..[4] = 255;
      var elapsed = Duration.zero;
      Future<Uint8List> capture() async {
        elapsed += const Duration(milliseconds: 250);
        return elapsed < const Duration(milliseconds: 500) ? edge : bars;
      }

      expect(await _firstPicture(capture, () => elapsed), same(bars));
      elapsed = const Duration(milliseconds: 2900);
      await expectLater(
        _firstPicture(capture, () => elapsed),
        throwsStateError,
      );
    },
  );

  test('blank startup fails at the deadline without another capture', () async {
    var elapsed = Duration.zero;
    Future<Uint8List> blank() async {
      elapsed += const Duration(milliseconds: 100);
      return Uint8List(40);
    }

    await expectLater(_firstPicture(blank, () => elapsed), throwsStateError);
    expect(elapsed, const Duration(seconds: 3));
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
      final opening = Stopwatch()..start();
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

      const interval = Duration(milliseconds: 340);
      Future<void> tick([Duration duration = interval]) async {
        await tester.runAsync(() => Future<void>.delayed(duration));
        await tester.pump(duration);
        await tester.pump();
      }

      Duration position() => events.whereType<PositionChanged>().last.position;
      Future<Uint8List> capture(Duration duration) async {
        await tick(duration);
        expect(
          tester.getSize(find.byType(GcVideoSlot)),
          tester.view.physicalSize,
        );
        final shot = captureImage(tester.element(find.byType(GcApp)));
        final bytes = await tester.runAsync(() async {
          final image = await shot;
          try {
            return (await image.toByteData())!.buffer.asUint8List();
          } finally {
            image.dispose();
          }
        });
        expect(events.whereType<PlaybackFailed>(), isEmpty);
        return bytes!;
      }

      Future<Uint8List> sample(String step, {bool startup = false}) async {
        final bytes = startup
            ? await _firstPicture(
                () => capture(const Duration(milliseconds: 100)),
                () => opening.elapsed,
              )
            : await capture(interval);
        expect(_hasBars(bytes), isTrue, reason: '$kind $step');
        final dir = Platform.environment['GUIDECAST_EVIDENCE'];
        if (dir != null) {
          await tester.runAsync(
            () => File('$dir/$kind-$step.rgba').writeAsBytes(bytes),
          );
        }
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

      final start = await sample('start', startup: true);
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
