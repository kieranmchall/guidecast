import 'dart:async';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:flutter/widgets.dart' show AppLifecycleState, ValueKey;
import 'package:flutter_test/flutter_test.dart' hide fail;
import 'package:guidecast/android_playback.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

part 'android_fixture_player.dart';

// Use real socket behaviour only for the loopback source in the reader group.
final class _Loopback extends HttpOverrides {}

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
  late Future<Object?> Function(MethodCall) command;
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
    command = (_) async => throw StateError('unexpected command');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.arguments is List) return command(call);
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
  group('Protected Android input', () {
    late AndroidPlayback player;
    late HttpServer server;
    late Tune current;
    late Uri root;
    late void Function(HttpResponse) reply;
    late int hits;
    const deadline = Duration(seconds: 5);

    Future<Object?> pull(Object request) async {
      Object? result;
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('read', request)),
        (data) {
          if (data != null) result = channel.codec.decodeEnvelope(data);
        },
      );
      return result;
    }

    Future<void> tune([StreamFormat format = StreamFormat.transportStream]) =>
        HttpOverrides.runWithHttpOverrides(() async {
          final kind = format == StreamFormat.mp4 || format == StreamFormat.mkv
              ? MediaKind.onDemand
              : MediaKind.live;
          await player.open(kind, (tune) async {
            current = tune;
            return MediaSource(root, format, permitsHandoff: (_) => false);
          });
        }, _Loopback());

    setUp(() async {
      hits = 0;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      root = Uri.parse('http://127.0.0.1:${server.port}/private-marker');
      server.listen((request) {
        hits++;
        reply(request.response);
      });
      addTearDown(() => server.close(force: true));
      player = AndroidPlayback(
        ScriptedPlayer(),
        onLiveInterruption: () => interruptions++,
        mediaPolicy: OriginPolicy(consentedHttp: [root]),
      );
      addTearDown(player.dispose);
    });

    Future<void> terminal(List<Object?> fields) =>
        messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall('terminal', fields)),
          null,
        );

    Future<AndroidMediaReader> ready([
      StreamFormat format = StreamFormat.transportStream,
    ]) async {
      reply = (response) {
        response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        response.contentLength = 2;
        response.add([3, 4]);
        unawaited(response.close());
      };
      await tune(format);
      final reader = player.readerFor(current);
      await reader.start();
      return reader;
    }

    test(
      'grant, format and verified length are the only native startup inputs',
      () async {
        final calls = <List<Object?>>[];
        command = (call) async {
          calls.add([call.method, ...call.arguments as List]);
          return switch (call.method) {
            'status' => [
              'ACCEPTED',
              null,
              [false, true, false, true, 1300, 9000],
            ],
            'stop' => ['ACCEPTED', 'CLEAN', null],
            _ => ['ACCEPTED', null, null],
          };
        };
        for (final format in [
          StreamFormat.mp4,
          StreamFormat.mkv,
          StreamFormat.transportStream,
        ]) {
          calls.clear();
          final reader = await ready(format);
          final id = reader.grantId;
          await expectLater(reader.play(), throwsA(PlayerFailure.unavailable));
          expect(
            (await reader.startSession(deadline: deadline)).result,
            AndroidMediaResult.accepted,
          );
          await expectLater(
            reader.startSession(deadline: deadline),
            throwsA(PlayerFailure.unavailable),
          );
          await reader.pause();
          await expectLater(
            reader.seek(const Duration(microseconds: -1)),
            throwsA(PlayerFailure.unsupported),
          );
          await reader.seek(const Duration(milliseconds: 1300));
          await reader.play();
          final snapshot = (await reader.status()).status!;
          expect(snapshot.playing, isTrue);
          expect(snapshot.positionMs, 1300);
          expect((await reader.stop()).cleanup, AndroidMediaCleanup.clean);
          expect(await reader.terminal, isNull);
          await expectLater(reader.play(), throwsA(PlayerFailure.cancelled));
          final live = format == StreamFormat.transportStream;
          expect(calls, [
            ['start', id, live ? 'ts' : format.name, live ? -1 : 2],
            ['pause', id],
            ['seek', id, 1300],
            ['play', id],
            ['status', id],
            ['stop', id],
          ]);
          expect(releases, requests);
        }
        expect(hits, 3);
      },
    );

    for (final action in ['loss', 'replacement', 'sleep', 'dispose']) {
      test('pending startup is cancelled immediately on $action', () async {
        final waiting = Completer<Object?>();
        final sent = Completer<void>();
        command = (call) {
          sent.complete();
          return waiting.future;
        };
        final reader = await ready();
        final cancelled = expectLater(
          reader.startSession(deadline: deadline),
          throwsA(PlayerFailure.cancelled),
        );
        await sent.future;
        switch (action) {
          case 'loss':
            await notify('lost', reader.grantId);
          case 'replacement':
            await tune();
          case 'sleep':
            transition(AppLifecycleState.paused);
          case 'dispose':
            player.dispose();
        }
        await cancelled.timeout(const Duration(seconds: 2));
        expect(await reader.terminal, isNull);
        waiting.complete(['ACCEPTED', null, null]);
        await terminal([reader.grantId, 'TVR73', null, 'BOTH']);
        expect(releases, [reader.grantId]);
        if (action == 'replacement')
          expect(player.readerFor(current).grantId, isNot(reader.grantId));
      });
    }

    test('native terminal event is scoped, typed and delivered once', () async {
      command = (_) async => ['ACCEPTED', null, null];
      final reader = await ready();
      final id = reader.grantId;
      await reader.startSession(deadline: deadline);
      await terminal([id + 1, 'TVR73', null, 'PLAYER']);
      await terminal([id.toDouble(), null, null, 'CLEAN']);
      expect(releases, isEmpty);
      await terminal([id, 'TVR73', null, 'BOTH']);
      await terminal([id, null, null, 'CLEAN']);
      final end = (await reader.terminal)!;
      expect(end.code, 'TVR73');
      expect(end.cleanup?.playerCode, 'TVM-RELEASE');
      expect(end.cleanup?.focusCode, 'TVM-ABANDON');
      expect(releases, [id]);
      expect(await pull([id, 0, 1]), 'CLOSED');
    });

    test(
      'pending teardown times out once and isolates the replacement',
      () async {
        command = (_) async => ['PENDING', null, null];
        final reader = await ready();
        await reader.startSession(deadline: const Duration(milliseconds: 100));
        command = (_) async => ['TVM-CLOSED', null, null];
        expect((await reader.status()).result, AndroidMediaResult.pending);
        final end = await reader.terminal.timeout(const Duration(seconds: 2));
        expect(end?.code, 'TVM-ENDTIMEOUT');
        expect(end?.cleanup, isNull);
        expect(releases, [reader.grantId]);
        final replacement = await ready();
        command = (_) async => ['ACCEPTED', null, null];
        await replacement.startSession(deadline: deadline);
        await terminal([reader.grantId, 'TVR73', null, 'BOTH']);
        expect((await reader.terminal)?.code, 'TVM-ENDTIMEOUT');
        expect((await replacement.play()).result, AndroidMediaResult.accepted);
        expect(releases, [reader.grantId]);
      },
    );

    for (final action in ['lost', 'home', 'dispose']) {
      test('pending teardown cancels on $action before its deadline', () async {
        command = (_) async => ['PENDING', null, null];
        final reader = await ready();
        await reader.startSession(deadline: deadline);
        switch (action) {
          case 'lost':
            await notify('lost', reader.grantId);
          case 'home':
            transition(AppLifecycleState.paused);
          case 'dispose':
            player.dispose();
        }
        expect(
          await reader.terminal.timeout(const Duration(seconds: 2)),
          isNull,
        );
        await terminal([reader.grantId, 'TVR73', null, 'BOTH']);
        expect(releases, [reader.grantId]);
      });
    }

    test(
      'pending teardown suppresses late and new polls until cleanup arrives',
      () async {
        final late = Completer<Object?>();
        final sent = Completer<void>();
        var polls = 0;
        command = (call) async {
          if (call.method == 'start') return ['ACCEPTED', null, null];
          polls++;
          if (polls == 1) {
            sent.complete();
            return late.future;
          }
          if (polls == 2) return ['PENDING', null, null];
          return ['TVM-CLOSED', null, null];
        };
        final reader = await ready();
        await reader.startSession(deadline: deadline);
        final first = reader.status();
        await sent.future;
        expect((await reader.status()).result, AndroidMediaResult.pending);
        expect(
          (await first.timeout(const Duration(seconds: 2))).result,
          AndroidMediaResult.pending,
        );
        late.complete(['TVM-CLOSED', null, null]);
        await Future<void>.delayed(Duration.zero);
        expect((await reader.status()).result, AndroidMediaResult.pending);
        expect((await reader.play()).result, AndroidMediaResult.pending);
        expect(polls, 2);
        expect(releases, isEmpty);
        await terminal([reader.grantId, 'TVR73', null, 'BOTH']);
        final result = await reader.terminal;
        expect(result?.code, 'TVR73');
        expect(result?.cleanup, AndroidMediaCleanup.both);
        expect(releases, requests);
      },
    );

    test('pending teardown closes blocked and queued reads without reporting transport failure', () async {
      reply = (response) {
        response.bufferOutput = false;
        response.add([3]);
        unawaited(response.flush());
      };
      command = (call) async => [
        call.method == 'start' ? 'ACCEPTED' : 'PENDING',
        null,
        null,
      ];
      await tune();
      final reader = player.readerFor(current);
      final id = reader.grantId;
      await reader.start();
      await reader.startSession(deadline: deadline);
      expect(await pull([id, 0, 1]), [3]);
      final blocked = pull([id, 1, 1]);
      expect(await pull([id, 1, 1]), 'BUSY');
      expect((await reader.status()).result, AndroidMediaResult.pending);
      expect(await blocked.timeout(const Duration(seconds: 2)), 'CLOSED');
      expect(await pull([id, 1, 1]), 'CLOSED');
      expect(reader.failure, isNull);
      expect(releases, isEmpty);
      await terminal([id, null, null, 'CLEAN']);
      expect((await reader.terminal)?.cleanup, AndroidMediaCleanup.clean);
      expect(releases, requests);
      expect(hits, 1);
    });

    test(
      'texture failures retain stage and independent cleanup outcomes',
      () async {
        for (final stage in ['TVP', 'TVR']) {
          for (final suffix in ['74', '75', '76', '77', '78', '79']) {
            command = (_) async => ['ACCEPTED', null, null];
            final reader = await ready();
            await reader.startSession(deadline: deadline);
            await terminal([reader.grantId, stage + suffix, null, 'ALL']);
            final failure = (await reader.terminal)!;
            expect(failure.code, stage + suffix);
            expect(failure.cleanup?.textureCode, 'TVM-TEXTURE-RELEASE');
            expect(failure.cleanup?.playerCode, 'TVM-RELEASE');
            expect(failure.cleanup?.focusCode, 'TVM-ABANDON');
          }
        }
        command = (_) async => ['TVM-TEXTURE', 'TEXTURE', null];
        final reader = await ready();
        final reply = await reader.startSession(deadline: deadline);
        expect(reply.result, AndroidMediaResult.configure);
        expect(reply.cleanup?.textureCode, 'TVM-TEXTURE-RELEASE');
        expect(reply.cleanup?.playerCode, isNull);
        expect(reply.cleanup?.focusCode, isNull);
        expect(releases, requests);
      },
    );

    test('allocation and surface lookup failures are distinct', () async {
      for (final entry in {
        'TVM-ALLOCATE': AndroidMediaResult.allocation,
        'TVM-TARGET': AndroidMediaResult.target,
      }.entries) {
        command = (_) async => [entry.key, 'CLEAN', null];
        final reader = await ready();
        final reply = await reader.startSession(deadline: deadline);
        expect(reply.result, entry.value);
        expect(reply.result.fatal, isTrue);
        expect(releases, requests);
      }
    });

    test(
      'blocked grants retain all cleanup causes only on the affected tune',
      () async {
        final attempts = <Tune, AndroidMediaCleanup>{};
        for (final entry in {
          'PLAYER': AndroidMediaCleanup.player,
          'PLATFORM': AndroidMediaCleanup.platform,
          'BOTH': AndroidMediaCleanup.both,
          'TEXTURE': AndroidMediaCleanup.texture,
          'PLAYER_TEXTURE': AndroidMediaCleanup.playerTexture,
          'PLATFORM_TEXTURE': AndroidMediaCleanup.platformTexture,
          'ALL': AndroidMediaCleanup.all,
        }.entries) {
          grant = () async => ['CLEANUP_FAILED', entry.key];
          await expectLater(tune(), throwsA(PlayerFailure.focusCleanupFailed));
          attempts[current] = entry.value;
          expect(player.blockedCleanup(current), entry.value);
          expect(
            () => player.readerFor(current),
            throwsA(PlayerFailure.cancelled),
          );
          expect(
            entry.value.textureCode,
            entry.key.contains('TEXTURE') || entry.key == 'ALL'
                ? 'TVM-TEXTURE-RELEASE'
                : null,
          );
          expect(
            entry.value.playerCode,
            entry.key.contains('PLAYER') || ['ALL', 'BOTH'].contains(entry.key)
                ? 'TVM-RELEASE'
                : null,
          );
          expect(
            entry.value.focusCode,
            entry.key.contains('PLATFORM') ||
                    ['ALL', 'BOTH'].contains(entry.key)
                ? 'TVM-ABANDON'
                : null,
          );
        }
        for (final value in ['CLEAN', 'private-marker', null]) {
          grant = () async => ['CLEANUP_FAILED', value];
          await expectLater(tune(), throwsA(PlayerFailure.focusReply));
          expect(player.blockedCleanup(current), isNull);
        }
        grant = () async => 'GRANTED';
        await tune();
        expect(player.blockedCleanup(current), isNull);
        for (final entry in attempts.entries) {
          expect(player.blockedCleanup(entry.key), entry.value);
        }
        expect(hits, 0);
        expect(interruptions, 0);
      },
    );

    test('unknown duration is a valid live status', () async {
      command = (call) async => [
        'ACCEPTED',
        null,
        call.method == 'status' ? [false, true, false, false, 500, null] : null,
      ];
      final reader = await ready();
      await reader.startSession(deadline: deadline);
      final snapshot = (await reader.status()).status!;
      expect(snapshot.durationMs, isNull);
      expect(snapshot.positionMs, 500);
      expect(snapshot.playing, isTrue);
      expect(snapshot.seekable, isFalse);
      expect(releases, isEmpty);
    });

    test('pending teardown preserves the subsequent terminal cause', () async {
      command = (_) async => ['PENDING', null, null];
      final reader = await ready();
      expect(
        (await reader.startSession(deadline: deadline)).result,
        AndroidMediaResult.pending,
      );
      expect((await reader.status()).result, AndroidMediaResult.pending);
      expect(releases, isEmpty);
      await terminal([reader.grantId, 'TVP73', null, 'PLAYER']);
      expect((await reader.terminal)?.code, 'TVP73');
      expect(releases, requests);
    });

    test(
      'a wrong-stage response cannot be mistaken for a command result',
      () async {
        command = (_) async => ['TVM-SEEK', 'CLEAN', null];
        final reader = await ready();
        expect(
          (await reader.startSession(deadline: deadline)).result,
          AndroidMediaResult.malformed,
        );
        expect(releases, requests);
      },
    );

    test(
      'synchronous native failures retain cleanup and stop subsequent reads',
      () async {
        command = (_) async => ['TVM-TARGET', 'BOTH', null];
        final reader = await ready();
        final failure = await reader.startSession(deadline: deadline);
        expect(failure.result, AndroidMediaResult.target);
        expect(failure.cleanup?.playerCode, 'TVM-RELEASE');
        expect(failure.cleanup?.focusCode, 'TVM-ABANDON');
        expect(await reader.terminal, isNull);
        expect(await pull([reader.grantId, 0, 1]), 'CLOSED');
        expect(releases, requests);
      },
    );

    test('a malformed playback snapshot ends the affected grant', () async {
      command = (call) async => [
        'ACCEPTED',
        null,
        call.method == 'status' ? [false, true, true, false, 0, -1] : null,
      ];
      final reader = await ready();
      await reader.startSession(deadline: deadline);
      expect((await reader.status()).result, AndroidMediaResult.malformed);
      expect(releases, requests);
    });

    test('natural completion is distinct from cancellation', () async {
      command = (_) async => ['ACCEPTED', null, null];
      final reader = await ready();
      await reader.startSession(deadline: deadline);
      await terminal([reader.grantId, null, null, 'CLEAN']);
      final end = (await reader.terminal)!;
      expect(end.code, isNull);
      expect(end.cleanup, AndroidMediaCleanup.clean);
      expect(releases, requests);
    });

    test('malformed terminal payload cannot inject a diagnostic', () async {
      command = (_) async => ['ACCEPTED', null, null];
      final reader = await ready();
      await reader.startSession(deadline: deadline);
      await terminal([reader.grantId, 'TVP18', 'private-marker', 'CLEAN']);
      final end = (await reader.terminal)!;
      expect(end.code, 'TVM-TERMINAL');
      expect(end.refusal, isNull);
      expect(releases, requests);
    });

    for (final failure in ['TVM-COMMAND', 'TVM-RESPONSE', 'TVM-DEADLINE']) {
      test('native command fails closed with $failure', () async {
        final waiting = Completer<Object?>();
        command = (call) async {
          if (failure == 'TVM-COMMAND') throw StateError('private-marker');
          if (failure == 'TVM-DEADLINE') return waiting.future;
          return ['private-marker', null, null];
        };
        final reader = await ready();
        final reply = await reader.startSession(deadline: deadline);
        expect(reply.result.code, failure);
        expect(releases, requests);
        expect(await reader.terminal, isNull);
        waiting.complete(['ACCEPTED', null, null]);
      });
    }

    test('focus refusal and a pending grant cannot open media', () async {
      final waiting = Completer<String>();
      grant = () => waiting.future;
      final denied = expectLater(tune(), throwsA(PlayerFailure.focusDenied));
      await Future<void>.delayed(Duration.zero);
      expect(() => player.readerFor(current), throwsA(PlayerFailure.cancelled));
      expect(await pull([requests.single, 0, 1]), 'CLOSED');
      waiting.complete('DENIED');
      await denied;
      expect(hits, 0);
    });

    test('the current grant reads only bounded bytes and EOF', () async {
      reply = (response) {
        response.add([3, 4]);
        unawaited(response.close());
      };
      await tune();
      final reader = player.readerFor(current);
      final id = reader.grantId;
      expect(id, requests.single);
      expect(await pull([id, 0, 1]), 'BUSY');
      expect(await reader.start(), -1);
      expect(await pull([id, 'private-marker', 1]), 'INPUT');
      expect(await pull([id + 1, 0, 1]), 'CLOSED');
      expect(await pull([id, 0, 1]), [3]);
      expect(await pull([id, 1, 65536]), [4]);
      expect(await pull([id, 2, 1]), 'EOF');
      expect(reader.failure, isNull);
      expect(hits, 1);
    });

    for (final change in ['loss', 'replacement', 'sleep']) {
      test('blocked pull discards late delivery on $change', () async {
        reply = (response) {
          response.bufferOutput = false;
          response.add([7]);
          unawaited(response.flush());
        };
        await tune();
        final previous = current;
        final reader = player.readerFor(previous);
        final id = reader.grantId;
        await reader.start();
        expect(await pull([id, 0, 1]), [7]);
        final blocked = pull([id, 1, 1]);
        expect(await pull([id, 1, 1]), 'BUSY');
        switch (change) {
          case 'loss':
            await notify('lost', id);
          case 'replacement':
            await tune();
            expect(await pull([id, 1, 1]), 'CLOSED');
            expect(player.readerFor(current).grantId, isNot(id));
          case 'sleep':
            transition(AppLifecycleState.paused);
        }
        expect(await blocked.timeout(const Duration(seconds: 2)), 'CLOSED');
        await expectLater(reader.start(), throwsA(PlayerFailure.cancelled));
        expect(
          () => player.readerFor(previous),
          throwsA(PlayerFailure.cancelled),
        );
        expect(reader.failure, isNull);
        expect(hits, 1);
      });
    }

    test(
      'segment refusal returns only PULL and retains its precise cause',
      () async {
        reply = (response) {
          if (hits == 1) {
            response.write(
              '#EXTM3U\n#EXTINF:1,private-marker\npart.ts\n#EXT-X-ENDLIST\n',
            );
          } else {
            response.statusCode = HttpStatus.tooManyRequests;
          }
          unawaited(response.close());
        };
        command = (call) async {
          expect(call.arguments, [requests.single, 'ts', -1]);
          return ['ACCEPTED', null, null];
        };
        await tune(StreamFormat.hls);
        final reader = player.readerFor(current);
        await reader.start();
        await reader.startSession(deadline: deadline);
        expect(await pull([reader.grantId, 0, 1]), 'PULL');
        await terminal([reader.grantId, 'TVP20', 'TVM-PULL', 'CLEAN']);
        expect((await reader.terminal)?.refusal, 'TVM-PULL');
        expect(reader.failure?.failure, PlayerFailure.providerLimit);
        expect(reader.failure?.inputProblem, (
          operation: InputOperation.segment,
          stage: InputStage.response,
          cause: InputCause.rateLimit,
        ));
        expect(await pull([reader.grantId, 0, 1]), 'CLOSED');
        expect(hits, 2);
      },
    );

    test('typed transport failure stays in Dart after a refusal', () async {
      reply = (response) {
        response.statusCode = HttpStatus.found;
        unawaited(response.close());
      };
      await tune();
      final reader = player.readerFor(current);
      await expectLater(reader.start(), throwsA(PlayerFailure.redirectBlocked));
      expect(reader.failure?.inputProblem, (
        operation: InputOperation.open,
        stage: InputStage.response,
        cause: InputCause.missingRedirect,
      ));
      expect(await pull([reader.grantId, 0, 1]), 'CLOSED');
      expect(hits, 1);
    });
  });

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
      Timer? frames;
      addTearDown(() => frames?.cancel());
      messenger.setMockMethodCallHandler(_Probe.channel, (call) async {
        commands.add(call.method);
        if (call.method == 'close') {
          frames?.cancel();
          return 'RELEASED';
        }
        if (call.method == 'start') {
          await videoEvent('SUBMITTED', [call.arguments, 0, 160, 96]);
          frames = Timer.periodic(const Duration(milliseconds: 20), (timer) {
            if (timer.tick == 25) {
              timer.cancel();
              unawaited(videoEvent('AUDIO_DECODED', [call.arguments, 96000]));
              unawaited(videoEvent('ENDED', call.arguments as int));
              return;
            }
            unawaited(
              videoEvent('RENDERED', [call.arguments, timer.tick * 500000]),
            );
          });
        }
        return true;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(_Probe.channel, null),
      );
    });

    androidTextureContract();

    group('Fixture player', () {
      late _FixturePlayer fixture;
      late AndroidPlayback player;
      late int id;
      late Future<String> Function() close;
      final events = <PlayerEvent>[];
      Future<void> render(int stamp) => videoEvent('RENDERED', [id, stamp]);
      Future<void> submit() => videoEvent('SUBMITTED', [id, 0, 160, 96]);
      setUp(() {
        close = () async => 'RELEASED';
        events.clear();
        fixture = _FixturePlayer();
        player = AndroidPlayback(
          fixture,
          onLiveInterruption: () => interruptions++,
        );
        addTearDown(player.dispose);
        final subscription = player.events.listen(events.add);
        addTearDown(subscription.cancel);
        messenger.setMockMethodCallHandler(_Probe.channel, (call) async {
          commands.add(call.method);
          if (call.method == 'close') return close();
          id = call.arguments as int;
          await submit();
          return true;
        });
      });

      for (final error in {
        'EXTRACT_OPEN': PlayerFailure.source,
        'EXTRACT_TRACK': PlayerFailure.unsupported,
        'AUDIO_UNAVAILABLE': PlayerFailure.unsupported,
        'EXTRACT_SAMPLE': PlayerFailure.decode,
        'EXTRACT_RELEASE': PlayerFailure.videoOutput,
      }.entries) {
        testWidgets(
          '${error.key} fails before a picture and relinquishes focus',
          (tester) async {
            messenger.setMockMethodCallHandler(_Probe.channel, (call) async {
              commands.add(call.method);
              if (call.method == 'close') {
                return error.key == 'EXTRACT_RELEASE' ? error.key : 'RELEASED';
              }
              await videoEvent(error.key, call.arguments as int);
              return true;
            });
            await expectLater(
              player.open(MediaKind.onDemand, _movie),
              throwsA(error.value),
            );
            await tester.pump();
            expect(
              events.whereType<PlaybackFailed>().single.failure,
              error.value,
            );
            expect(events.whereType<PositionChanged>(), isEmpty);
            expect(
              await fixture.released,
              error.key == 'EXTRACT_RELEASE' ? _Failure.extractRelease : null,
            );
            expect(commands, ['start', 'close']);
            expect(releases, requests);
          },
        );
      }

      for (final fault in [
        'missing',
        'short',
        'stale',
        'duplicate',
        'cleared',
        'rebound',
      ]) {
        testWidgets('natural end rejects $fault audio evidence', (
          tester,
        ) async {
          final opening = player.open(MediaKind.onDemand, _movie);
          await tester.pump();
          await render(100000);
          await render(600000);
          await opening;
          if (fault != 'missing') {
            await videoEvent('AUDIO_DECODED', [
              fault == 'stale' ? id - 1 : id,
              fault == 'short' ? 95999 : 96000,
            ]);
          }
          if (fault == 'duplicate')
            await videoEvent('AUDIO_DECODED', [id, 96000]);
          if (fault == 'cleared' || fault == 'rebound') {
            await videoEvent('CLEARED', id);
            if (fault == 'rebound') await submit();
          }
          await videoEvent('ENDED', id);
          await tester.pump();
          expect(fixture.failure, _Failure.audioEvidence);
          expect(
            events.whereType<PlaybackFailed>().single.failure,
            PlayerFailure.decode,
          );
          expect(
            events.whereType<PhaseChanged>().map((e) => e.phase),
            isNot(contains(PlaybackPhase.ended)),
          );
          expect(releases, requests);
        });
      }

      testWidgets('submission, one picture and stale renders cannot open', (
        tester,
      ) async {
        final rejected = expectLater(
          player.open(MediaKind.live, _live),
          throwsA(PlayerFailure.videoOutput),
        );
        await tester.pump();
        await render(100000);
        await render(200000);
        await videoEvent('RENDERED', [id - 1, 600000]);
        await tester.pump(_Probe.deadline);
        await rejected;
        expect(fixture.failure, _Failure.stalled);
        expect(events.whereType<PositionChanged>(), isEmpty);
        expect(commands, ['start', 'close']);
        expect(releases, requests);
      });

      testWidgets('a reclaimed surface must show new progress before playing', (
        tester,
      ) async {
        final opening = player.open(MediaKind.onDemand, _movie);
        await tester.pump();
        await render(100000);
        await render(600000);
        final generation = await opening;
        await videoEvent('CLEARED', id);
        await render(1200000);
        await submit();
        await render(100000);
        await tester.pump();
        expect(
          events.whereType<PhaseChanged>().last.phase,
          PlaybackPhase.buffering,
        );
        await render(600000);
        await videoEvent('AUDIO_DECODED', [id, 96000]);
        await videoEvent('ENDED', id);
        await tester.pump();
        expect(events.map((event) => event.generation).toSet(), {generation});
        expect(events.whereType<PhaseChanged>().map((event) => event.phase), [
          PlaybackPhase.opening,
          PlaybackPhase.playing,
          PlaybackPhase.buffering,
          PlaybackPhase.playing,
          PlaybackPhase.ended,
        ]);
        expect(
          events.whereType<PositionChanged>().map(
            (e) => e.position.inMilliseconds,
          ),
          [600, 1200],
        );
        expect(
          events.whereType<VideoChanged>().single.video.codec,
          VideoEncoding.vp8,
        );
        expect(commands, ['start', 'close']);
        expect(releases, requests);
      });

      testWidgets('focus denial never allocates a decoder', (tester) async {
        grant = () async => 'DENIED';
        await expectLater(
          player.open(MediaKind.live, _live),
          throwsA(PlayerFailure.focusDenied),
        );
        await tester.pump();
        expect(commands, isEmpty);
        expect(releases, requests);
      });

      testWidgets(
        'Home cancels opening and focus loss stops an explicit retune',
        (tester) async {
          final cancelled = expectLater(
            player.open(MediaKind.live, _live),
            throwsA(PlayerFailure.cancelled),
          );
          await tester.pump();
          transition(AppLifecycleState.hidden);
          await cancelled;
          transition(AppLifecycleState.resumed);
          await tester.pump();
          expect(commands, ['start', 'close']);
          final opening = player.open(MediaKind.live, _live);
          await tester.pump();
          await render(100000);
          await render(600000);
          await opening;
          await notify('lost', requests.last);
          await render(1100000);
          await tester.pump(_Probe.deadline);
          expect(events.whereType<PositionChanged>(), hasLength(1));
          expect(events.whereType<PlaybackFailed>(), isEmpty);
          expect(interruptions, 1);
          expect(commands, ['start', 'close', 'start', 'close']);
          expect(releases, requests);
        },
      );

      for (final error in {
        'AUDIO_OPEN': _Failure.audioOpen,
        'AUDIO_INPUT': _Failure.audioInput,
        'AUDIO_INPUT_TIMEOUT': _Failure.audioInputTimeout,
        'AUDIO_OUTPUT': _Failure.audioOutput,
        'AUDIO_TIME': _Failure.audioTime,
        'AUDIO_FORMAT': _Failure.audioFormat,
        'AUDIO_PCM': _Failure.audioPcm,
        'AUDIO_END_INPUT': _Failure.audioEndInput,
        'AUDIO_END_OUTPUT': _Failure.audioEndOutput,
        'AUDIO_DRAIN_TIMEOUT': _Failure.audioDrainTimeout,
        'CODEC_OUTPUT': _Failure.output,
        'CODEC_INPUT_TIMEOUT': _Failure.inputTimeout,
        'CODEC_END_INPUT': _Failure.endInput,
        'CODEC_END_OUTPUT': _Failure.endOutput,
        'CODEC_DRAIN_TIMEOUT': _Failure.drainTimeout,
      }.entries) {
        testWidgets(
          '${error.key} after opening fails the tune and releases focus',
          (tester) async {
            final opening = player.open(MediaKind.onDemand, _movie);
            await tester.pump();
            await render(100000);
            await render(600000);
            await opening;
            await videoEvent(error.key, id);
            await videoEvent('ENDED', id);
            await tester.pump(_Probe.deadline);
            expect(
              events.whereType<PhaseChanged>().map((e) => e.phase),
              isNot(contains(PlaybackPhase.ended)),
            );
            expect(
              events.whereType<PlaybackFailed>().single.failure,
              PlayerFailure.decode,
            );
            expect(fixture.failure, error.value);
            expect(commands, ['start', 'close']);
            expect(releases, requests);
          },
        );
      }
      for (final error in {
        'AUDIO_RELEASE': _Failure.audioRelease,
        'CODEC_RELEASE': _Failure.release,
        'EXTRACT_RELEASE': _Failure.extractRelease,
      }.entries) {
        testWidgets(
          '${error.key} from a retired binding stops the entire tune',
          (tester) async {
            close = () async => error.key;
            final opening = player.open(MediaKind.onDemand, _movie);
            await tester.pump();
            await render(100000);
            await render(600000);
            await opening;
            await videoEvent('CLEARED', id);
            await videoEvent(error.key, id);
            await submit();
            await render(12000000);
            await videoEvent('ENDED', id);
            await tester.pump();
            expect(
              events.whereType<PlaybackFailed>().single.failure,
              PlayerFailure.videoOutput,
            );
            expect(events.whereType<PositionChanged>(), hasLength(1));
            expect(
              events.whereType<PhaseChanged>().map((e) => e.phase),
              isNot(contains(PlaybackPhase.ended)),
            );
            expect(fixture.failure, error.value);
            expect(await fixture.released, error.value);
            expect(commands, ['start', 'close']);
            expect(releases, requests);
          },
        );
      }

      for (final result in ['RELEASED', 'CODEC_RELEASE']) {
        testWidgets('replacement waits for native close with $result', (
          tester,
        ) async {
          final barrier = Completer<String>();
          close = () => barrier.future;
          final cancelled = expectLater(
            player.open(MediaKind.live, _live),
            throwsA(PlayerFailure.cancelled),
          );
          await tester.pump();
          final old = id;
          final next = player.open(MediaKind.live, _live);
          await cancelled;
          await tester.pump();
          expect(commands, ['start', 'close']);
          barrier.complete(result);
          if (result == 'RELEASED') {
            await tester.pump();
            await videoEvent('CODEC_OUTPUT', old);
            await render(100000);
            await render(600000);
            await next;
            player.stop();
            expect(commands, ['start', 'close', 'start', 'close']);
          } else {
            await expectLater(next, throwsA(PlayerFailure.videoOutput));
            expect(fixture.failure, _Failure.release);
            expect(commands, ['start', 'close']);
          }
          await tester.pump();
          expect(releases, requests);
        });
      }
    });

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
      'EXTRACT_OPEN': _Failure.extractOpen,
      'EXTRACT_TRACK': _Failure.extractTrack,
      'EXTRACT_SAMPLE': _Failure.extractSample,
      'EXTRACT_RELEASE': _Failure.extractRelease,
      'AUDIO_UNAVAILABLE': _Failure.audioUnavailable,
      'AUDIO_OPEN': _Failure.audioOpen,
      'AUDIO_INPUT': _Failure.audioInput,
      'AUDIO_INPUT_TIMEOUT': _Failure.audioInputTimeout,
      'AUDIO_OUTPUT': _Failure.audioOutput,
      'AUDIO_TIME': _Failure.audioTime,
      'AUDIO_FORMAT': _Failure.audioFormat,
      'AUDIO_PCM': _Failure.audioPcm,
      'AUDIO_END_INPUT': _Failure.audioEndInput,
      'AUDIO_END_OUTPUT': _Failure.audioEndOutput,
      'AUDIO_DRAIN_TIMEOUT': _Failure.audioDrainTimeout,
      'AUDIO_RELEASE': _Failure.audioRelease,
      'CODEC_UNAVAILABLE': _Failure.noCodec,
      'CODEC_OPEN': _Failure.configure,
      'CODEC_INPUT': _Failure.input,
      'CODEC_INPUT_TIMEOUT': _Failure.inputTimeout,
      'CODEC_END_INPUT': _Failure.endInput,
      'CODEC_END_OUTPUT': _Failure.endOutput,
      'CODEC_DRAIN_TIMEOUT': _Failure.drainTimeout,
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
      'AUDIO_RELEASE': _Failure.audioRelease,
      'EXTRACT_RELEASE': _Failure.extractRelease,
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
      PlayerFailure.focusCleanupPending: () async => 'CLEANUP_PENDING',
      PlayerFailure.focusCleanupFailed: () async => 'CLEANUP_FAILED',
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
        'FOCUS-CLOSING': () async => 'CLEANUP_PENDING',
        'FOCUS-RELEASE': () async => 'CLEANUP_FAILED',
        'TVM-RELEASE': () async => ['CLEANUP_FAILED', 'PLAYER'],
        'TVM-ABANDON': () async => ['CLEANUP_FAILED', 'PLATFORM'],
        'TVM-PLAYER-FOCUS': () async => ['CLEANUP_FAILED', 'BOTH'],
        'TVM-TEXTURE-RELEASE': () async => ['CLEANUP_FAILED', 'TEXTURE'],
        'TVM-PLAYER-TEXTURE': () async => ['CLEANUP_FAILED', 'PLAYER_TEXTURE'],
        'TVM-TEXTURE-FOCUS': () async => ['CLEANUP_FAILED', 'PLATFORM_TEXTURE'],
        'TVM-ALL-RELEASE': () async => ['CLEANUP_FAILED', 'ALL'],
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
      command = (_) async => throw StateError('unexpected command');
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
    command = (_) async => throw StateError('unexpected command');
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
  extractOpen,
  extractTrack,
  extractSample,
  extractRelease,
  audioUnavailable,
  audioOpen,
  audioInput,
  audioInputTimeout,
  audioOutput,
  audioTime,
  audioFormat,
  audioPcm,
  audioEvidence,
  audioEndInput,
  audioEndOutput,
  audioDrainTimeout,
  audioRelease,
  noCodec,
  configure,
  input,
  inputTimeout,
  endInput,
  endOutput,
  drainTimeout,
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
  _Probe({
    this.budget = deadline,
    this.output,
    this.onRendered,
    this.onCleared,
    this.onFailure,
    this.onEnd,
  });
  final AndroidVideoFeed? output;
  final void Function(int)? onRendered;
  final void Function()? onCleared, onEnd;
  final void Function(_Failure)? onFailure;

  final Duration budget;
  static int _sequence = 0;
  final id = ++_sequence;
  late final feed = output ?? AndroidVideoFeed();
  final _ready = Completer<_Failure?>();
  bool _closed = false;
  bool _submitted = false;
  int? _decodedSamples;

  Future<void> start() async {
    channel.setMethodCallHandler((call) async {
      if (_closed) return;
      final data = call.arguments;
      if ((call.method, data) case (
        'SUBMITTED',
        [int owner, int texture, int width, int height],
      )) {
        if (owner != id) return;
        _submitted = true;
        _decodedSamples = null;
        feed.submitted(textureId: texture, columns: width, rows: height);
        if (!_ready.isCompleted) _ready.complete(null);
      } else if ((call.method, data) case (
        'RENDERED',
        [int owner, int stamp],
      )) {
        if (owner == id && _submitted) onRendered?.call(stamp);
      } else if ((call.method, data) case (
        'AUDIO_DECODED',
        [int owner, int samples],
      )) {
        if (_submitted && owner == id) {
          _decodedSamples = _decodedSamples == null ? samples : -1;
        }
      } else if (data == id) {
        final complete = _submitted && _decodedSamples == 96000;
        _decodedSamples = null;
        _submitted = false;
        feed.clear();
        if (call.method == 'CLEARED') return onCleared?.call();
        if (call.method == 'ENDED' && complete) {
          return onEnd?.call();
        }
        final failure = switch (call.method) {
          'ENDED' => _Failure.audioEvidence,
          'ALLOCATION_FAILED' => _Failure.allocation,
          'SURFACE_INVALID' => _Failure.invalid,
          'BIND_FAILED' => _Failure.bind,
          'UNBIND_FAILED' => _Failure.unbind,
          'EXTRACT_OPEN' => _Failure.extractOpen,
          'EXTRACT_TRACK' => _Failure.extractTrack,
          'EXTRACT_SAMPLE' => _Failure.extractSample,
          'EXTRACT_RELEASE' => _Failure.extractRelease,
          'AUDIO_UNAVAILABLE' => _Failure.audioUnavailable,
          'AUDIO_OPEN' => _Failure.audioOpen,
          'AUDIO_INPUT' => _Failure.audioInput,
          'AUDIO_INPUT_TIMEOUT' => _Failure.audioInputTimeout,
          'AUDIO_OUTPUT' => _Failure.audioOutput,
          'AUDIO_TIME' => _Failure.audioTime,
          'AUDIO_FORMAT' => _Failure.audioFormat,
          'AUDIO_PCM' => _Failure.audioPcm,
          'AUDIO_END_INPUT' => _Failure.audioEndInput,
          'AUDIO_END_OUTPUT' => _Failure.audioEndOutput,
          'AUDIO_DRAIN_TIMEOUT' => _Failure.audioDrainTimeout,
          'AUDIO_RELEASE' => _Failure.audioRelease,
          'CODEC_UNAVAILABLE' => _Failure.noCodec,
          'CODEC_OPEN' => _Failure.configure,
          'CODEC_INPUT' => _Failure.input,
          'CODEC_INPUT_TIMEOUT' => _Failure.inputTimeout,
          'CODEC_END_INPUT' => _Failure.endInput,
          'CODEC_END_OUTPUT' => _Failure.endOutput,
          'CODEC_DRAIN_TIMEOUT' => _Failure.drainTimeout,
          'CODEC_OUTPUT' => _Failure.output,
          'CODEC_RELEASE' => _Failure.release,
          _ => _Failure.unknown,
        };
        onFailure?.call(failure);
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
    if (!_ready.isCompleted) _ready.complete(_Failure.detached);
    if (output == null) {
      feed.close();
    } else {
      feed.clear();
    }
    try {
      final reply = await _command('close');
      if (reply != 'RELEASED') {
        throw switch (reply) {
          'CODEC_RELEASE' => _Failure.release,
          'AUDIO_RELEASE' => _Failure.audioRelease,
          'EXTRACT_RELEASE' => _Failure.extractRelease,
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
  Future<void> exercise(WidgetTester tester, {required bool naturalEnd}) async {
    final fixture = _FixturePlayer();
    final player = AndroidPlayback(fixture, onLiveInterruption: () {});
    addTearDown(player.dispose);
    var images = 0;
    final events = <PlayerEvent>[];
    final subscription = player.events.listen(events.add);
    addTearDown(subscription.cancel);
    final textures = <(int?, int?, int?)?>[];
    final frames = fixture.feed.frames.listen((frame) {
      textures.add(
        frame == null ? null : (frame.textureId, frame.columns, frame.rows),
      );
    });
    addTearDown(frames.cancel);
    int? generation;
    PlayerFailure? openingFailure;
    for (final full in [false, true, false]) {
      await tester.pumpWidget(
        GcApp(
          tv: true,
          home: GcVideoSlot(
            key: ValueKey(full),
            surface: (_) => GcVideoPicture(
              feed: fixture.feed,
              onFirstImage: () => images++,
            ),
            label: 'Preview',
            onPressed: () {},
            fullScreen: full,
          ),
        ),
      );
      if (generation == null) {
        unawaited(
          player
              .open(MediaKind.onDemand, _movie)
              .then<void>(
                (id) => generation = id,
                onError: (Object error) {
                  openingFailure = error is PlayerFailure
                      ? error
                      : PlayerFailure.videoOutput;
                },
              ),
        );
      }
      var cursor = events.length;
      // Pump while waiting so the texture can be consumed on the native
      // target. The widget test uses the same deadline on its fake clock.
      final pictures = <bool>{};
      for (var tick = 0; tick < 120 && pictures.length < 2; tick++) {
        await tester.pump(const Duration(milliseconds: 50));
        expect(openingFailure, isNull, reason: fixture.failure?.name);
        while (cursor < events.length) {
          final event = events[cursor++];
          expect(
            event,
            isNot(isA<PlaybackFailed>()),
            reason: fixture.failure?.name,
          );
          if (event case PositionChanged(:final position)) {
            pictures.add(_picture(position.inMicroseconds));
          }
        }
      }
      expect(pictures.length, 2, reason: fixture.failure?.name);
      expect(generation, isNotNull);
      expect(events.map((event) => event.generation).toSet(), {generation});
      expect(textures.single?.$1, isNonNegative);
      expect(textures.single?.$2, 160);
      expect(textures.single?.$3, 96);
    }
    expect(images, 3);
    if (naturalEnd) {
      for (var tick = 0; tick < 400; tick++) {
        if (events.whereType<PhaseChanged>().last.phase ==
            PlaybackPhase.ended) {
          break;
        }
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          events.whereType<PlaybackFailed>(),
          isEmpty,
          reason: fixture.failure?.name,
        );
      }
      expect(
        events.whereType<PositionChanged>().last.position,
        const Duration(seconds: 12),
      );
      expect(events.whereType<PhaseChanged>().last.phase, PlaybackPhase.ended);
    }
    await tester.pumpWidget(
      GcApp(tv: true, home: GcVideoPicture.placeholder('Done')),
    );
    if (!naturalEnd) player.stop();
    await tester.pump();
    expect(await fixture.released, isNull);
    expect(textures.last, isNull);
    expect(events.whereType<PhaseChanged>().map((event) => event.phase), [
      PlaybackPhase.opening,
      PlaybackPhase.playing,
      naturalEnd ? PlaybackPhase.ended : PlaybackPhase.stopped,
    ]);
  }

  testWidgets(
    'TV preview and full screen reuse one progressing tune',
    (tester) => exercise(tester, naturalEnd: false),
  );
  testWidgets(
    'TV player renders the final picture before natural completion',
    (tester) => exercise(tester, naturalEnd: true),
  );
}
