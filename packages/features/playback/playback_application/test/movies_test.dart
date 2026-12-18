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
  test('pause follows observed state and jumps respect capability and clamp at zero', () {
    final session = _Session();
    final use = WatchOnDemand(session);
    const position = Duration(seconds: 4);
    const playing = (
      phase: OnDemandPhase.playing,
      position: position,
      information: null,
      resumeFailure: null,
      seek: true,
    );
    use.toggle(playing);
    use.toggle((
      phase: OnDemandPhase.paused,
      position: position,
      information: null,
      resumeFailure: null,
      seek: true,
    ));
    use.jump(playing, false);
    use.jump(playing, true);
    use.jump((
      phase: OnDemandPhase.playing,
      position: position,
      information: null,
      resumeFailure: null,
      seek: false,
    ), true);
    use.stop();
    expect(session.actions, [
      true,
      false,
      Duration.zero,
      const Duration(seconds: 14),
      'stop',
    ]);
  });
}
