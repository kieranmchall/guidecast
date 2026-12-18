import 'dart:async';

import 'package:playback_domain/playback_domain.dart';

part 'channel_switching.dart';
part 'next_episode.dart';

/// Detail retrieval is independent of playback eligibility.
final class WatchOnDemand {
  WatchOnDemand(this._session);
  final OnDemandSession _session;
  final episodes = EpisodeCountdown();
  static const skip = Duration(seconds: 10);

  Stream<OnDemandProgress> start(OnDemandTarget item, bool Function() allowed) {
    episodes.invalidate();
    return _session.play(item, allowed);
  }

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

  TrackResult selectTrack(PlaybackTrack choice) => _session.selectTrack(choice);

  TimingResult timing(PlaybackTrack track, TimingAction action) {
    final session = _session;
    if (session is! SubtitleAdjustment || !track.canTime) {
      return (offset: null, problem: TimingProblem.stale);
    }
    final control = session as SubtitleAdjustment;
    if (action == TimingAction.reset)
      return control.timing(track, Duration.zero);
    final current = control.timing(track, null);
    final offset = current.offset;
    if (action == TimingAction.read || offset == null) return current;
    const step = Duration(milliseconds: 100);
    return control.timing(
      track,
      action == TimingAction.earlier ? offset - step : offset + step,
    );
  }

  void stop() {
    episodes.invalidate();
    _session.stop();
  }
}

/// Resolve a current programme (including a gap) after the guide has checked
/// its time window. Selecting the active channel never starts another stream.
final class SelectProgramme {
  const SelectProgramme(this._session, this._allowed);
  final PlaybackSession _session;
  final bool Function(String) _allowed;

  static bool expands(PlaybackSession session, String id) =>
      session.channelId == id && session.status != LiveStatus.idle;

  void activate(String id, String label, void Function(String, String) select) {
    if (_allowed(id)) select(id, label);
  }

  /// A preview belongs to the visible tune, regardless of guide focus.
  /// A delayed tap must never retune or expand a replacement channel.
  ({Object generation, void Function() open})? preview(
    void Function(String, String) select,
  ) {
    final channel = _session._channel;
    if (channel == null || _session.status != LiveStatus.playing) return null;
    final generation = _session._generation;
    return (
      generation: generation,
      open: () {
        if (_session._generation == generation &&
            _session.status == LiveStatus.playing) {
          activate(channel.id, channel.label ?? channel.id, select);
        }
      },
    );
  }
}

enum LiveStatus {
  idle,
  loading,
  playing,
  reconnecting,
  rejected,
  blocked,
  redirectBlocked,
  providerLimit,
  failed,
}

/// Own the retry budget for one user selection, including format changes.
/// A successful frame does not replenish it on a flapping connection.
final class PlaybackSession {
  PlaybackSession(this._transport);
  final LiveTransport _transport;
  final _states = StreamController<LiveStatus>.broadcast();
  Stream<LiveStatus> get states => _states.stream;
  LiveStatus _status = LiveStatus.idle;
  LiveStatus get status => _status;
  LiveChannel? _channel;
  VideoProblem? _videoProblem;
  VideoProblem? get videoProblem =>
      _status == LiveStatus.failed ? _videoProblem : null;
  String? get channelId => _channel?.id;
  String? get channelLabel => _channel?.label;
  PlaybackInformation? get information =>
      _status == LiveStatus.playing ? _transport.information : null;
  // Preserve the first incompatible attempt only while trying the fallback.
  // Neither attempt is shown while the fallback can still succeed.
  final _issues = <LiveIncompatibility>[];
  List<LiveIncompatibility> get incompatibilities =>
      _status == LiveStatus.failed ? List.unmodifiable(_issues) : const [];
  LiveFormat _format = LiveFormat.hls;
  StreamSubscription<LiveEvent>? _events;
  Timer? _timer;
  int _attempt = 0;
  Object _generation = Object();
  Object _selection = Object();
  String? _latest, _previous;

