part of 'playback_application.dart';

final class EpisodeCheckpoint {
  const EpisodeCheckpoint.recorded() : saved = true, cause = null;
  const EpisodeCheckpoint.stale() : saved = false, cause = null;
  const EpisodeCheckpoint.failed(ProgressCause failure)
    : saved = false,
      cause = failure;
  final bool saved;
  final ProgressCause? cause;
  String? get code => saved
      ? null
      : cause == null
      ? 'E101'
      : 'W6${cause!.suffix}';
}

typedef EpisodeSequence = ({
  EpisodeCheckpoint Function(OnDemandTarget finished) recorded,
  // A missing lookup is distinct from a matched final episode.
  ({OnDemandTarget? next})? Function(OnDemandTarget finished) following,
  void Function(String selectedId) advanced,
});

enum EpisodeEnd {
  ready,
  seriesComplete,
  finished,
  unsaved,
  unavailable,
  unsupported,
}

final class EpisodeOffer {
  const EpisodeOffer(this.state, {this.next, this.checkpoint});
  final EpisodeEnd state;
  final OnDemandTarget? next;
  final EpisodeCheckpoint? checkpoint;
}

/// Each start and stop retires the previous session, including an already
/// completed stream whose countdown is still visible.
final class EpisodeCountdown {
  static const seconds = 10;
  static const lastSecond = 1;
  static const expired = 0;
  int? _offered;
  int _session = 0;
  int get session => _session;
  Timer? _timer;
  void Function()? _stopped;

  void invalidate() {
    _session++;
    final stopped = _stopped;
    _clear();
    stopped?.call();
  }

  void _clear() {
    _timer?.cancel();
    _timer = null;
    _stopped = null;
  }

  EpisodeOffer resolve(OnDemandTarget current, EpisodeSequence episodes) {
    final finished = current.episode;
    if (finished == null) return const EpisodeOffer(EpisodeEnd.finished);
    try {
      EpisodeCheckpoint checkpoint;
      try {
        checkpoint = episodes.recorded(current);
      } catch (_) {
        checkpoint = const EpisodeCheckpoint.failed(ProgressCause.unknown);
      }
      if (!checkpoint.saved) {
        return EpisodeOffer(EpisodeEnd.unsaved, checkpoint: checkpoint);
      }
      if ((finished.season ?? 0) <= 0 || finished.number == 0) {
        return const EpisodeOffer(EpisodeEnd.finished);
      }
      final window = episodes.following(current);
      if (window == null) return const EpisodeOffer(EpisodeEnd.unavailable);
      final next = window.next;
      if (next == null) return const EpisodeOffer(EpisodeEnd.seriesComplete);
      final episode = next.episode;
      if (next.providerId != current.providerId ||
          next.title != current.title ||
          episode == null ||
          !next.validStreamId ||
          episode.id == finished.id ||
          (episode.season ?? 0) < finished.season! ||
          (episode.season == finished.season &&
              episode.number != null &&
              finished.number != null &&
              episode.number! < finished.number!) ||
          episode.number == 0) {
        return const EpisodeOffer(EpisodeEnd.unavailable);
      }
      if (!next.supported) return const EpisodeOffer(EpisodeEnd.unsupported);
      return EpisodeOffer(EpisodeEnd.ready, next: next);
    } catch (_) {
      return const EpisodeOffer(EpisodeEnd.unavailable);
    }
  }

  void begin(
    int id, {
    required void Function(int remaining) tick,
    required void Function() stopped,
  }) {
    if (id != _session || _offered == id) return;
    _offered = id;
    _stopped = stopped;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_timer != timer || id != _session) return;
      tick((seconds - timer.tick).clamp(expired, seconds));
      if (timer.tick >= seconds && _timer == timer) _clear();
    });
  }

  /// Back, Cancel, Play now and expiry compete for one decision.
  bool claim(int id) {
    if (id != _session || _timer == null) return false;
    _clear();
    return true;
  }
}
