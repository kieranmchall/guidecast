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
    implements PlayerEngine, BlockedCleanupSource {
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

  // A failed acquire has no reader. Keep diagnostics on that tune so a
  // delayed error cannot inherit the next account's grant result.
  final _blocked = Expando<AndroidMediaCleanup>();
  @override
  AndroidMediaCleanup? blockedCleanup(Tune tune) => _blocked[tune];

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
      AndroidMediaCleanup? blocked;
      final lease = _focus = _owner = AudioFocusLease(
        acquire: (id) async {
          final reply = await _channel.invokeMethod<Object>('acquire', id);
          if (reply case ['CLEANUP_FAILED', final reason]) {
            blocked = AndroidMediaCleanup._decode(reason);
            if (blocked == null || blocked == AndroidMediaCleanup.clean) {
              return AudioFocusDecision.invalidReply;
            }
            return AudioFocusDecision.cleanupFailed;
          }
          return switch (reply) {
            'GRANTED' => AudioFocusDecision.granted,
            'DENIED' => AudioFocusDecision.denied,
            'UNAVAILABLE' => AudioFocusDecision.unavailable,
            'NATIVE_FAILURE' => AudioFocusDecision.nativeFailure,
            'CLEANUP_PENDING' => AudioFocusDecision.cleanupPending,
            'CLEANUP_FAILED' => AudioFocusDecision.cleanupFailed,
            _ => AudioFocusDecision.invalidReply,
          };
        },
        abandon: (id) => unawaited(_abandon(id)),
      );
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'lost' &&
            call.arguments is int &&
            call.arguments == lease.id) {
          _interrupt(lease, tune);
        }
        if (call.method == 'terminal') {
          final reader = _reader;
          if (reader != null && reader._lease == lease) {
            reader._terminal(call.arguments);
          }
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
      if (result == AudioFocusDecision.cleanupFailed) _blocked[tune] = blocked;
      if (result.failure case final failure?) throw failure;
      if (mediaPolicy case final policy?) {
        _reader = AndroidMediaReader._(
          lease,
          tune,
          ProtectedMedia(tune, policy, source),
          source.format,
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
/// Native startup receives a grant, an allowlisted format and a validated length.
/// Keep transport failures here for SessionPlayer.fail, including the original
/// stage and cause. Never pass an exception or a source through the channel.
final class AndroidMediaReader {
  AndroidMediaReader._(this._lease, this._tune, this._input, this._format);
  final StreamFormat _format;
  int? _length;
  bool _sent = false;
  late final Duration _deadline;
  Timer? _terminalTimer;
  final _end = Completer<AndroidMediaEnd?>();
  final _pending = <Completer<void>>{};

  /// Null indicates cancellation or a synchronous command failure.
  Future<AndroidMediaEnd?> get terminal => _end.future;

  final AudioFocusLease _lease;
  final Tune _tune;
  final ProtectedMedia _input;
  bool _closed = false;
  PlaybackFailed? _failure;

  int get grantId => _lease.id;
  PlaybackFailed? get failure => _failure;
  bool get _active =>
      !_closed && _tune.active && _lease == AndroidPlayback._owner;

  bool get _canRead => _active && _failure == null && _terminalTimer == null;

  Future<int> start() async {
    if (!_canRead) throw PlayerFailure.cancelled;
    try {
      final length = await _input.start();
      if (!_active) throw PlayerFailure.cancelled;
      return _length = length;
    } on PlayerFailure catch (error) {
      if (!_active) throw PlayerFailure.cancelled;
      if (error != PlayerFailure.unavailable) _failed(error);
      rethrow;
    }
  }

  Future<Object> _pull(Object? request) async {
    if (!_canRead) return 'CLOSED';
    if (request case [int id, int position, int count]) {
      if (id != grantId) return 'CLOSED';
      try {
        final bytes = await _input.read(position, count);
        if (!_canRead) return 'CLOSED';
        return bytes ?? 'EOF';
      } on PlayerFailure catch (error) {
        if (!_canRead) return 'CLOSED';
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
    // An active session will report the native refusal and cleanup too.
    // Keep that callback registered while the input is already closed.
    if (_sent) {
      _input.close();
    } else {
      close();
    }
  }

  Future<AndroidMediaReply> startSession({required Duration deadline}) async {
    if (!_active) throw PlayerFailure.cancelled;
    final length = _length;
    if (length == null || _sent) throw PlayerFailure.unavailable;
    final format = switch (_format) {
      StreamFormat.transportStream || StreamFormat.hls => 'ts',
      StreamFormat.mp4 => 'mp4',
      StreamFormat.mkv => 'mkv',
    };
    if (deadline <= Duration.zero) throw PlayerFailure.unsupported;
    _deadline = deadline;
    _sent = true;
    return _command('start', [format, length]);
  }

  Future<AndroidMediaReply> play() => _command('play');
  Future<AndroidMediaReply> pause() => _command('pause');
  Future<AndroidMediaReply> seek(Duration position) {
    if (position.isNegative) return Future.error(PlayerFailure.unsupported);
    return _command('seek', [position.inMilliseconds]);
  }

  Future<AndroidMediaReply> status() => _command('status');
  Future<AndroidMediaReply> stop() => _command('stop');

  Future<AndroidMediaReply> _command(
    String method, [
    List<Object> args = const [],
  ]) async {
    if (!_active) throw PlayerFailure.cancelled;
    if (!_sent) throw PlayerFailure.unavailable;
    const pending = AndroidMediaReply._(AndroidMediaResult.pending);
    if (_terminalTimer != null) return pending;
    final cancelled = Completer<void>();
    _pending.add(cancelled);
    AndroidMediaReply reply;
    try {
      final raw = await Future.any<Object?>([
        AndroidPlayback._channel.invokeMethod<Object>(method, [
          grantId,
          ...args,
        ]),
        cancelled.future.then<Object?>((_) => null),
      ]).timeout(_deadline);
      reply = AndroidMediaReply._decode(method, raw);
    } on TimeoutException {
      reply = const AndroidMediaReply._(AndroidMediaResult.timeout);
    } catch (_) {
      reply = const AndroidMediaReply._(AndroidMediaResult.channel);
    } finally {
      _pending.remove(cancelled);
    }
    if (!_active) throw PlayerFailure.cancelled;
    // A later CLOSED reply is not the outcome of a deferred terminal
    // event. From the first PENDING, only that event or cancellation wins.
    if (_terminalTimer != null) return pending;
    if (reply.result == AndroidMediaResult.pending) {
      _terminalTimer = Timer(_deadline, () {
        if (!_active) return;
        _end.complete(const AndroidMediaEnd._('TVM-ENDTIMEOUT', null, null));
        close();
      });
      _input.close();
      _wakeCommands();
      return pending;
    }
    if (reply.cleanup != null ||
        reply.result.fatal ||
        (method == 'start' && reply.result != AndroidMediaResult.accepted)) {
      close();
    }
    return reply;
  }

  void _terminal(Object? value) {
    if (!_active ||
        !_sent ||
        value is! List ||
        value.isEmpty ||
        value.first is! int ||
        value.first != grantId)
      return;
    _end.complete(AndroidMediaEnd._decode(value));
    close();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _terminalTimer?.cancel();
    _input.close();
    if (!_end.isCompleted) _end.complete(null);
    _wakeCommands();
    if (_sent) _lease.release();
  }

  void _wakeCommands() {
    for (final cancelled in _pending) {
      cancelled.complete();
    }
    _pending.clear();
  }
}

enum AndroidMediaCleanup implements PlaybackCleanup {
  clean('CLEAN'),
  player('PLAYER'),
  platform('PLATFORM'),
  both('BOTH'),
  texture('TEXTURE'),
  playerTexture('PLAYER_TEXTURE'),
  platformTexture('PLATFORM_TEXTURE'),
  all('ALL');

  const AndroidMediaCleanup(this._wire);
  final String _wire;

  @override
  bool get playerFailed =>
      this == player || this == both || this == playerTexture || this == all;
  @override
  bool get focusFailed =>
      this == platform ||
      this == both ||
      this == platformTexture ||
      this == all;
  @override
  bool get textureFailed =>
      this == texture ||
      this == playerTexture ||
      this == platformTexture ||
      this == all;

  String? get playerCode => playerFailed ? 'TVM-RELEASE' : null;
  String? get focusCode => focusFailed ? 'TVM-ABANDON' : null;
  String? get textureCode => textureFailed ? 'TVM-TEXTURE-RELEASE' : null;

  static AndroidMediaCleanup? _decode(Object? raw) {
    for (final value in values) {
      if (value._wire == raw) return value;
    }
    return null;
  }
}

/// Only fixed command results cross the adapter. A successful dispatch
/// establishes neither active playback nor a visible frame.
enum AndroidMediaResult {
  accepted('ACCEPTED'),
  pending('PENDING'),
  closed('TVM-CLOSED', fatal: true),
  busy('TVM-BUSY'),
  invalid('TVM-INPUT'),
  started('TVM-STARTED'),
  notStarted('TVM-NOTSTARTED'),
  invalidPosition('TVM-POSITION'),
  unseekable('TVM-UNSEEKABLE'),
  sequential('TVM-SEQUENTIAL'),
  detached('TVM-NOSURFACE'),
  allocation('TVM-ALLOCATE', fatal: true),
  target('TVM-TARGET', fatal: true),
  configure('TVM-TEXTURE', fatal: true),
  source('TVM-FACTORY', fatal: true),
  engine('TVM-ENGINE', fatal: true),
  surface('TVM-SURFACE', fatal: true),
  invalidSurface('TVM-INVALIDSURFACE', fatal: true),
  prepare('TVM-PREPARE', fatal: true),
  play('TVM-PLAY', fatal: true),
  pause('TVM-PAUSE', fatal: true),
  seek('TVM-SEEK', fatal: true),
  status('TVM-STATUS', fatal: true),
  channel('TVM-COMMAND', fatal: true),
  timeout('TVM-DEADLINE', fatal: true),
  malformed('TVM-RESPONSE', fatal: true);

  const AndroidMediaResult(this.code, {this.fatal = false});
  final String code;
  final bool fatal;

  bool _valid(String method, bool released) => switch (this) {
    accepted => released == (method == 'stop'),
    pending || closed || invalid => !released,
    busy || started => !released && method == 'start',
    notStarted => !released && method != 'start',
    invalidPosition ||
    unseekable ||
    sequential => !released && method == 'seek',
    detached => !released && method == 'play',
    allocation ||
    target ||
    configure ||
    source ||
    engine ||
    surface ||
    invalidSurface ||
    prepare => released && method == 'start',
    play => released && (method == 'play' || method == 'start'),
    pause => released && method == 'pause',
    seek => released && method == 'seek',
    status => released && method == 'status',
    channel || timeout || malformed => false,
  };
}

typedef AndroidMediaStatus = ({
  bool buffering,
  bool playing,
  bool paused,
  bool seekable,
  int positionMs,
  int? durationMs,
});

final class AndroidMediaReply {
  const AndroidMediaReply._(this.result, [this.cleanup, this.status]);
  final AndroidMediaResult result;
  final AndroidMediaCleanup? cleanup;
  final AndroidMediaStatus? status;

  static AndroidMediaReply _decode(String method, Object? raw) {
    const bad = AndroidMediaReply._(AndroidMediaResult.malformed);
    if (raw case [String code, final cleanup, final snapshot]) {
      final cause = AndroidMediaResult.values.firstWhere(
        (value) => value.code == code,
        orElse: () => AndroidMediaResult.malformed,
      );
      final released = AndroidMediaCleanup._decode(cleanup);
      if (cleanup != null && released == null) return bad;
      if (!cause._valid(method, released != null)) return bad;
      if (cause == AndroidMediaResult.accepted && method == 'status') {
        if (snapshot case [
          bool buffering,
          bool playing,
          bool paused,
          bool seekable,
          int position,
          int? duration,
        ]) {
          if (released != null ||
              position.isNegative ||
              (duration?.isNegative ?? false) ||
              (playing && (paused || buffering)))
            return bad;
          return AndroidMediaReply._(cause, null, (
            buffering: buffering,
            playing: playing,
            paused: paused,
            seekable: seekable,
            positionMs: position,
            durationMs: duration,
          ));
        }
        return bad;
      }
      if (snapshot != null) return bad;
      return AndroidMediaReply._(cause, released);
    }
    return bad;
  }
}

final class AndroidMediaEnd {
  const AndroidMediaEnd._(this.code, this.refusal, this.cleanup);
  final String? code;
  final String? refusal;
  final AndroidMediaCleanup? cleanup;

  static const _refusals = {
    'TVM-CLOSED',
    'TVM-METHOD',
    'TVM-HEADERS',
    'TVM-ROLE',
    'TVM-KEY',
    'TVM-LOAD',
    'TVM-SOURCE',
    'TVM-RANGE',
    'TVM-READ',
    'TVM-BUSY',
    'TVM-INPUT',
    'TVM-PULL',
    'TVM-POST',
    'TVM-DISPATCH',
    'TVM-SEND',
    'TVM-CHANNEL',
    'TVM-HANDLER',
    'TVM-REPLY',
    'TVM-DRAIN',
    'TVM-COUNT',
    'TVM-SHORT',
    'TVM-INTERRUPTED',
  };

  static final _failure = RegExp(
    r'^TV[PR](0[1-9]|1[0-9]|2[0-8]|3[1-4]|4[1-6]|5[1-4]|6[0-8]|7[1-9]|99)$',
  );

  static AndroidMediaEnd _decode(Object? raw) {
    if (raw case [int _, final code, final refusal, final cleanup]) {
      final result = AndroidMediaCleanup._decode(cleanup);
      if (result != null) {
        if (code == null && refusal == null)
          return AndroidMediaEnd._(null, null, result);
        if (code is String &&
            _failure.firstMatch(code)?.end == code.length &&
            (refusal == null ||
                refusal is String && _refusals.contains(refusal))) {
          return AndroidMediaEnd._(code, refusal as String?, result);
        }
      }
    }
    return const AndroidMediaEnd._('TVM-TERMINAL', null, null);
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
