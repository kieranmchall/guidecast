import 'dart:async';

import 'player_core.dart';

/// Resources whose previous release prevented a new playback grant.
abstract interface class PlaybackCleanup {
  bool get playerFailed;
  bool get textureFailed;
  bool get focusFailed;
}

/// Optional detail for PlayerFailure.focusCleanupFailed. The failed tune
/// identifies the request even when another account has since opened.
abstract interface class BlockedCleanupSource {
  PlaybackCleanup? blockedCleanup(Tune tune);
}

enum AudioFocusDecision {
  granted(null),
  denied(PlayerFailure.focusDenied),
  unavailable(PlayerFailure.focusService),
  nativeFailure(PlayerFailure.focusNative),
  channelFailure(PlayerFailure.focusChannel),
  invalidReply(PlayerFailure.focusReply),
  timeout(PlayerFailure.focusTimeout),
  cleanupPending(PlayerFailure.focusCleanupPending),
  cleanupFailed(PlayerFailure.focusCleanupFailed),
  cancelled(PlayerFailure.cancelled);

  const AudioFocusDecision(this.failure);
  final PlayerFailure? failure;
}

/// One permission to produce sound. A host can replace a session while
/// a grant or loss is in flight, so request IDs span player lifetimes.
final class AudioFocusLease {
  AudioFocusLease({
    required Future<AudioFocusDecision> Function(int) acquire,
    required void Function(int) abandon,
  }) : _abandon = abandon {
    _deadline = Timer(
      const Duration(seconds: 2),
      () => _close(AudioFocusDecision.timeout),
    );
    unawaited(_request(acquire));
  }

  static int _sequence = 0;
  final int id = ++_sequence;
  final void Function(int) _abandon;
  final _decision = Completer<AudioFocusDecision>();
  late final Timer _deadline;
  bool _released = false;

  /// Only a timely, explicit grant permits the engine to load media.
  Future<AudioFocusDecision> get decision => _decision.future;

  Future<void> _request(
    Future<AudioFocusDecision> Function(int) acquire,
  ) async {
    final AudioFocusDecision result;
    try {
      result = await acquire(id);
    } catch (_) {
      // The host could not deliver a typed reply. Never expose its error.
      _close(AudioFocusDecision.channelFailure);
      return;
    }
    if (_released) return;
    if (result == AudioFocusDecision.granted) {
      _deadline.cancel();
      _decision.complete(result);
    } else {
      _close(result);
    }
  }

  void release() => _close(AudioFocusDecision.cancelled);

  void _close(AudioFocusDecision decision) {
    if (_released) return;
    _released = true;
    _deadline.cancel();
    if (!_decision.isCompleted) _decision.complete(decision);
    _abandon(id);
  }
}
