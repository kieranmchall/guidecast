import 'dart:async';

/// One permission to produce sound. A host can replace a session while
/// a grant or loss is in flight, so request IDs span player lifetimes.
final class AudioFocusLease {
  AudioFocusLease({
    required Future<bool?> Function(int) acquire,
    required void Function(int) abandon,
  }) : _abandon = abandon {
    _deadline = Timer(const Duration(seconds: 2), release);
    unawaited(_request(acquire));
  }

  static int _sequence = 0;
  final int id = ++_sequence;
  final void Function(int) _abandon;
  final _grant = Completer<bool>();
  late final Timer _deadline;
  bool _released = false;

  /// Only a timely, explicit grant permits the engine to load media.
  Future<bool> get granted => _grant.future;

  Future<void> _request(Future<bool?> Function(int) acquire) async {
    try {
      if (await acquire(id) == true && !_released) {
        _deadline.cancel();
        _grant.complete(true);
        return;
      }
    } catch (_) {
      // Native errors may contain private data. No permission was confirmed.
    }
    release();
  }

  void release() {
    if (_released) return;
    _released = true;
    _deadline.cancel();
    if (!_grant.isCompleted) _grant.complete(false);
    _abandon(id);
  }
}
