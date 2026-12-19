import 'dart:async';

import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:player_core/player_core.dart';

/// Test-host probe. Observe one synthetic session without controlling it.
/// Times are callback receipt times, not native render or audio timestamps.
final class VisibilityTrace with WidgetsBindingObserver {
  VisibilityTrace(PlayerEngine player) {
    WidgetsBinding.instance.addObserver(this);
    _subscription = player.events.listen((event) {
      _generation ??= event.generation;
      if (event.generation != _generation) changedGeneration = true;
      // Sample high-frequency events without filling the transition log.
      if (event is PositionChanged) position = event.position;
      if (event is TracksChanged) hasAudio = event.audio != null;
      if (event is PhaseChanged) _record('player.${event.phase.name}');
      if (event is PlaybackFailed) _record('player.failed');
    }, onDone: () => _record('player.closed'));
  }

  final _clock = Stopwatch()..start();
  final _records = <({int elapsedMs, String event})>[];
  late final StreamSubscription<PlayerEvent> _subscription;
  int? _generation;
  Duration? position;
  bool hasAudio = false;
  bool changedGeneration = false;
  bool truncated = false;

  List<({int elapsedMs, String event})> get records =>
      List.unmodifiable(_records);

  void _record(String event) {
    if (_records.length == 64) {
      truncated = true;
      return;
    }
    _records.add((elapsedMs: _clock.elapsedMilliseconds, event: event));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _record('app.${state.name}');

  @override
  void didChangeMetrics() => _record('window.metrics');

  Future<void> close() async {
    WidgetsBinding.instance.removeObserver(this);
    await _subscription.cancel();
    _clock.stop();
  }
}
