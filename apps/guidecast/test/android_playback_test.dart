import 'dart:async';

import 'package:flutter/services.dart' show MethodCall, MethodChannel;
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
  const channel = MethodChannel('guidecast.android/focus');
  final messenger = binding.defaultBinaryMessenger;
  final requests = <int>[];
  final releases = <int>[];
  late Future<bool> Function() grant;
  var interruptions = 0;
  AndroidPlayback guard(ScriptedPlayer delegate) =>
      AndroidPlayback(delegate, onLiveInterruption: () => interruptions++);
  Future<void> notify(String method, int request) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, request)),
      null,
    );
  }

  setUp(() {
    transition(AppLifecycleState.resumed);
    interruptions = 0;
    requests.clear();
    releases.clear();
    grant = () async => true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final request = call.arguments as int;
      if (call.method == 'acquire') {
        requests.add(request);
        return grant();
      }
      if (call.method != 'abandon') return false;
      releases.add(request);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  });
  tearDown(() => transition(AppLifecycleState.resumed));
  group('Android foreground player contract', () {
    playerContract(() => guard(ScriptedPlayer()), _movie, _live);
  });

  for (final kind in MediaKind.values) {
    testWidgets('focus loss stops ${kind.name} without restarting on gain', (
      tester,
    ) async {
      final delegate = ScriptedPlayer();
      final player = guard(delegate);
      addTearDown(player.dispose);
      final source = kind == MediaKind.live ? _live : _movie;
      await player.open(kind, source);
      final request = requests.single;
      await notify('lost', request);
      await notify('gain', request);
      await tester.pump();
      expect(interruptions, kind == MediaKind.live ? 1 : 0);
      expect(delegate.commands, ['open', 'stop']);
      expect(releases, [request]);
      await player.open(kind, source);
      await notify('lost', request);
      expect(delegate.commands, ['open', 'stop', 'open']);
      expect(requests.last, isNot(request));
      player.dispose();
      expect(releases, requests);
    });

    testWidgets('TV Home stops ${kind.name} until explicit selection', (
      tester,
    ) async {
      final delegate = ScriptedPlayer();
      final player = guard(delegate);
      addTearDown(player.dispose);
      final source = kind == MediaKind.live ? _live : _movie;
      final first = await player.open(kind, source);
      transition(AppLifecycleState.inactive);
      expect(delegate.commands, ['open']);
      transition(AppLifecycleState.hidden);
      expect(delegate.commands, ['open', 'stop']);
      expect(releases.single, requests.single);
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

  testWidgets('a denied, missing or late grant cannot start sound', (
    tester,
  ) async {
    final delegate = ScriptedPlayer();
    final player = guard(delegate);
    addTearDown(player.dispose);
    for (final response in <Future<bool> Function()>[
      () async => false,
      () async => throw StateError('private marker'),
      () => Completer<bool>().future,
    ]) {
      grant = response;
      final check = expectLater(
        player.open(MediaKind.live, _live),
        throwsA(PlayerFailure.cancelled),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await check;
      expect(delegate.commands, isEmpty);
      expect(releases, requests);
    }
    expect(interruptions, 3);
  });

  testWidgets('old grant and loss cannot affect a replacement tune', (
    tester,
  ) async {
    final delegate = ScriptedPlayer();
    final player = guard(delegate);
    addTearDown(player.dispose);
    final delayed = Completer<bool>();
    grant = () => delayed.future;
    final cancelled = expectLater(
      player.open(MediaKind.live, _live),
      throwsA(PlayerFailure.cancelled),
    );
    await tester.pump();
    final old = requests.single;
    grant = () async => true;
    await player.open(MediaKind.onDemand, _movie);
    await cancelled;
    delayed.complete(true);
    await notify('lost', old);
    await tester.pump();
    expect(delegate.commands, ['open']);
    expect(interruptions, 0);
    expect(releases, [old]);
    delegate.finish();
    await tester.pump();
    expect(releases, requests);
    await player.open(MediaKind.live, _live);
    delegate.interrupt(PlayerFailure.decode);
    await tester.pump();
    expect(releases, requests);
  });

  for (final interruption in ['sleep', 'loss', 'dispose']) {
    testWidgets('$interruption cancels a pending focus grant immediately', (
      tester,
    ) async {
      final delegate = ScriptedPlayer();
      final player = guard(delegate);
      addTearDown(player.dispose);
      final delayed = Completer<bool>();
      grant = () => delayed.future;
      final cancelled = expectLater(
        player.open(MediaKind.live, _live),
        throwsA(PlayerFailure.cancelled),
      );
      await tester.pump();
      final request = requests.single;
      switch (interruption) {
        case 'sleep':
          transition(AppLifecycleState.hidden);
          transition(AppLifecycleState.resumed);
        case 'loss':
          await notify('lost', request);
        case 'dispose':
          player.dispose();
      }
      await cancelled;
      expect(releases, [request]);
      delayed.complete(true);
      await tester.pump();
      expect(delegate.commands, isEmpty);
      expect(interruptions, interruption == 'loss' ? 1 : 0);
    });
  }

  testWidgets('sleep cancels pending media even if it resolves after return', (
    tester,
  ) async {
    final delegate = ScriptedPlayer();
    final player = guard(delegate);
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
    final player = guard(delegate);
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
