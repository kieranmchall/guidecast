import 'package:playback_domain/playback_domain.dart';

/// Detail retrieval is independent of playback eligibility.
final class WatchMovie {
  WatchMovie(this._session);
  final MovieSession _session;
  static const skip = Duration(seconds: 10);

  Stream<MovieProgress> start(MovieTarget item, bool Function() allowed) =>
      _session.play(item, allowed);
  void toggle(MovieProgress progress) {
    if (progress.phase == MoviePhase.playing ||
        progress.phase == MoviePhase.paused) {
      _session.pause(progress.phase == MoviePhase.playing);
    }
  }

  void jump(MovieProgress progress, bool forward) {
    if (!progress.seek) return;
    final target = forward
        ? progress.position + skip
        : progress.position - skip;
    _session.seek(target.isNegative ? Duration.zero : target);
  }

  void stop() => _session.stop();
}
