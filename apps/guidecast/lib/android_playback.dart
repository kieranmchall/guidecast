import 'dart:async';

import 'package:design_system/design_system.dart' show GcVideoFeed;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:player_core/audio_focus.dart';
import 'package:player_core/player_core.dart';

/// The library stops its current sessions on Home or sleep. Guard the engine
/// too, so a late selection cannot resolve a new source after that stop.
final class AndroidPlayback
    with WidgetsBindingObserver
    implements PlayerEngine {
  // A restored session can be created midway through a lifecycle change.
  AndroidPlayback(this._engine, {required this.onLiveInterruption})
    : _suspended =
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed {
    WidgetsBinding.instance.addObserver(this);
  }

  final PlayerEngine _engine;
  // Live retries are owned by the session, outside the player. Cancel them
  // together with the current tune so an interruption cannot restart audio.
  final void Function() onLiveInterruption;
  static const _channel = MethodChannel('guidecast.android/focus');
  static AudioFocusLease? _owner;
  AudioFocusLease? _focus;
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
      stop();
    }
  }

  @override
  Future<int> open(MediaKind kind, ResolveSource resolve) {
    if (_disposed) return Future.error(PlayerFailure.closed);
    if (_suspended) return Future.error(PlayerFailure.cancelled);
    // The setup engine intentionally refuses to resolve. Browsing must
    // never take audio focus away from another application.
    return _engine.open(kind, (tune) async {
      final source = await resolve(tune);
      if (!tune.active || _disposed || _suspended)
        throw PlayerFailure.cancelled;
      final lease = _focus = _owner = AudioFocusLease(
        acquire: (id) async =>
            switch (await _channel.invokeMethod<Object>('acquire', id)) {
              'GRANTED' => AudioFocusDecision.granted,
              'DENIED' => AudioFocusDecision.denied,
              'UNAVAILABLE' => AudioFocusDecision.unavailable,
              'NATIVE_FAILURE' => AudioFocusDecision.nativeFailure,
              'CLEANUP_PENDING' => AudioFocusDecision.cleanupPending,
              'CLEANUP_FAILED' => AudioFocusDecision.cleanupFailed,
              _ => AudioFocusDecision.invalidReply,
            },
        abandon: (id) => unawaited(_abandon(id)),
      );
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'lost' && call.arguments == lease.id) {
          _interrupt(lease, tune);
        }
      });
      // End-of-media, replacement and driver failure also end the lease.
      unawaited(tune.cancelled.then((_) => _release(lease)));
      final result = await lease.decision;
      if (_focus != lease || !tune.active) throw PlayerFailure.cancelled;
      // A failed initial request is actionable. Leave ordinary focus loss
      // and supersession on the separate, silent stop path.
      if (result.failure case final failure?) throw failure;
      return source;
    });
  }

  void _interrupt(AudioFocusLease lease, Tune tune) {
    if (lease != _focus || !tune.active) return;
    stop();
    if (tune.kind == MediaKind.live) onLiveInterruption();
  }

  void _release(AudioFocusLease lease) {
    lease.release();
    if (lease == _focus) _focus = null;
    if (lease == _owner) {
      _owner = null;
      _channel.setMethodCallHandler(null);
    }
  }

  Future<void> _abandon(int request) async {
    try {
      await _channel.invokeMethod<void>('abandon', request);
    } catch (_) {
      // Audio is already stopped. Native cleanup also abandons on detach.
    }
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
  void stop() {
    _engine.stop();
    if (_focus case final lease?) _release(lease);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _engine.dispose();
    if (_focus case final lease?) _release(lease);
  }
}

typedef _Texture = ({int textureId, int columns, int rows, Null rgba});

/// A session owns the texture. Rebuilding the preview or entering full screen
/// attaches a listener, even when playback is paused and no new frame is due.
final class AndroidVideoFeed implements GcVideoFeed {
  final _changes = StreamController<_Texture?>.broadcast();
  _Texture? _current;

  @override
  Stream<_Texture?> get frames => Stream.multi((listener) {
    if (_current case final frame?) listener.add(frame);
    final sub = _changes.stream.listen(listener.add, onDone: listener.close);
    listener.onCancel = sub.cancel;
  });

  void submitted({
    required int textureId,
    required int columns,
    required int rows,
  }) {
    if (_changes.isClosed) return;
    final frame = (
      textureId: textureId,
      columns: columns,
      rows: rows,
      rgba: null,
    );
    if (_current == frame) return;
    _current = frame;
    _changes.add(frame);
  }

  void clear() {
    _current = null;
    if (!_changes.isClosed) _changes.add(null);
  }

  void close() {
    clear();
    unawaited(_changes.close());
  }
}
