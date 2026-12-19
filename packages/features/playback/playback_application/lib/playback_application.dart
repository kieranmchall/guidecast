import 'dart:async';

import 'package:playback_domain/playback_domain.dart';

part 'channel_switching.dart';
part 'next_episode.dart';

/// Detail retrieval is independent of playback eligibility.
final class WatchOnDemand {
  WatchOnDemand(this._session);
  final OnDemandSession _session;
  StreamProblem? get streamProblem => switch (_session) {
    StreamFailureSource(:final streamProblem) => streamProblem,
    _ => null,
  };
  final episodes = EpisodeCountdown();
  Stream<void> get accessChanges => switch (_session) {
    PlaybackAccess(:final accessChanges) => accessChanges,
    _ => const Stream<void>.empty(),
  };
  static const skip = Duration(seconds: 10);

  Stream<OnDemandProgress> start(OnDemandTarget item, bool Function() allowed) {
    episodes.invalidate();
    return _session.play(item, allowed);
  }

  void toggle(OnDemandProgress progress, {bool? paused}) {
    if (progress.phase == OnDemandPhase.playing ||
        progress.phase == OnDemandPhase.paused) {
      _session.pause(paused ?? progress.phase == OnDemandPhase.playing);
    }
  }

  void jump(OnDemandProgress progress, bool forward) {
    seek(
      progress,
      forward ? progress.position + skip : progress.position - skip,
    );
  }

  void seek(OnDemandProgress progress, Duration target) {
    final limit = progress.seekLimit;
    if (limit == null) return;
    _session.seek(
      target.isNegative
          ? Duration.zero
          : target > limit
          ? limit
          : target,
    );
  }

