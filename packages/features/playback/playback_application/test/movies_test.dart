import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:test/test.dart';

class _Session implements MovieSession {
  final actions = <Object>[];
  @override
  Stream<MovieProgress> play(MovieTarget item, bool Function() allowed) =>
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
    final use = WatchMovie(session);
    const position = Duration(seconds: 4);
    const playing = (phase: MoviePhase.playing, position: position, seek: true);
    use.toggle(playing);
    use.toggle((phase: MoviePhase.paused, position: position, seek: true));
    use.jump(playing, false);
    use.jump(playing, true);
    use.jump((
      phase: MoviePhase.playing,
      position: position,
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
