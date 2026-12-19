import 'dart:async';

import 'package:network_core/network_core.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:test/test.dart';

import 'visibility_host.dart' show MotionFeed;

void main() {
  test(
    'motion fixture supports one live, film and episode tune in turn',
    () async {
      final feed = await MotionFeed.start(seconds: 12);
      addTearDown(feed.close);
      final video = MpvDiagnostics();
      final player = createMpvPlayer(
        OriginPolicy(consentedHttp: [feed.base]),
        silent: true,
        diagnostics: video,
      );
      addTearDown(player.dispose);
      for (final path in [
        '/live/demo/local/1.ts',
        '/movie/demo/local/1.mp4',
        '/series/demo/local/2.mp4',
      ]) {
        final live = path.endsWith('.ts');
        final source = MediaSource(
          feed.base.resolve(path),
          live ? StreamFormat.transportStream : StreamFormat.mp4,
        );
        final events = <PlayerEvent>[];
        final sub = player.events.listen(events.add);
        try {
          final before = feed.starts;
          final tune = await player.open(
            live ? MediaKind.live : MediaKind.onDemand,
            (_) async => source,
          );
          final clock = Stopwatch()..start();
          while (clock.elapsed < const Duration(seconds: 6) &&
              (video.decodedFrames < 4 ||
                  events.whereType<PositionChanged>().length < 2 ||
                  !events.whereType<TracksChanged>().any(
                    (e) => e.audio != null,
                  ))) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          final positions = events.whereType<PositionChanged>();
          expect(positions.length, greaterThanOrEqualTo(2));
          expect(
            positions.last.position,
            greaterThan(positions.first.position),
          );
          expect(
            events.whereType<TracksChanged>().any((e) => e.audio != null),
            isTrue,
          );
          expect(video.decodedFrames, greaterThanOrEqualTo(4));
          expect(events.whereType<PlaybackFailed>(), isEmpty);
          expect(events.map((e) => e.generation).toSet(), {tune});
          expect(feed.starts, before + 1);
        } finally {
          player.stop();
          await sub.cancel();
        }
      }
    },
  );
}
