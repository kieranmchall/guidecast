part of 'playback_application.dart';

typedef EpisodeSequence = ({
  bool Function(OnDemandTarget finished) recorded,
  OnDemandTarget? Function(OnDemandTarget finished) following,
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

typedef EpisodeOffer = ({EpisodeEnd state, OnDemandTarget? next});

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
    if (finished == null) return (state: EpisodeEnd.finished, next: null);
    try {
      if (!episodes.recorded(current)) {
        return (state: EpisodeEnd.unsaved, next: null);
      }
      if ((finished.season ?? 0) <= 0 || finished.number == 0) {
        return (state: EpisodeEnd.finished, next: null);
      }
      final next = episodes.following(current);
      if (next == null) return (state: EpisodeEnd.seriesComplete, next: null);
      final episode = next.episode;
      if (next.providerId != current.providerId ||
          next.title != current.title ||
          episode == null ||
          episode.id == finished.id ||
          (episode.season ?? 0) < finished.season! ||
          (episode.season == finished.season &&
              episode.number != null &&
              finished.number != null &&
              episode.number! < finished.number!) ||
          episode.number == 0) {
        return (state: EpisodeEnd.unavailable, next: null);
      }
      if (!next.supported) return (state: EpisodeEnd.unsupported, next: null);
      return (state: EpisodeEnd.ready, next: next);
    } catch (_) {
      return (state: EpisodeEnd.unavailable, next: null);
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
