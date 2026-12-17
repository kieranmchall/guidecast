import 'package:playback_domain/playback_domain.dart';

/// Detail retrieval is independent of playback eligibility.
final class WatchOnDemand {
  WatchOnDemand(this._session);
  final OnDemandSession _session;
  static const skip = Duration(seconds: 10);

  Stream<OnDemandProgress> start(
    OnDemandTarget item,
    bool Function() allowed,
  ) => _session.play(item, allowed);
  void toggle(OnDemandProgress progress) {
    if (progress.phase == OnDemandPhase.playing ||
        progress.phase == OnDemandPhase.paused) {
      _session.pause(progress.phase == OnDemandPhase.playing);
    }
  }

  void jump(OnDemandProgress progress, bool forward) {
    if (!progress.seek) return;
    final target = forward
        ? progress.position + skip
        : progress.position - skip;
    _session.seek(target.isNegative ? Duration.zero : target);
  }

  void stop() => _session.stop();
}

/// Do not hide controls while a key or pointer is down or a submenu is open.
const playbackInactivity = Duration(seconds: 5);
