import 'package:design_system/design_system.dart' show GcPlaybackInput;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:player_mpv/playback_activity.dart';

/// Registered only while the session has confirmed playing video. On resume
/// after a pause, read the current focus again before requesting an activity.
void Function() beginFocusedPlayback(
  void Function(IdleActivityFailure?) report, {
  void Function()? Function() acquire = preventIdleSleep,
}) {
  final binding = WidgetsBinding.instance;
  final focus = _PlaybackFocus(acquire, report);
  binding.addObserver(focus);
  focus.update(GcPlaybackInput.appIsActive);
  return () {
    binding.removeObserver(focus);
    focus.close();
  };
}

final class _PlaybackFocus with WidgetsBindingObserver {
  _PlaybackFocus(this.acquire, this.report);
  final void Function(IdleActivityFailure?) report;
  final void Function()? Function() acquire;
  void Function()? _release;
  bool _closed = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      update(state == AppLifecycleState.resumed);

  void update(bool focused) {
    final active = !_closed && focused;
    try {
      if (active) {
        if (_release != null) return;
        _release = acquire();
        if (_release != null) report(null);
      } else {
        final release = _release;
        _release = null;
        release?.call();
      }
    } on IdleActivityFailure catch (failure) {
      report(failure);
    } catch (_) {
      report(
        active ? IdleActivityFailure.acquisition : IdleActivityFailure.release,
      );
    }
  }

  void close() {
    _closed = true;
    update(false);
  }
}
