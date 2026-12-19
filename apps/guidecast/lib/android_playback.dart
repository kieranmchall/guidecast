import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:player_core/player_core.dart';

/// The library stops its current sessions on Home or sleep. Guard the engine
/// too, so a late selection cannot resolve a new source after that stop.
final class AndroidPlayback
    with WidgetsBindingObserver
    implements PlayerEngine {
  // A restored session can be created midway through a lifecycle change.
  AndroidPlayback(this._engine)
    : _suspended =
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed {
    WidgetsBinding.instance.addObserver(this);
  }

  final PlayerEngine _engine;
  bool _suspended;
  bool _disposed = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Inactive can be a transient overlay, or the way back from sleep. It
    // neither stops visible playback nor grants permission to restart it.
    if (_disposed || state == AppLifecycleState.inactive) return;
    if (state == AppLifecycleState.resumed) {
      _suspended = false;
    } else if (!_suspended) {
      _suspended = true;
      _engine.stop();
    }
  }

  @override
  Future<int> open(MediaKind kind, ResolveSource resolve) {
    if (_disposed) return Future.error(PlayerFailure.closed);
    if (_suspended) return Future.error(PlayerFailure.cancelled);
    return _engine.open(kind, resolve);
  }

  @override
  Stream<PlayerEvent> get events => _engine.events;

  @override
  void pause(bool paused) => _engine.pause(paused);

  @override
  void seek(Duration position) => _engine.seek(position);

  @override
  void select(TrackKind kind, int? id, {TracksChanged? expected}) =>
      _engine.select(kind, id, expected: expected);

  @override
  void stop() => _engine.stop();

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _engine.dispose();
  }
}
