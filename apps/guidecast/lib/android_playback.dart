import 'dart:async';

import 'package:design_system/design_system.dart' show GcVideoFeed;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:network_core/network_core.dart';
import 'package:player_core/audio_focus.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/protected_media.dart';

/// The library stops its current sessions on Home or sleep. Guard the engine
/// too, so a late selection cannot resolve a new source after that stop.
final class AndroidPlayback
    with WidgetsBindingObserver
    implements PlayerEngine {
  // A restored session can be created midway through a lifecycle change.
  AndroidPlayback(
    this._engine, {
    required this.onLiveInterruption,
    this.mediaPolicy,
  }) : _suspended =
           WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed {
    WidgetsBinding.instance.addObserver(this);
  }

  final PlayerEngine _engine;
  // Live retries are owned by the session, outside the player. Cancel them
  // together with the current tune so an interruption cannot restart audio.
  final void Function() onLiveInterruption;
  static const _channel = MethodChannel('guidecast.android/focus');
  static AudioFocusLease? _owner;
  // The channel, foreground grant and input have exactly one owner across
  // account changes. The setup host supplies no policy and cannot read.
  final OriginPolicy? mediaPolicy;
  static AndroidMediaReader? _reader;

  AndroidMediaReader readerFor(Tune tune) {
    final reader = _reader;
    if (reader == null ||
        reader._lease != _focus ||
        reader._tune != tune ||
        !reader._active) {
      throw PlayerFailure.cancelled;
    }
    return reader;
  }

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
      _reader?.close();
      _reader = null;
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
        if (call.method == 'read') {
          final reader = _reader;
          if (reader == null || reader._lease != lease) return 'CLOSED';
          return reader._pull(call.arguments);
        }
        return null;
      });
      // End-of-media, replacement and driver failure also end the lease.
      unawaited(tune.cancelled.then((_) => _release(lease)));
      final result = await lease.decision;
      if (_owner != lease || _focus != lease || !tune.active)
        throw PlayerFailure.cancelled;
      // A failed initial request is actionable. Leave ordinary focus loss
      // and supersession on the separate, silent stop path.
      if (result.failure case final failure?) throw failure;
      if (mediaPolicy case final policy?) {
        _reader = AndroidMediaReader._(
          lease,
          tune,
          ProtectedMedia(tune, policy, source),
        );
      }
      return source;
    });
  }

  void _interrupt(AudioFocusLease lease, Tune tune) {
    if (lease != _focus || !tune.active) return;
    stop();
    if (tune.kind == MediaKind.live) onLiveInterruption();
  }

  void _release(AudioFocusLease lease) {
    if (_reader?._lease == lease) {
      _reader?.close();
      _reader = null;
    }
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

/// One Media3 source. The driver starts it in load and closes it in release.
/// Only grantId and the validated length are needed to prepare native input.
/// Keep transport failures here for SessionPlayer.fail, including the original
/// stage and cause. Never pass an exception or a source through the channel.
final class AndroidMediaReader {
  AndroidMediaReader._(this._lease, this._tune, this._input);
  final AudioFocusLease _lease;
  final Tune _tune;
  final ProtectedMedia _input;
  bool _closed = false;
  PlaybackFailed? _failure;

  int get grantId => _lease.id;
  PlaybackFailed? get failure => _failure;
  bool get _active =>
      !_closed && _tune.active && _lease == AndroidPlayback._owner;

  Future<int> start() async {
    if (!_active) throw PlayerFailure.cancelled;
    try {
      final length = await _input.start();
      if (!_active) throw PlayerFailure.cancelled;
      return length;
    } on PlayerFailure catch (error) {
      if (!_active) throw PlayerFailure.cancelled;
      if (error != PlayerFailure.unavailable) _failed(error);
      rethrow;
    }
  }

  Future<Object> _pull(Object? request) async {
    if (!_active) return 'CLOSED';
    if (request case [int id, int position, int count]) {
      if (id != grantId) return 'CLOSED';
      try {
        final bytes = await _input.read(position, count);
        if (!_active) return 'CLOSED';
        return bytes ?? 'EOF';
      } on PlayerFailure catch (error) {
        if (!_active) return 'CLOSED';
        if (error == PlayerFailure.unavailable) return 'BUSY';
        _failed(error);
        return 'PULL';
      }
    }
    return 'INPUT';
  }

  void _failed(PlayerFailure error) {
    _failure = PlaybackFailed(
      _tune.generation,
      error,
      inputProblem: _input.inputProblem,
      unsupported: _input.unsupported,
      liveRefresh: _input.liveRefresh,
    );
    close();
  }

  void close() {
    _closed = true;
    _input.close();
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
