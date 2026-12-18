import 'package:fake_async/fake_async.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:test/test.dart';

OnDemandTarget item(
  String episode, {
  String series = 'a',
  int? season = 1,
  String format = 'mp4',
}) => OnDemandTarget(
  series,
  'Show',
  format: format,
  episode: (id: episode, title: 'Episode', season: season, number: 1),
);

void main() {
  test('the timer reaches ten seconds exactly and has one winner', () {
    fakeAsync((time) {
      final timer = EpisodeCountdown();
      final id = timer.session;
      final ticks = <int>[];
      timer.begin(
        id,
        tick: (n) {
          ticks.add(n);
          if (n == 0) expect(timer.claim(id), isTrue);
        },
        stopped: () => fail('unexpected cancellation'),
      );
      time.elapse(const Duration(milliseconds: 9999));
      expect(ticks, [9, 8, 7, 6, 5, 4, 3, 2, 1]);
      time.elapse(const Duration(milliseconds: 1));
      expect(ticks.last, 0);
      expect(timer.claim(id), isFalse);
      timer.begin(id, tick: (_) => fail("duplicate"), stopped: () {});
      expect(time.periodicTimerCount, 0);
    });
  });

  test('last millisecond cancellation and supersession retire old intents', () {
    fakeAsync((time) {
      final timer = EpisodeCountdown();
      final retired = timer.session;
      var stopped = 0;
      timer.begin(
        retired,
        tick: (_) => fail('stale tick'),
        stopped: () => stopped++,
      );
      timer.invalidate();
      final active = timer.session;
      timer.begin(
        active,
        tick: (n) => expect(n, greaterThan(0)),
        stopped: () => stopped++,
      );
      time.elapse(const Duration(milliseconds: 9999));
      expect(timer.claim(retired), isFalse);
      expect(timer.claim(active), isTrue);
      expect(timer.claim(active), isFalse);
      time.elapse(const Duration(seconds: 12));
      expect(stopped, 1);
      expect(time.periodicTimerCount, 0);
    });
  });

  test('a completion must be confirmed before resolving another item', () {
    final timer = EpisodeCountdown();
    final current = item('1');
    var resolved = false;
    final blocked = timer.resolve(current, (
      recorded: (_) => const EpisodeCheckpoint.stale(),
      following: (_) {
        resolved = true;
        return (next: item('2'));
      },
      advanced: (_) => fail('unexpected progression'),
    ));
    expect(blocked.state, EpisodeEnd.unsaved);
    expect(resolved, isFalse);
    expect(blocked.checkpoint!.code, 'E101');
    for (final missing in [true, false]) {
      final lookup = timer.resolve(current, (
        recorded: (_) => const EpisodeCheckpoint.recorded(),
        following: (_) =>
            missing ? null : throw StateError('synthetic private data'),
        advanced: (_) => fail('unexpected progression'),
      ));
      expect(lookup.state, EpisodeEnd.unavailable);
      expect(lookup.next, isNull);
    }
    final fallback = timer.resolve(current, (
      recorded: (_) => throw StateError('synthetic private data'),
      following: (_) => fail('unconfirmed completion'),
      advanced: (_) => fail('unexpected progression'),
    ));
    expect(fallback.state, EpisodeEnd.unsaved);
    expect(fallback.checkpoint!.code, 'W600');
    for (final (candidate, expected) in [
      (item('bonus'), EpisodeEnd.unavailable),
      (item('0'), EpisodeEnd.unavailable),
      (item('1'), EpisodeEnd.unavailable),
      (item('2', series: 'b'), EpisodeEnd.unavailable),
      (item('2', season: 0), EpisodeEnd.unavailable),
      (item('2', season: null), EpisodeEnd.unavailable),
      (item('2', format: 'avi'), EpisodeEnd.unsupported),
      (item('2', season: 2), EpisodeEnd.ready),
      (null, EpisodeEnd.seriesComplete),
    ]) {
      final offer = timer.resolve(current, (
        recorded: (_) => const EpisodeCheckpoint.recorded(),
        following: (_) => (next: candidate),
        advanced: (_) => fail('unexpected progression'),
      ));
      expect(offer.state, expected);
      expect(offer.next, expected == EpisodeEnd.ready ? candidate : null);
    }
  });
}
