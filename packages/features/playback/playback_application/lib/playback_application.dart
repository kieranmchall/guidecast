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

/// Do not hide controls while a key or pointer is down or a submenu is open.
const playbackInactivity = Duration(seconds: 5);

enum LiveStatus {
  idle,
  loading,
  playing,
  reconnecting,
  rejected,
  blocked,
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
    _channel = channel;
    _format = LiveFormat.hls;
    _attempt = 0;
    _publish(LiveStatus.loading);
    _start();
  }

  void retry() {
    if (_status == LiveStatus.failed && _channel != null) tune(_channel!);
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
        case LiveEvent.blocked:
          _finish(LiveStatus.blocked);
        case LiveEvent.failed:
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

final class LivePage {
  LivePage(this.group, this.offset, List<LiveChoice> rows)
    : more = rows.length > windowCount,
      items = List.unmodifiable(rows.take(windowCount));
  static const windowCount = 12;
  final LiveChoice? group;
  final int offset;
  final bool more;
  final List<LiveChoice> items;
  bool get previous => offset > 0;
}

final class BrowseLive {
  BrowseLive(this._directory);
  final LiveDirectory _directory;
  Stream<void> get changes => _directory.changes;
  LivePage call({LiveChoice? group, LivePage? current, bool? forward}) {
    final movement = forward == null
        ? 0
        : forward
        ? LivePage.windowCount
        : -LivePage.windowCount;
    final start = (current?.offset ?? 0) + movement;
    final offset = start < 0 ? 0 : start;
    final rows = _directory.read(group?.id, offset, LivePage.windowCount + 1);
    if (rows.isEmpty && offset > 0) return call(group: group);
    return LivePage(group, offset, rows);
  }
}
