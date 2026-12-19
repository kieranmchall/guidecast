part of 'engine.dart';

extension OutputFailure on VideoOutput {
  PlayerFailure get failure => switch (this) {
    VideoOutput.noRegistry => PlayerFailure.videoRegistry,
    VideoOutput.noGraphicsContext => PlayerFailure.videoContext,
    VideoOutput.registrationFailed => PlayerFailure.videoTexture,
    VideoOutput.rendererUnavailable => PlayerFailure.videoRenderer,
    VideoOutput.surfaceUnavailable => PlayerFailure.videoSurface,
    VideoOutput.renderFailed => PlayerFailure.videoDraw,
    _ => PlayerFailure.videoOutput,
  };
}

/// Only an explicit retry of this selection can consume a failed handoff.
/// Retain an opaque token, never the source, login or a media identifier.
final class OutputRetry {
  Object? _key;
  int _reason = 0;
  void arm(Object? key, VideoOutput cause) {
    _key = key;
    _reason = cause.nativeValue;
  }

  int take(Object? key) {
    final matches = key != null && identical(_key, key);
    _key = null;
    return matches ? _reason : 0;
  }
}

/// One instance per tune. Audio, redraws and a successful command enqueue
/// cannot confirm recovery. Paused time does not count against the deadline.
final class OutputRecovery {
  static const limit = Duration(seconds: 3);
  OutputRecovery(this._expired, {Stopwatch? activeTime})
    : _activeTime = activeTime ?? Stopwatch();
  final Stopwatch _activeTime;
  final void Function() _expired;
  Timer? _timer;
  bool _visible = false;
  bool _waiting = false;
  bool get waiting => _waiting;
  void begin({required bool paused}) {
    cancel();
    _activeTime.reset();
    _visible = false;
    _waiting = true;
    pause(paused);
  }

  void pause(bool paused) {
    if (!_waiting) return;
    if (paused) {
      _activeTime.stop();
      _timer?.cancel();
      _timer = null;
    } else if (_timer == null) {
      // A pause suspends this handoff. Only a new handoff gets a full budget.
      _timer = Timer(limit - _activeTime.elapsed, _expired);
      _activeTime.start();
    }
  }

  bool present({required bool fresh}) {
    if (fresh) {
      _visible = true;
      cancel();
    }
    return _visible;
  }

  void cancel() {
    _activeTime.stop();
    _timer?.cancel();
    _timer = null;
    _waiting = false;
  }
}
