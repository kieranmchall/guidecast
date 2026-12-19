import 'dart:async';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'media_fixture.dart';

void main() {
  late Directory directory;
  late HttpServer server;
  late Uri base;
  late OriginPolicy policy;
  late CredentialVault vault;
  late MemoryDatabase db;
  late List<String> requests;
  String? redirect;
  late int? rejection;
  late bool backoff;
  late int? firstSegmentError;
  late String? playlistOverride;
  String? directBody;
  const unknownFeature =
      '#EXTM3U\n#EXTINF:6,\n/stream.ts\n#EXT-X-MARKER:private\n';
  const timed =
      '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\n'
      '#EXT-X-PROGRAM-DATE-TIME:2026-12-17T19:40:00.000+0000\n'
      '# private comment\n/stream.ts\n#EXT-X-ENDLIST\n';

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('guidecast-live-');
    addTearDown(() => directory.delete(recursive: true));
    final fixture = await Process.run('ffmpeg', [
      '-loglevel',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=384x216:rate=25:duration=6',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:duration=6',
      '-c:v',
      'mpeg2video',
      '-c:a',
      'mp2',
      '-f',
      'mpegts',
      'stream.ts',
    ], workingDirectory: directory.path);
    expect(fixture.exitCode, 0);
  });

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    base = Uri.http('127.0.0.1:${server.port}', '');
    policy = OriginPolicy(consentedHttp: [base]);
    db = MemoryDatabase();
    addTearDown(db.close);
    db.beginSection(LibraryKind.live)
      ..stage([
        for (final id in ['1', '2', '3', '7', '8'])
          ListingRow(id, 'Channel $id'),
      ])
      ..commit();
    vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials(base.toString(), 'test', 'synthetic'),
    );
    requests = [];
    redirect = null;
    rejection = null;
    backoff = false;
    firstSegmentError = null;
    playlistOverride = null;
    directBody = null;
    server.listen((request) async {
      final response = request.response;
      try {
        final path = request.uri.path;
        requests.add(path);
        if (redirect != null) {
          response.statusCode = 302;
          response.headers.set('location', redirect!);
          if (backoff) response.headers.set('retry-after', '60');
        } else if (rejection case final code? when path.endsWith('.m3u8')) {
          response.statusCode = code;
          if (backoff) response.headers.set('retry-after', '60');
        } else if (path.endsWith('.m3u8')) {
          response.write(
            playlistOverride ?? '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\n/stream.ts\n#EXT-X-ENDLIST\n',
          );
        } else if (firstSegmentError case final status?) {
          firstSegmentError = null;
          response.statusCode = status;
        } else if (directBody case final body? when path.startsWith('/live/')) {
          response.write(body);
        } else {
          await response.addStream(
            File('${directory.path}/stream.ts').openRead(),
          );
        }
        await response.close();
      } on IOException {
        // The session may have stopped while a fixture was being sent.
      }
    });
  });

  PlaybackSession create(PlayerEngine engine) {
    addTearDown(engine.dispose);
    final session = PlaybackSession(XtreamLive(engine, vault, policy, db));
    addTearDown(session.dispose);
    return session;
  }

  Future<LiveStatus> start(PlaybackSession session, String id) {
    final result = session.states.firstWhere(
      (status) =>
          status != LiveStatus.loading && status != LiveStatus.reconnecting,
    );
    session.tune(LiveChannel(id));
    return result.timeout(const Duration(seconds: 15));
  }

  for (final format in LiveFormat.values) {
    test(
      'automatic handoff allows only clean delegated ${format.name} media',
      () async {
        final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => other.close(force: true));
        final target = fixtureDestination(other.port);
        redirect = target.toString();
        final hits = <String>[];
        other.listen((request) async {
          hits.add(request.uri.path);
          expect(request.headers['authorization'], isNull);
          expect(request.headers['cookie'], isNull);
          expect(request.headers['referer'], isNull);
          final res = request.response;
          try {
            if (format == LiveFormat.hls && request.uri.path == '/ticket') {
              res.write(
                '#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\npart.ts\n#EXT-X-ENDLIST\n',
              );
            } else {
              await res.addStream(
                File('${directory.path}/stream.ts').openRead(),
              );
            }
            await res.close();
          } on IOException {
            /* stopped tune */
          }
        });
        expect(policy.allows(target), isFalse);
        final only = FixtureOnly(base, target);
        await IOOverrides.runWithIOOverrides(() async {
          final engine = createMpvPlayer(policy, silent: true);
          addTearDown(engine.dispose);
          final live = XtreamLive(engine, vault, policy, db, interactive: true);
          addTearDown(live.stop);
          for (final id in ['1', '2']) {
            expect(
              await live
                  .start(LiveChannel(id), format)
                  .firstWhere((e) => e != LiveEvent.buffering),
              LiveEvent.playing,
            );
            live.stop();
          }
        }, only);
        expect(only.pinned, greaterThanOrEqualTo(2));
        expect(hits, [
          for (final _ in ['1', '2']) ...[
            '/ticket',
            if (format == LiveFormat.hls) '/part.ts',
          ],
        ]);
        expect(policy.allows(target), isFalse);
      },
    );
  }
  test(
    'denial, copied login, queries and onward redirects fail closed',
    () async {
      final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => other.close(force: true));
      final third = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => third.close(force: true));
      final target = fixtureDestination(other.port);
      int hits = 0, leaks = 0;
      other.listen((req) {
        hits++;
        req.response.statusCode = 302;
        req.response.headers.set(
          'location',
          'http://127.0.0.1:${third.port}/next',
        );
        req.response.close();
      });
      third.listen((req) {
        leaks++;
        req.response.close();
      });
      final only = FixtureOnly(base, target);
      await IOOverrides.runWithIOOverrides(() async {
        final player = createMpvPlayer(policy, silent: true);
        addTearDown(player.dispose);
        final session = PlaybackSession(
          XtreamLive(player, vault, policy, db, interactive: true),
        );
        addTearDown(session.dispose);
        for (final suffix in [
          '/test',
          '/synthetic',
          '/%2573ynthetic',
          '?token=x',
          '#fragment',
        ]) {
          redirect = '$target$suffix';
          expect(await start(session, '1'), LiveStatus.redirectBlocked);
          expect(session.streamProblem?.code, 'N1319');
        }
        expect(only.pinned, 0);
        redirect = target.toString();
        for (final privateHost in ['127.0.0.1', '192.168.1.1']) {
          redirect = target.replace(host: privateHost).toString();
          expect(await start(session, '1'), LiveStatus.redirectBlocked);
          expect(session.streamProblem?.code, 'N1320');
        }
        expect(only.pinned, 0);
        redirect = target.toString();
        final unattended = create(createMpvPlayer(policy, silent: true));
        expect(await start(unattended, '1'), LiveStatus.blocked);
        expect(hits, 0);
        expect(await start(session, '1'), LiveStatus.redirectBlocked);
      }, only);
      expect(only.pinned, 1);
      expect(hits, 1);
      expect(leaks, 0);
    },
  );

  for (final scenario in [
    'private',
    'login',
    'port',
    'scheme',
    'empty',
    'missing',
    'backoff',
    'unsafeReopen',
    'invalidReopen',
    'onwardReopen',
    'backoffReopen',
    'limitReopen',
    'loginReopen',
    'deniedReopen',
  ]) {
    test(
      'live refresh stops on $scenario without contacting a refused host',
      () async {
        final media = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => media.close(force: true));
        final initial = fixtureDestination(media.port);
        final changed = initial.replace(host: '93.184.216.35');
        final blocked = changed.replace(host: '127.0.0.1');
        final hits = <String>[];
        redirect = initial.toString();
        media.listen((request) async {
          final response = request.response;
          final path = request.uri.path;
          hits.add(path);
          try {
            if (path == '/onward') {
              response.statusCode = 302;
              response.headers.set('location', changed.toString());
            } else if (path == '/ticket') {
              response.write(
                '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:6,\npart.ts\n',
              );
              backoff = scenario == 'backoff';
              if (scenario == 'missing') rejection = 302;
              redirect = switch (scenario) {
                'missing' => null,
                'empty' => '',
                'private' => blocked.toString(),
                'login' => changed.replace(path: '/synthetic').toString(),
                'scheme' => changed.replace(scheme: 'https').toString(),
                'port' =>
                  changed.replace(port: media.port == 80 ? 81 : 80).toString(),
                _ => changed.toString(),
              };
            } else {
              await response.addStream(
                File('${directory.path}/stream.ts').openRead(),
              );
            }
            await response.close();
          } on IOException {
            // A stopped tune cancels the current response.
          }
        });
        final only = FixtureOnly(base, initial);
        final fresh = scenario.endsWith('Reopen');
        await IOOverrides.runWithIOOverrides(() async {
          final player = createMpvPlayer(policy, silent: true);
          addTearDown(player.dispose);
          final session = PlaybackSession(
            XtreamLive(player, vault, policy, db, interactive: true),
          );
          addTearDown(session.dispose);
          final failures = <LiveRefreshFailure?>[];
          final events = player.events.listen((event) {
            if (event case PlaybackFailed(:final liveRefresh)) {
              failures.add(liveRefresh);
              if (liveRefresh == null) return;
              redirect = switch (scenario) {
                'unsafeReopen' => blocked.toString(),
                'invalidReopen' => 'http://%marker',
                'onwardReopen' => initial.replace(path: '/onward').toString(),
                'backoffReopen' => changed.toString(),
                _ => null,
              };
              backoff = scenario == 'backoffReopen';
              rejection = switch (scenario) {
                'limitReopen' => 429,
                'loginReopen' => 401,
                'deniedReopen' => 451,
                _ => null,
              };
            }
          });
          addTearDown(events.cancel);
          expect(await start(session, '1'), LiveStatus.playing);
          final stopped = await session.states
              .firstWhere(
                (s) => s != LiveStatus.playing && s != LiveStatus.reconnecting,
              )
              .timeout(const Duration(seconds: 12));
          final (status, code) = switch (scenario) {
            'unsafeReopen' => (LiveStatus.failed, 'N1320'),
            'invalidReopen' => (LiveStatus.failed, 'N1305'),
            'onwardReopen' => (LiveStatus.failed, 'N1318'),
            'backoffReopen' => (LiveStatus.providerLimit, 'N1309'),
            'limitReopen' => (LiveStatus.providerLimit, 'N1310'),
            'loginReopen' => (LiveStatus.rejected, 'N1314'),
            'deniedReopen' => (LiveStatus.blocked, 'N1311'),
            'missing' => (LiveStatus.failed, 'N2303'),
            'empty' => (LiveStatus.failed, 'N2304'),
            'backoff' => (LiveStatus.providerLimit, 'N2309'),
            'private' => (LiveStatus.redirectBlocked, 'N2320'),
            'login' => (LiveStatus.redirectBlocked, 'N2319'),
            'port' => (LiveStatus.redirectBlocked, 'N2316'),
            'scheme' => (LiveStatus.redirectBlocked, 'N2317'),
            _ => throw StateError('Unexpected scenario'),
          };
          expect(stopped, status);
          expect(session.streamProblem?.code, code);
          expect(session.reconnectProblem, isNull);
          expect(failures, [
            if (fresh) LiveRefreshFailure.providerHostChanged,
            null,
          ]);
          expect(requests, hasLength(fresh ? 3 : 2));
          expect(hits, [
            '/ticket',
            '/part.ts',
            if (scenario == 'onwardReopen') '/onward',
          ]);
        }, only);
      },
    );
  }

  for (final segment in [
    'ftp://example.invalid/part.ts',
    '/%FF.ts',
    '../part.ts',
    '/synthetic',
    'part.ts?query=x',
    '//other.invalid/part.ts',
  ]) {
    test('invalid delegated HLS segment $segment stops the tune', () async {
      final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => other.close(force: true));
      final target = fixtureDestination(other.port);
      redirect = target.toString();
      final hits = <String>[];
      other.listen((request) {
        hits.add(request.uri.path);
        request.response.write(
          '#EXTM3U\n#EXTINF:6,\npart.ts\n#EXTINF:6,\n'
          '#EXT-X-PROGRAM-DATE-TIME:2026-12-17T19:40:00Z\n# comment\n'
          '$segment\n#EXT-X-ENDLIST\n',
        );
        request.response.close();
      });
      final only = FixtureOnly(base, target);
      await IOOverrides.runWithIOOverrides(() async {
        final player = createMpvPlayer(policy, silent: true);
        addTearDown(player.dispose);
        final session = PlaybackSession(
          XtreamLive(player, vault, policy, db, interactive: true),
        );
        addTearDown(session.dispose);
        expect(await start(session, '1'), LiveStatus.redirectBlocked);
      }, only);
      expect(only.pinned, 1);
      expect(requests, hasLength(1));
      expect(hits, ['/ticket']);
    });
  }

  for (final native in [false, true]) {
    test('switch releases the previous channel, native=$native', () async {
      final engine = native
          ? createMpvPlayer(policy, silent: true)
          : ScriptedPlayer();
      final session = create(engine);
      final starts = <int>[];
      final events = engine.events
          .where(
            (event) =>
                event is PhaseChanged && event.phase == PlaybackPhase.opening,
          )
          .listen((event) => starts.add(event.generation));
      addTearDown(events.cancel);
      expect(await start(session, '1'), LiveStatus.playing);
      session.tune(LiveChannel('2'));
      expect(await start(session, '3'), LiveStatus.playing);
      session.stop();
      await Future<void>.delayed(Duration.zero);
      expect(starts, [1, 2, 3]);
      expect(session.status, LiveStatus.idle);
      if (native) {
        expect(requests, [
          '/live/test/synthetic/1.m3u8',
          '/stream.ts',
          '/live/test/synthetic/3.m3u8',
          '/stream.ts',
        ]);
      }
    });
  }
  for (final value in ['YES', 'NO']) {
    test('legacy cache hint $value plays HLS without a TS fallback', () async {
      playlistOverride =
          '#EXTM3U\n#EXT-X-TARGETDURATION:6\n'
          '#EXT-X-ALLOW-CACHE:$value\n#EXTINF:6,\n/stream.ts\n#EXT-X-ENDLIST\n';
      final session = create(createMpvPlayer(policy, silent: true));
      expect(await start(session, '7'), LiveStatus.playing);
      expect(requests, ['/live/test/synthetic/7.m3u8', '/stream.ts']);
    });
  }
  test('legacy cache hint cannot authorise a different media origin', () async {
    final target = fixtureDestination(base.port);
    final only = FixtureOnly(base, target);
    playlistOverride =
        '#EXTM3U\n#EXT-X-TARGETDURATION:15\n'
        '#EXT-X-ALLOW-CACHE:YES\n#EXTINF:15,\n$target\n#EXT-X-ENDLIST\n';
    await IOOverrides.runWithIOOverrides(() async {
      final engine = createMpvPlayer(policy, silent: true);
      addTearDown(engine.dispose);
      final session = PlaybackSession(
        XtreamLive(engine, vault, policy, db, interactive: true),
      );
      addTearDown(session.dispose);
      expect(await start(session, '7'), LiveStatus.blocked);
    }, only);
    expect(only.pinned, 0);
    expect(requests, ['/live/test/synthetic/7.m3u8']);
  });
  for (final (playlist, cause) in [
    (null, null),
    (timed, null),
    (unknownFeature, 'unknownFeature'),
    ('#EXTM3U\n#EXT-X-TARGETDURATION:invalid\n', 'invalidTargetDuration'),
  ]) {
    final name = cause ?? (playlist == null ? 'plain' : 'timed');
    test('one live owner, $name', () async {
      final fallback = cause != null;
      playlistOverride = playlist;
      final diagnostics = MpvDiagnostics();
      final engine = createMpvPlayer(
        policy,
        silent: true,
        diagnostics: diagnostics,
      );
      addTearDown(engine.dispose);
      final session = PlaybackSession(
        XtreamLive(engine, vault, policy, db, interactive: true),
      );
      addTearDown(session.dispose);
      final firstPicture = Completer<int>();
      diagnostics.onFirstFrame = firstPicture.complete;
      final changes = <(int, Object)>[];
      final failures = <String?>[];
      final active = <int>{};
      final audio = <int>{};
      final videoMetadata = <int>{};
      final events = engine.events.listen((event) {
        final id = event.generation;
        switch (event) {
          case PhaseChanged(phase: PlaybackPhase.opening):
            expect(active, isEmpty);
            active.add(id);
            changes.add((id, PlaybackPhase.opening));
          case PhaseChanged(phase: PlaybackPhase.stopped):
            expect(active.remove(id), isTrue);
            changes.add((id, PlaybackPhase.stopped));
          case PlaybackFailed(:final failure):
            expect(active.remove(id), isTrue);
            failures.add(diagnostics.unsupportedResult);
            changes.add((id, failure));
          case TracksChanged(audio: final track?) when track > 0:
            audio.add(id);
          case VideoChanged(:final video) when video.width != null:
            videoMetadata.add(id);
          default:
            break;
        }
      });
      addTearDown(events.cancel);
      final expected = fallback ? 2 : 1;
      final progress = engine.events.firstWhere(
        (event) =>
            event is PositionChanged &&
            event.generation == expected &&
            event.position.inMilliseconds > 100,
      );
      expect(await start(session, '7'), LiveStatus.playing);
      await progress.timeout(const Duration(seconds: 4));
      expect(
        await firstPicture.future.timeout(const Duration(seconds: 4)),
        expected,
      );
      expect(active, {expected});
      expect(session.incompatibilities, isEmpty);
      expect(audio, {expected});
      expect(videoMetadata, {expected});
      expect(failures, [if (fallback) 'unsupported.hls.open.manifest.$cause']);
      expect(diagnostics.unsupportedResult, isNull);
      session.stop();
      await Future<void>.delayed(Duration.zero);
      expect(active, isEmpty);
      expect(changes, [
        (1, PlaybackPhase.opening),
        if (fallback) ...[
          (1, PlayerFailure.unsupported),
          (2, PlaybackPhase.opening),
        ],
        (expected, PlaybackPhase.stopped),
      ]);
      expect(requests, [
        '/live/test/synthetic/7.m3u8',
        if (fallback) '/live/test/synthetic/7.ts' else '/stream.ts',
      ]);
    });
  }
  test('incompatible HLS falls back once to direct MPEG-TS', () async {
    playlistOverride = '#EXTM3U\n#EXT-X-TARGETDURATION:invalid\n';
    final session = create(createMpvPlayer(policy, silent: true));
    expect(await start(session, '7'), LiveStatus.playing);
    expect(requests, [
      '/live/test/synthetic/7.m3u8',
      '/live/test/synthetic/7.ts',
    ]);
  });
  for (final (body, code, result) in [
    ('', 'T122', 'emptyInput'),
    ('private-marker', 'T123', 'playerError'),
  ]) {
    test('unknown feature then direct TS startup failure $code', () async {
      playlistOverride = unknownFeature;
      directBody = body;
      final diagnostics = MpvDiagnostics();
      final engine = createMpvPlayer(
        policy,
        silent: true,
        diagnostics: diagnostics,
      );
      final session = create(engine);
      final failures = <PlayerFailure>[];
      final events = engine.events.listen((event) {
        if (event is PlaybackFailed) failures.add(event.failure);
      });
      addTearDown(events.cancel);
      expect(await start(session, '7'), LiveStatus.failed);
      expect(session.incompatibilities.map((issue) => issue.code), [
        'H119',
        code,
      ]);
      expect(failures, [PlayerFailure.unsupported, PlayerFailure.decode]);
      expect(
        diagnostics.unsupportedResult,
        'unsupported.ts.open.startup.$result',
      );
      expect(requests, [
        '/live/test/synthetic/7.m3u8',
        '/live/test/synthetic/7.ts',
      ]);
      playlistOverride = null;
      expect(await start(session, '2'), LiveStatus.playing);
      expect(session.incompatibilities, isEmpty);
      expect(diagnostics.unsupportedResult, isNull);
      session.stop();
      expect(session.status, LiveStatus.idle);
      expect(requests.skip(2), ['/live/test/synthetic/2.m3u8', '/stream.ts']);
    });
  }
  for (final (location, code) in [(null, 'N1303'), ('', 'N1304')]) {
    test(
      'an incomplete live redirect asks the original provider again only on Retry: $code',
      () async {
        rejection = 302;
        redirect = location;
        final player = createMpvPlayer(policy, silent: true);
        addTearDown(player.dispose);
        final session = PlaybackSession(
          XtreamLive(player, vault, policy, db, interactive: true),
        );
        addTearDown(session.dispose);
        expect(await start(session, '1'), LiveStatus.failed);
        expect(session.streamProblem?.code, code);
        final original = requests.single;
        rejection = 403;
        redirect = null;
        final stopped = session.states.firstWhere(
          (s) => s != LiveStatus.loading,
        );
        session.retry();
        expect(
          await stopped.timeout(const Duration(seconds: 5)),
          LiveStatus.blocked,
        );
        expect(session.streamProblem?.code, 'N1311');
        session.retry();
        expect(requests, [original, original]);
      },
    );
  }
  for (final (status, result, code) in [
    (401, LiveStatus.rejected, 'N1314'),
    (403, LiveStatus.blocked, 'N1311'),
    (500, LiveStatus.failed, 'N1313'),
    (503, LiveStatus.failed, 'N1313'),
  ]) {
    test('interactive live response $status retains its cause', () async {
      rejection = status;
      final player = createMpvPlayer(policy, silent: true);
      addTearDown(player.dispose);
      final session = PlaybackSession(
        XtreamLive(player, vault, policy, db, interactive: true),
      );
      addTearDown(session.dispose);
      expect(await start(session, '1'), result);
      expect(session.streamProblem?.code, code);
      expect(requests, hasLength(status >= 500 ? 3 : 1));
      expect(requests.every((path) => path.endsWith('.m3u8')), isTrue);
    });
  }
  for (final code in [403, 429]) {
    test('TS refusal $code after unknown feature is terminal', () async {
      playlistOverride = unknownFeature;
      firstSegmentError = code;
      final player = createMpvPlayer(policy, silent: true);
      addTearDown(player.dispose);
      final session = PlaybackSession(
        XtreamLive(player, vault, policy, db, interactive: true),
      );
      addTearDown(session.dispose);
      expect(
        await start(session, '7'),
        code == 403 ? LiveStatus.blocked : LiveStatus.providerLimit,
      );
      expect(session.streamProblem?.code, code == 403 ? 'N1311' : 'N1310');
      expect(session.incompatibilities, isEmpty);
      expect(requests, [
        '/live/test/synthetic/7.m3u8',
        '/live/test/synthetic/7.ts',
      ]);
    });
  }
  test('incompatible TS is terminal after a single fallback', () async {
    rejection = 404;
    firstSegmentError = 415;
    final diagnostics = MpvDiagnostics();
    final session = create(
      createMpvPlayer(policy, silent: true, diagnostics: diagnostics),
    );
    expect(await start(session, '7'), LiveStatus.failed);
    expect(session.incompatibilities.map((issue) => issue.code), [
      'H101',
      'T102',
    ]);
    expect(
      diagnostics.unsupportedResult,
      'unsupported.ts.open.response.http415',
    );
    expect(requests, [
      '/live/test/synthetic/7.m3u8',
      '/live/test/synthetic/7.ts',
    ]);
  });
  test(
    'an expired segment refreshes the playlist without a format change',
    () async {
      firstSegmentError = 404;
      final session = create(createMpvPlayer(policy, silent: true));
      expect(await start(session, '1'), LiveStatus.playing);
      expect(requests, [
        '/live/test/synthetic/1.m3u8',
        '/stream.ts',
        '/live/test/synthetic/1.m3u8',
        '/stream.ts',
      ]);
    },
  );
  test('a removed channel cannot reopen after backoff', () async {
    final engine = ScriptedPlayer();
    final session = create(engine);
    expect(await start(session, '1'), LiveStatus.playing);
    final retry = session.states.firstWhere(
      (s) => s == LiveStatus.reconnecting,
    );
    engine.interrupt(PlayerFailure.transport);
    await retry;
    db.beginSection(LibraryKind.live).commit();
    expect(await session.states.first, LiveStatus.blocked);
    expect(engine.commands, ['open', 'stop']);
  });
  for (final code in [404, 415]) {
    test('missing HLS endpoint $code permits one TS fallback', () async {
      rejection = code;
      final session = create(createMpvPlayer(policy, silent: true));
      expect(await start(session, '8'), LiveStatus.playing);
      expect(requests, [
        '/live/test/synthetic/8.m3u8',
        '/live/test/synthetic/8.ts',
      ]);
    });
  }
  test(
    'interactive provider limit is distinct from local redirect refusal',
    () async {
      final player = createMpvPlayer(policy, silent: true);
      addTearDown(player.dispose);
      final session = PlaybackSession(
        XtreamLive(player, vault, policy, db, interactive: true),
      );
      addTearDown(session.dispose);
      for (final code in [429, 509]) {
        rejection = code;
        expect(await start(session, '1'), LiveStatus.providerLimit);
      }
      expect(requests, hasLength(2));
    },
  );

  test(
    'explicit backoff wins over an otherwise incompatible response',
    () async {
      rejection = 404;
      backoff = true;
      final diagnostics = MpvDiagnostics();
      final player = createMpvPlayer(
        policy,
        silent: true,
        diagnostics: diagnostics,
      );
      addTearDown(player.dispose);
      final session = PlaybackSession(
        XtreamLive(player, vault, policy, db, interactive: true),
      );
      addTearDown(session.dispose);
      expect(await start(session, '1'), LiveStatus.providerLimit);
      expect(diagnostics.refusal, MediaRefusal.backoff);
      expect(diagnostics.unsupportedResult, isNull);
      expect(requests, hasLength(1));
    },
  );
  for (final code in [400, 401, 403, 410, 423, 429, 451, 509]) {
    test('native refusal $code stops without fallback', () async {
      rejection = code;
      final diagnostics = MpvDiagnostics();
      final session = create(
        createMpvPlayer(policy, silent: true, diagnostics: diagnostics),
      );
      expect(
        await start(session, '1'),
        code == 401 || code == 403 ? LiveStatus.rejected : LiveStatus.blocked,
      );
      expect(diagnostics.unsupportedResult, isNull);
      expect(requests, hasLength(1));
    });
  }
}
