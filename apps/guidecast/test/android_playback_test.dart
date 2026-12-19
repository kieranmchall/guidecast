import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/android_playback.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';

Future<MediaSource> _movie(Tune _) async =>
    MediaSource(Uri.parse('https://example.invalid/movie'), StreamFormat.mkv);

Future<MediaSource> _live(Tune _) async =>
    MediaSource(Uri.parse('https://example.invalid/live'), StreamFormat.hls);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final transition = binding.handleAppLifecycleStateChanged;
  setUp(() => transition(AppLifecycleState.resumed));
  tearDown(() => transition(AppLifecycleState.resumed));
  group('Android foreground player contract', () {
    playerContract(() => AndroidPlayback(ScriptedPlayer()), _movie, _live);
  });

  for (final kind in MediaKind.values) {
    testWidgets('TV Home stops ${kind.name} until explicit selection', (
      tester,
    ) async {
      final delegate = ScriptedPlayer();
      final player = AndroidPlayback(delegate);
      addTearDown(player.dispose);
      final source = kind == MediaKind.live ? _live : _movie;
      final first = await player.open(kind, source);
      transition(AppLifecycleState.inactive);
      expect(delegate.commands, ['open']);
      transition(AppLifecycleState.hidden);
      expect(delegate.commands, ['open', 'stop']);
      transition(AppLifecycleState.paused);
      expect(() => player.pause(false), throwsA(PlayerFailure.unavailable));
      transition(AppLifecycleState.inactive);
      var resolutions = 0;
      await expectLater(
        player.open(kind, (tune) {
          resolutions++;
          return source(tune);
        }),
        throwsA(PlayerFailure.cancelled),
      );
      expect(resolutions, 0);
      transition(AppLifecycleState.resumed);
      await tester.pump();
      expect(delegate.commands, ['open', 'stop']);
      expect(await player.open(kind, source), greaterThan(first));
      expect(delegate.commands, ['open', 'stop', 'open']);
      transition(AppLifecycleState.detached);
      expect(delegate.commands, ['open', 'stop', 'open', 'stop']);
    });
  }

  testWidgets('sleep cancels pending media even if it resolves after return', (
    tester,
  ) async {
    final delegate = ScriptedPlayer();
    final player = AndroidPlayback(delegate);
    addTearDown(player.dispose);
    final delayed = Completer<MediaSource>();
    late Tune pending;
    final opening = player.open(MediaKind.live, (tune) {
      pending = tune;
      return delayed.future;
    });
    final cancelled = expectLater(opening, throwsA(PlayerFailure.cancelled));
    transition(AppLifecycleState.paused);
    expect(pending.active, isFalse);
    await cancelled;
    transition(AppLifecycleState.resumed);
    await player.open(MediaKind.onDemand, _movie);
    delayed.complete(await _live(pending));
    await tester.pump();
    expect(delegate.commands, ['open']);
  });

  testWidgets('a session restored while hidden cannot start playback', (
    tester,
  ) async {
    transition(AppLifecycleState.hidden);
    final delegate = ScriptedPlayer();
    final player = AndroidPlayback(delegate);
    addTearDown(player.dispose);
    await expectLater(
      player.open(MediaKind.onDemand, _movie),
      throwsA(PlayerFailure.cancelled),
    );
    transition(AppLifecycleState.resumed);
    await tester.pump();
    expect(delegate.commands, isEmpty);
    player.dispose();
    transition(AppLifecycleState.paused);
    await expectLater(
      player.open(MediaKind.live, _live),
      throwsA(PlayerFailure.closed),
    );
  });
}
