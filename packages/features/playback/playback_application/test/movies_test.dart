import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:test/test.dart';

class _Session implements OnDemandSession {
  @override
  TrackResult selectTrack(PlaybackTrack choice) =>
      fail('unexpected track selection');
  final actions = <Object>[];
  @override
  Stream<OnDemandProgress> play(OnDemandTarget item, bool Function() allowed) =>
      const Stream.empty();
  @override
  void pause(bool value) => actions.add(value);
  @override
  void seek(Duration position) => actions.add(position);
  @override
  void stop() => actions.add('stop');
}

void main() {
  const total = Duration(minutes: 48);
  OnDemandProgress progress({
    OnDemandPhase phase = OnDemandPhase.playing,
    Duration position = const Duration(seconds: 4),
    Duration? duration = total,
    bool seek = true,
  }) => (
    phase: phase,
    position: position,
    duration: duration,
    information: null,
    resumeFailure: null,
    seek: seek,
  );

  test(
    'pause follows observed state and both seek paths respect the bounds',
    () {
      final session = _Session();
      final use = WatchOnDemand(session);
      final playing = progress();
      final paused = progress(phase: OnDemandPhase.paused);
      use.toggle(playing);
      use.toggle(paused);
      use.jump(playing, false);
      use.jump(playing, true);
      use.jump(progress(position: total - const Duration(seconds: 3)), true);
      use.seek(paused, const Duration(seconds: -4));
      use.seek(playing, const Duration(minutes: 30));
      use.seek(paused, const Duration(minutes: 49));
      use.stop();
      expect(session.actions, [
        true,
        false,
        Duration.zero,
        const Duration(seconds: 14),
        total,
        Duration.zero,
        const Duration(minutes: 30),
        total,
        'stop',
      ]);
    },
  );

  test('explicit commands target the requested state on active streams', () {
    final session = _Session();
    final use = WatchOnDemand(session);
    use.toggle(progress(), paused: false);
    use.toggle(progress(phase: OnDemandPhase.paused), paused: true);
    use.toggle(progress(phase: OnDemandPhase.denied), paused: false);
    use.toggle(progress(phase: OnDemandPhase.ended), paused: true);
    expect(session.actions, [false, true]);
  });

  test('no seek without an active, bounded seekable stream', () {
    final session = _Session();
    final use = WatchOnDemand(session);
    for (final unavailable in [
      progress(seek: false),
      progress(duration: null),
      progress(duration: Duration.zero),
      progress(duration: const Duration(seconds: -1)),
      progress(phase: OnDemandPhase.buffering),
      progress(phase: OnDemandPhase.ended),
      progress(phase: OnDemandPhase.denied),
    ]) {
      expect(unavailable.seekLimit, isNull);
      use.jump(unavailable, true);
      use.seek(unavailable, const Duration(minutes: 1));
    }
    expect(session.actions, isEmpty);
  });
}
