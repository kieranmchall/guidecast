import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:network_core/network_core.dart';
import 'package:player_core/player_core.dart';

import 'src/transport.dart';

/// A single direct-only cursor for a decoder that pulls private bytes.
/// Construct in SessionPlayer.load after access and focus checks. Close
/// synchronously in release, even when a request is still in flight.
/// Operations throw only PlayerFailure. Keep diagnostics on the Dart side.
final class ProtectedMedia {
  factory ProtectedMedia(Tune tune, OriginPolicy policy, MediaSource source) {
    if (!tune.active) throw PlayerFailure.cancelled;
    if (_claimed[tune] == true) throw PlayerFailure.unavailable;
    _claimed[tune] = true;
    if (!policy.allows(source.uri)) throw PlayerFailure.refused;
    try {
      return ProtectedMedia._(
        tune,
        MediaInput(policy, source, kind: tune.kind, useEnvironmentProxy: false),
      );
    } catch (_) {
      throw PlayerFailure.transport;
    }
  }

  ProtectedMedia._(this._tune, this._input) {
    unawaited(_tune.cancelled.then((_) => close()));
  }

  // Closing a cursor never authorizes another stream on the same tune.
  static final _claimed = Expando<bool>();
  static const maxRead = 64 * 1024;
  final Tune _tune;
  final MediaInput _input;
  bool _started = false, _busy = false, _closed = false;
  int _offset = 0, _consumed = 0;
  List<int> _pending = const [];

  InputProblem? _problem;
  InputProblem? get inputProblem => _problem;
  UnsupportedMedia? get unsupported => _input.unsupported;

  /// Only report this after a picture has been presented.
  LiveRefreshFailure? get liveRefresh => _input.liveRefresh;

  void _checkActive() {
    if (_closed || !_tune.active) throw PlayerFailure.cancelled;
  }

  Never _fail(Object error) {
    final cancelled = _closed || !_tune.active;
    final failure = cancelled ? PlayerFailure.cancelled : _input.failure(error);
    if (!cancelled) _problem = _input.problem(error);
    close();
    throw failure;
  }

  /// Returns the validated seekable length, or -1 for a sequential stream.
  /// HLS playlists are processed entirely here. Only TS bytes reach the reader.
  Future<int> start() async {
    _checkActive();
    if (_started) throw PlayerFailure.unavailable;
    _started = _busy = true;
    try {
      await _input.start().timeout(mediaTimeout);
      _checkActive();
      return _length;
    } catch (error) {
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  int get _length => _tune.kind == MediaKind.live ? -1 : _input.length;

  /// Short reads are allowed. Null marks EOF. A seek replaces the previous
  /// response, preserving this tune's handoff and representation checks.
  Future<Uint8List?> read(int position, int limit) async {
    _checkActive();
    if (!_started || _busy) throw PlayerFailure.unavailable;
    if (limit <= 0 ||
        limit > maxRead ||
        position < 0 ||
        (_length < 0 ? position != _offset : position > _length)) {
      throw PlayerFailure.unsupported;
    }
    if (position == _length) return null;
    _busy = true;
    try {
      if (position != _offset) {
        await _input.reposition(position);
        _checkActive();
        _offset = position;
        _pending = const [];
        _consumed = 0;
      }
      while (_consumed == _pending.length) {
        final chunk = await _input.next();
        _checkActive();
        if (chunk == null) {
          if (_length >= 0) throw PlayerFailure.transport;
          return null;
        }
        _pending = chunk;
        _consumed = 0;
      }
      final count = min(limit, _pending.length - _consumed);
      if (_length >= 0 && count > _length - _offset) {
        throw PlayerFailure.transport;
      }
      // Do not expose any of the surrounding response buffer to the decoder.
      final bytes = Uint8List(count)..setRange(0, count, _pending, _consumed);
      _offset += count;
      _consumed += count;
      return bytes;
    } catch (error) {
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _pending = const [];
    _input.close();
  }
}
