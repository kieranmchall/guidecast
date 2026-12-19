import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:flutter/widgets.dart' show AppLifecycleState, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/android_playback.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';

import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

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
  late Future<Object?> Function() grant;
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
    grant = () async => 'GRANTED';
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
  group('Synthetic Android video output', () {
    final commands = <String>[];
    Future<void> videoEvent(String method, Object value) =>
        messenger.handlePlatformMessage(
          _Probe.channel.name,
          _Probe.channel.codec.encodeMethodCall(MethodCall(method, value)),
          null,
        );
    setUp(() {
      commands.clear();
      var timestamp = 0;
      messenger.setMockMethodCallHandler(_Probe.channel, (call) async {
        commands.add(call.method);
        if (call.method == 'close') return 'RELEASED';
        if (call.method == 'rendered') return timestamp += 500000;
        if (call.method == 'start') {
          await videoEvent('SUBMITTED', [call.arguments, 0, 160, 96]);
        }
        return true;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(_Probe.channel, null),
      );
    });

    androidTextureContract();

    test('surface loss clears late subscribers until a fresh frame', () async {
      final probe = _Probe();
      addTearDown(probe.close);
      await probe.start();
      final frames = <int?>[];
      final sub = probe.feed.frames.listen(
        (frame) => frames.add(frame?.textureId),
      );
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);
      await videoEvent('SUBMITTED', [probe.id, 0, 160, 96]);
      await videoEvent('CLEARED', probe.id);
      await videoEvent('SUBMITTED', [probe.id - 1, 9, 160, 96]);
      await Future<void>.delayed(Duration.zero);
      expect(frames, [0, null]);
      final replay = <int?>[];
      final next = probe.feed.frames.listen(
        (frame) => replay.add(frame?.textureId),
      );
      addTearDown(next.cancel);
      await Future<void>.delayed(Duration.zero);
      expect(replay, isEmpty);
      await videoEvent('SUBMITTED', [probe.id, 0, 160, 96]);
      await Future<void>.delayed(Duration.zero);
      expect(frames, [0, null, 0]);
      expect(replay, [0]);
      await probe.close();
      await Future<void>.delayed(Duration.zero);
      expect(replay, [0, null]);
      expect(commands, ['start', 'close']);
    });

    for (final error in {
      'ALLOCATION_FAILED': _Failure.allocation,
      'SURFACE_INVALID': _Failure.invalid,
      'BIND_FAILED': _Failure.bind,
      'UNBIND_FAILED': _Failure.unbind,
      'CODEC_UNAVAILABLE': _Failure.noCodec,
      'CODEC_OPEN': _Failure.configure,
      'CODEC_INPUT': _Failure.input,
      'CODEC_OUTPUT': _Failure.output,
      'CODEC_RELEASE': _Failure.release,
      'private marker': _Failure.unknown,
    }.entries) {
      test('native probe error retains only ${error.value.name}', () async {
        final probe = _Probe();
        addTearDown(probe.close);
        messenger.setMockMethodCallHandler(_Probe.channel, (call) async {
          if (call.method == 'close') return 'RELEASED';
          if (call.method == 'start') await videoEvent(error.key, probe.id);
          return true;
        });
        await expectLater(probe.start(), throwsA(error.value));
      });
    }

    test(
      'a single submitted frame cannot establish surface progress',
      () async {
        final probe = _Probe(budget: const Duration(milliseconds: 80));
        addTearDown(probe.close);
        await probe.start();
        messenger.setMockMethodCallHandler(_Probe.channel, (call) async {
          if (call.method == 'close') return 'RELEASED';
          if (call.method == 'rendered') return 100000;
          return true;
        });
        await expectLater(probe.advance(), throwsA(_Failure.stalled));
        await videoEvent('CODEC_OUTPUT', probe.id);
        await expectLater(probe.advance(), throwsA(_Failure.output));
      },
    );

    test('close awaits the codec release and rejects stale events', () async {
      final probe = _Probe();
      await probe.start();
      final result = Completer<String>();
      var finished = false;
      messenger.setMockMethodCallHandler(_Probe.channel, (call) async {
        expect(call.method, 'close');
        expect(call.arguments, probe.id);
        return result.future;
      });
      final pending = probe.close();
      expect(probe.close(), same(pending));
      final observed = pending.then((_) => finished = true);
      await videoEvent('SUBMITTED', [probe.id, 0, 160, 96]);
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      result.complete('RELEASED');
      await observed;
      expect(finished, isTrue);
    });

    for (final error in {
      'CODEC_RELEASE': _Failure.release,
      'CODEC_RELEASE_TIMEOUT': _Failure.releaseTimeout,
      'CODEC_DETACHED': _Failure.detached,
      'private marker': _Failure.channel,
    }.entries) {
      test('close preserves ${error.value.name} after submission', () async {
        final probe = _Probe();
        await probe.start();
        messenger.setMockMethodCallHandler(
          _Probe.channel,
          (call) async => error.key,
        );
        await expectLater(probe.close(), throwsA(error.value));
      });
    }

    test('missing frame and missing close reply have bounded waits', () async {
      final probe = _Probe(budget: Duration.zero);
      final delayed = Completer<bool>();
      messenger.setMockMethodCallHandler(_Probe.channel, (call) async {
        commands.add(call.method);
        if (call.method == 'close') return delayed.future;
        return true;
      });
      await expectLater(probe.start(), throwsA(_Failure.timeout));
      await expectLater(probe.close(), throwsA(_Failure.timeout));
      delayed.complete(true);
      expect(commands, ['start', 'close']);
    });
  });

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

  testWidgets('focus acquisition preserves the failure without a retry', (
    tester,
  ) async {
    final delegate = ScriptedPlayer();
    final player = guard(delegate);
    addTearDown(player.dispose);
    final events = <PlayerFailure>[];
    final listener = player.events.listen((e) {
      if (e is PlaybackFailed) events.add(e.failure);
    });
    addTearDown(listener.cancel);
    final cases = <PlayerFailure, Future<Object?> Function()>{
      PlayerFailure.focusDenied: () async => 'DENIED',
      PlayerFailure.focusService: () async => 'UNAVAILABLE',
      PlayerFailure.focusNative: () async => 'NATIVE_FAILURE',
      PlayerFailure.focusChannel: () async =>
          throw StateError('private marker'),
      PlayerFailure.focusReply: () async => 'private marker',
      PlayerFailure.focusTimeout: () => Completer<String>().future,
    };
    for (final entry in cases.entries) {
      grant = entry.value;
      final check = expectLater(
        player.open(MediaKind.live, _live),
        throwsA(entry.key),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await check;
      expect(delegate.commands, isEmpty);
      expect(releases, requests);
    }
    expect(requests.length, cases.length);
    expect(events, cases.keys.toList());
    expect(interruptions, 0);
    grant = () async => null;
    await expectLater(
      player.open(MediaKind.onDemand, _movie),
      throwsA(PlayerFailure.focusReply),
    );
    expect(delegate.commands, isEmpty);
  });

  testWidgets(
    'live and movie acquisition retain focus codes without automatic retries',
    (tester) async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      for (final kind in [LibraryKind.live, LibraryKind.movies]) {
        db.beginSection(kind)
          ..stage([ListingRow('1', 'Synthetic', format: 'mp4')])
          ..commit();
      }
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials('https://example.invalid', 'synthetic', 'fixture'),
      );
      final delegate = ScriptedPlayer();
      late final PlaybackSession session;
      final player = AndroidPlayback(
        delegate,
        onLiveInterruption: () => session.stop(),
      );
      addTearDown(player.dispose);
      session = PlaybackSession(XtreamLive(player, vault, OriginPolicy(), db));
      addTearDown(session.dispose);
      final movie = XtreamOnDemandSession(player, db, vault, OriginPolicy());
      addTearDown(movie.stop);
      final cases = <String, Future<Object?> Function()>{
        'FOCUS-DENIED': () async => 'DENIED',
        'FOCUS-SERVICE': () async => 'UNAVAILABLE',
        'FOCUS-NATIVE': () async => 'NATIVE_FAILURE',
        'FOCUS-CHANNEL': () async => throw StateError('private marker'),
        'FOCUS-REPLY': () async => null,
        'FOCUS-TIMEOUT': () => Completer<String>().future,
      };
      for (final entry in cases.entries) {
        grant = entry.value;
        session.tune(LiveChannel('1'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 10));
        expect(session.status, LiveStatus.failed);
        expect(session.audioFocusProblem?.code, entry.key);
        expect(session.videoProblem, isNull);
        session.stop();
        final result = movie
            .play(
              const OnDemandTarget('1', 'Synthetic', format: 'mp4'),
              () => true,
            )
            .last;
        await tester.pump();
        await tester.pump(const Duration(seconds: 10));
        expect((await result).phase.audioFocusProblem?.code, entry.key);
        expect(delegate.commands, isEmpty);
      }
      expect(requests.length, cases.length * 2);
      expect(releases, requests);
      grant = () async => 'GRANTED';
      session.tune(LiveChannel('1'));
      await tester.pump();
      expect(session.status, LiveStatus.playing);
      expect(session.audioFocusProblem, isNull);
      delegate.stall();
      await tester.pump();
      expect(session.status, LiveStatus.reconnecting);
      await notify('lost', requests.last);
      await tester.pump(const Duration(minutes: 1));
      expect(session.status, LiveStatus.idle);
      expect(delegate.commands, ['open', 'stop']);
      expect(requests.length, cases.length * 2 + 1);
    },
  );

  testWidgets('old grant and loss cannot affect a replacement tune', (
    tester,
  ) async {
    final delegate = ScriptedPlayer();
    final player = guard(delegate);
    addTearDown(player.dispose);
    final delayed = Completer<String>();
    grant = () => delayed.future;
    final cancelled = expectLater(
      player.open(MediaKind.live, _live),
      throwsA(PlayerFailure.cancelled),
    );
    await tester.pump();
    final old = requests.single;
    grant = () async => 'GRANTED';
    await player.open(MediaKind.onDemand, _movie);
    await cancelled;
    delayed.complete('GRANTED');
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
      final delayed = Completer<String>();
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
      delayed.complete('GRANTED');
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

enum _Failure {
  allocation,
  invalid,
  bind,
  unbind,
  noCodec,
  configure,
  input,
  output,
  release,
  releaseTimeout,
  detached,
  stalled,
  timeout,
  channel,
  unknown,
}

/// The debug target accepts only a request ID. Decoder progress is observed
/// separately from submission and from the Flutter texture subscription.
final class _Probe {
  static const channel = MethodChannel('guidecast.android/video-probe');
  static const deadline = Duration(seconds: 3);
  _Probe({this.budget = deadline});
  final Duration budget;
  static int _sequence = 0;
  final id = ++_sequence;
  final feed = AndroidVideoFeed();
  final _ready = Completer<_Failure?>();
  bool _closed = false;
  _Failure? _failure;
  int _last = 0;

  Future<void> start() async {
    channel.setMethodCallHandler((call) async {
      if (_closed) return;
      final data = call.arguments;
      if ((call.method, data) case (
        'SUBMITTED',
        [int owner, int texture, int width, int height],
      )) {
        if (owner != id) return;
        feed.submitted(textureId: texture, columns: width, rows: height);
        if (!_ready.isCompleted) _ready.complete(null);
      } else if (data == id) {
        feed.clear();
        if (call.method == 'CLEARED') return;
        final failure = switch (call.method) {
          'ALLOCATION_FAILED' => _Failure.allocation,
          'SURFACE_INVALID' => _Failure.invalid,
          'BIND_FAILED' => _Failure.bind,
          'UNBIND_FAILED' => _Failure.unbind,
          'CODEC_UNAVAILABLE' => _Failure.noCodec,
          'CODEC_OPEN' => _Failure.configure,
          'CODEC_INPUT' => _Failure.input,
          'CODEC_OUTPUT' => _Failure.output,
          'CODEC_RELEASE' => _Failure.release,
          _ => _Failure.unknown,
        };
        _failure = failure;
        if (!_ready.isCompleted) _ready.complete(failure);
      }
    });
    if (await _command('start') != true) throw _Failure.channel;
    final failure = await _ready.future.timeout(
      budget,
      onTimeout: () => _Failure.timeout,
    );
    if (failure != null) throw failure;
  }

  // Require a new rendered timestamp from each surface view. The two
  // synthetic pictures alternate every five 100 ms frames.
  Future<int> advance() async {
    final timer = Stopwatch()..start();
    int? initial;
    while (timer.elapsed < budget) {
      if (_failure case final failure?) throw failure;
      final int? stamp;
      try {
        stamp = await channel.invokeMethod<int>('rendered', id).timeout(budget);
      } on TimeoutException {
        throw _Failure.timeout;
      } catch (_) {
        throw _failure ?? _Failure.channel;
      }
      if (stamp == null || stamp < _last) throw _Failure.stalled;
      if (stamp > 0) {
        final picture = ((stamp - 1) ~/ 500000).isEven;
        initial ??= stamp;
        if (stamp > _last && picture != ((initial - 1) ~/ 500000).isEven) {
          return _last = stamp;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    throw _Failure.stalled;
  }

  Future<Object?> _command(String command) async {
    try {
      return await channel.invokeMethod<Object>(command, id).timeout(budget);
    } on TimeoutException {
      throw _Failure.timeout;
    } catch (_) {
      throw _Failure.channel;
    }
  }

  Future<void>? _closing;
  Future<void> close() => _closing ??= _finish();

  Future<void> _finish() async {
    _closed = true;
    feed.close();
    try {
      final reply = await _command('close');
      if (reply != 'RELEASED') {
        throw switch (reply) {
          'CODEC_RELEASE' => _Failure.release,
          'CODEC_RELEASE_TIMEOUT' => _Failure.releaseTimeout,
          'CODEC_DETACHED' => _Failure.detached,
          _ => _Failure.channel,
        };
      }
    } finally {
      channel.setMethodCallHandler(null);
    }
  }
}

/// Shared by the CI widget test with a simulated channel and the native
/// Android integration target with the host's actual SurfaceProducer.
void androidTextureContract() {
  testWidgets('TV preview and full screen reuse a progressing video texture', (
    tester,
  ) async {
    final probe = _Probe();
    addTearDown(() async {
      if (!probe._closed) await probe.close();
    });
    final original = await tester.runAsync(() async {
      await probe.start();
      return probe.feed.frames.first.timeout(_Probe.deadline);
    });
    expect(original?.columns, 160);
    expect(original?.rows, 96);
    expect(original?.textureId, isNonNegative);
    var images = 0;
    for (final full in [false, true, false]) {
      await tester.pumpWidget(
        GcApp(
          tv: true,
          home: GcVideoSlot(
            key: ValueKey(full),
            surface: (_) =>
                GcVideoPicture(feed: probe.feed, onFirstImage: () => images++),
            label: 'Preview',
            onPressed: () {},
            fullScreen: full,
          ),
        ),
      );
      await tester.pump();
      expect(await tester.runAsync(probe.advance), isPositive);
    }
    expect(images, 3);
    await tester.pumpWidget(
      GcApp(tv: true, home: GcVideoPicture.placeholder('Done')),
    );
    await tester.runAsync(probe.close);
  });
}
