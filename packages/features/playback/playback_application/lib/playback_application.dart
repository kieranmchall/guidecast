import 'dart:async';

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
  PlaybackInformation? get information =>
      _status == LiveStatus.playing ? _transport.information : null;
  LiveFormat _format = LiveFormat.hls;
  StreamSubscription<LiveEvent>? _events;
  Timer? _timer;
  int _attempt = 0;
  int _generation = 0;

  void _publish(LiveStatus status) {
    _status = status;
    _states.add(status);
  }

  void tune(LiveChannel channel) {
    if (_states.isClosed) return;
    _release();
    _videoProblem = null;
    _channel = channel;
    _format = LiveFormat.hls;
    _attempt = 0;
    _publish(LiveStatus.loading);
    _start();
  }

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
          _timer?.cancel();
          _timer = null;
          _publish(LiveStatus.playing);
        case LiveEvent.buffering:
          _publish(LiveStatus.reconnecting);
          _timer ??= Timer(const Duration(seconds: 5), _reconnect);
        case LiveEvent.interrupted:
          _reconnect();
        case LiveEvent.incompatible:
          if (_format == LiveFormat.hls) {
            _format = LiveFormat.transportStream;
            _reconnect();
          } else {
            _finish(LiveStatus.failed);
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

  void _reconnect() {
    _release();
    if (_attempt >= 2) {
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
    _generation++;
    _timer?.cancel();
    _timer = null;
    unawaited(_events?.cancel());
    _events = null;
    _transport.stop();
  }

  void _finish(LiveStatus status) {
    _release();
    _publish(status);
  }

  void stop() {
    if (_states.isClosed) return;
    _channel = null;
    _finish(LiveStatus.idle);
  }

  void dispose() {
    if (_states.isClosed) return;
    _release();
    _channel = null;
    unawaited(_states.close());
  }
}