  TrackResult selectTrack(PlaybackTrack choice) => _session.selectTrack(choice);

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
  ({String channelId, Object generation, void Function() open})? preview(
    void Function(String, String) select,
  ) {
    final channel = _session._channel;
    if (channel == null || _session.status != LiveStatus.playing) return null;
    final generation = _session._generation;
    return (
      channelId: channel.id,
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
  AudioFocusProblem? _audioFocusProblem;
  AudioFocusProblem? get audioFocusProblem =>
      _status == LiveStatus.failed ? _audioFocusProblem : null;
  StreamProblem? _streamProblem;
  StreamProblem? get streamProblem => switch (_status) {
    LiveStatus.failed ||
    LiveStatus.redirectBlocked ||
    LiveStatus.blocked ||
    LiveStatus.rejected ||
    LiveStatus.providerLimit => _streamProblem,
    _ => null,
  };
  LiveReconnectProblem? _reconnectProblem;
  LiveReconnectProblem? get reconnectProblem =>
      _status == LiveStatus.failed &&
          _streamProblem == null &&
          _audioFocusProblem == null
      ? _reconnectProblem
      : null;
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
  // A focus request can fail before any media is read. Keep the requested
  // HLS window separate from the diagnostic for the most recent attempt.
  bool _pendingLiveEdge = false;
  StreamSubscription<LiveEvent>? _events;
  Timer? _timer;
  int _attempt = 0;
  Object _generation = Object();
  Object _selection = Object();
  String? _latest, _previous;
  StreamSubscription<void>? _access;
  LiveAccessFailure? _restriction;
  LiveAccessFailure? get restriction => _restriction;
  Object get selection => _selection;

  // Keep observing while the engine is idle between retries. Never retain
  // a protected label or restore channel history after a later unlock.
  bool _checkAccess() {
    final channel = _channel;
    if (channel == null) return false;
    if (_transport case LiveAccess access) {
      if (access.accessFailure ?? access.restriction(channel)
          case final failure?) {
        _deny(failure);
        return false;
      }
    }
    return true;
  }

  void _deny(LiveAccessFailure failure) {
    _restriction = failure;
    _streamProblem = null;
    _forgetChannels();
    _finish(LiveStatus.blocked);
  }

  void _changed(LiveAccess access) {
    if (!_checkAccess()) return;
    // Drop any queued step chosen from the previous channel directory.
    _selection = Object();
    bool restricted(String? id) =>
        id != null && access.restriction(LiveChannel(id)) != null;
    if (restricted(_previous)) _previous = null;
    if (restricted(_latest)) _latest = null;
    // Another channel may share this station's programmes. Refresh the
    // visible banner even if the active tune and history are still allowed.
    _states.add(_status);
  }

  /// Capture before attaching the image callback. A playing clock alone
  /// cannot establish that the requested channel ever displayed a picture.
  Object get generation => _generation;
  bool confirmPicture(Object generation) {
    if (generation != _generation || _status != LiveStatus.playing)
      return false;
    if (!_checkAccess()) return false;
    final id = _channel!.id;
    if (id != _latest) {
      _previous = _latest;
      _latest = id;
    }
    return true;
  }

  void _forgetChannels() {
    unawaited(_access?.cancel());
    _access = null;
    _selection = Object();
    _previous = _latest = null;
    _channel = null;
    _pendingLiveEdge = false;
  }

  void _publish(LiveStatus status) {
    _status = status;
    _states.add(status);
  }

  void tune(LiveChannel channel) {
    if (_states.isClosed) return;
    _release();
    _videoProblem = null;
    _reconnectProblem = null;
    _restriction = null;
    _issues.clear();
    _selection = Object();
    _channel = channel;
    _pendingLiveEdge = false;
    if (_transport case LiveAccess access) {
      _access ??= access.accessChanges.listen((_) => _changed(access));
    }
    _format = LiveFormat.hls;
    _attempt = 0;
    _publish(LiveStatus.loading);
    _start();
  }

  TrackResult selectTrack(PlaybackTrack choice) => _status == LiveStatus.playing
      ? _transport.selectTrack(choice)
      : TrackResult.inactive;

  bool get _incompleteLocation =>
      _streamProblem?.stage == StreamStage.response &&
      (_streamProblem?.cause == StreamCause.missingRedirect ||
          _streamProblem?.cause == StreamCause.emptyRedirect);

  void retry() {
    if (_status != LiveStatus.failed || _channel == null) return;
    if (_pendingLiveEdge) {
      // Only this user action replenishes the live recovery budget. A
      // missing Location does not itself establish a host change.
      _attempt = 0;
      _videoProblem = null;
      if (_reconnectProblem != null) {
        _reconnectProblem = LiveReconnectProblem.providerHostChanged;
      }
      _publish(LiveStatus.loading);
      _start();
      return;
    }
    if (_videoProblem == null && _audioFocusProblem == null)
      return tune(_channel!);
    // Output setup cannot make an already rejected format playable.
    _videoProblem = null;
    _publish(LiveStatus.loading);
    _start();
  }

  void _start() {
    _audioFocusProblem = null;
    _streamProblem = null;
    if (!_checkAccess()) return;
    final generation = _generation;
    final recovery = _transport is LiveRecoverySource
        ? _transport as LiveRecoverySource
        : null;
    final reopening =
        _reconnectProblem == LiveReconnectProblem.providerHostChanged;
    var established = false;
    void observe(LiveEvent event) {
      if (generation != _generation) return;
      // Capture the bounded cause before stopping the current transport.
      if (_transport case StreamFailureSource(:final streamProblem)) {
        _streamProblem = streamProblem;
      }
      switch (event) {
        case LiveEvent.playing:
          established = true;
          _pendingLiveEdge = false;
          _streamProblem = null;
          _reconnectProblem = null;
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
          _pendingLiveEdge = false;
          _reconnectProblem = null;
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
          if (established &&
              _format == LiveFormat.hls &&
              recovery?.providerHostChanged == true) {
            // This eligible rotation uses the live recovery budget (H226).
            _streamProblem = null;
            _pendingLiveEdge = true;
            _reconnectProblem = LiveReconnectProblem.providerHostChanged;
            _reconnect();
          } else if (reopening && !established) {
            // The fresh provider response was unsafe. Stop here. Only an
            // explicit choice can start a new, independently checked tune.
            _reconnectProblem = LiveReconnectProblem.redirectBlocked;
            _finish(LiveStatus.failed);
          } else if (_incompleteLocation &&
              (!established &&
                      _streamProblem?.operation == StreamOperation.open ||
                  established &&
                      _format == LiveFormat.hls &&
                      _streamProblem?.operation == StreamOperation.refresh)) {
            // No automatic attempt, format change or destination reuse.
            if (established) _pendingLiveEdge = true;
            _finish(LiveStatus.failed);
          } else {
            _finish(LiveStatus.redirectBlocked);
          }
        case LiveEvent.providerLimit:
          _finish(LiveStatus.providerLimit);
        case LiveEvent.blocked:
          if (_transport case LiveAccess(accessFailure: final failure?)) {
            _deny(failure);
          } else {
            _finish(LiveStatus.blocked);
          }
        case LiveEvent.failed:
          if (_transport case AudioFocusFailureSource(
            :final audioFocusProblem,
          )) {
            _audioFocusProblem = audioFocusProblem;
          }
          if (_transport case VideoFailureSource(:final videoProblem)) {
            _videoProblem = videoProblem;
            if (videoProblem != null) _reconnectProblem = null;
          }
          _finish(LiveStatus.failed);
      }
    }

    try {
      final events = _pendingLiveEdge && recovery != null
          ? recovery.startAtLiveEdge(_channel!)
          : _transport.start(_channel!, _format);
      _events = events.listen(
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
    _restriction = null;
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