  /// Capture before attaching the image callback. A playing clock alone
  /// cannot establish that the requested channel ever displayed a picture.
  Object get generation => _generation;
  bool confirmPicture(Object generation) {
    if (generation != _generation || _status != LiveStatus.playing)
      return false;
    final id = _channel!.id;
    if (id != _latest) {
      _previous = _latest;
      _latest = id;
    }
    return true;
  }

  void _forgetChannels() {
    _selection = Object();
    _previous = _latest = null;
    _channel = null;
  }

  void _publish(LiveStatus status) {
    _status = status;
    _states.add(status);
  }

  void tune(LiveChannel channel) {
    if (_states.isClosed) return;
    _release();
    _videoProblem = null;
    _issues.clear();
    _selection = Object();
    _channel = channel;
    _format = LiveFormat.hls;
    _attempt = 0;
    _publish(LiveStatus.loading);
    _start();
  }

  TrackResult selectTrack(PlaybackTrack choice) => _status == LiveStatus.playing
      ? _transport.selectTrack(choice)
      : TrackResult.inactive;

  void retry() {
    if (_status != LiveStatus.failed || _channel == null) return;
    if (_videoProblem == null) return tune(_channel!);
    // A display failure must not switch back to an already rejected format.
    _videoProblem = null;
    _publish(LiveStatus.loading);
    _start();
  }

  void _start() {
    final generation = _generation;
    void observe(LiveEvent event) {
      if (generation != _generation) return;
      switch (event) {
        case LiveEvent.playing:
          _issues.clear();
          _timer?.cancel();
          _timer = null;
          _publish(LiveStatus.playing);
        case LiveEvent.buffering:
          _publish(LiveStatus.reconnecting);
          _timer ??= Timer(const Duration(seconds: 5), _reconnect);
        case LiveEvent.interrupted:
          _reconnect();
        case LiveEvent.incompatible:
          _issues.add(
            _transport.incompatibility ??
                LiveIncompatibility(
                  _format,
                  LiveOperation.open,
                  LiveCause.unknown,
                ),
          );
          if (_format == LiveFormat.hls) {
            _format = LiveFormat.transportStream;
            _reconnect(incompatible: true);
          } else {
            _finish(LiveStatus.failed, incompatible: true);
          }
        case LiveEvent.rejected:
          _finish(LiveStatus.rejected);
        case LiveEvent.redirectBlocked:
          _finish(LiveStatus.redirectBlocked);
        case LiveEvent.providerLimit:
          _finish(LiveStatus.providerLimit);
        case LiveEvent.blocked:
          _finish(LiveStatus.blocked);
        case LiveEvent.failed:
          if (_transport case VideoFailureSource(:final videoProblem)) {
            _videoProblem = videoProblem;
          }
          _finish(LiveStatus.failed);
      }
    }

    try {
      _events = _transport
          .start(_channel!, _format)
          .listen(
            observe,
            onError: (Object _) => observe(LiveEvent.failed),
            onDone: () => observe(LiveEvent.interrupted),
          );
    } catch (_) {
      _finish(LiveStatus.failed);
    }
  }

  void _reconnect({bool incompatible = false}) {
    _release();
    if (_attempt >= 2) {
      if (!incompatible) _issues.clear();
      _publish(LiveStatus.failed);
      return;
    }
    _publish(LiveStatus.reconnecting);
    _timer = Timer(Duration(seconds: ++_attempt), () {
      _timer = null;
      _start();
    });
  }

  void _release() {
    _generation = Object();
    _timer?.cancel();
    _timer = null;
    unawaited(_events?.cancel());
    _events = null;
    _transport.stop();
  }

  void _finish(LiveStatus status, {bool incompatible = false}) {
    if (!incompatible) _issues.clear();
    _release();
    _publish(status);
  }

  void stop() {
    if (_states.isClosed) return;
    _forgetChannels();
    _finish(LiveStatus.idle);
  }

  void dispose() {
    if (_states.isClosed) return;
    _release();
    _issues.clear();
    _forgetChannels();
    unawaited(_states.close());
  }
}
