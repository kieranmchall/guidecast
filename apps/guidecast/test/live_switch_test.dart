import 'dart:async';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:guidecast/guidecast.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  late Directory dir;
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('guidecast-switch-');
    addTearDown(() => dir.delete(recursive: true));
    final generated = await Process.run('ffmpeg', [
      '-loglevel',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=384x216:rate=25:duration=8',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=330:duration=8',
      '-c:v',
      'mpeg2video',
      '-c:a',
      'mp2',
      '-f',
      'mpegts',
      'sample.ts',
    ], workingDirectory: dir.path);
    expect(generated.exitCode, 0);
    final generatedDemand = await Process.run('ffmpeg', [
      '-loglevel',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=512x288:rate=24:duration=30',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=330:duration=30',
      '-c:v',
      'mpeg4',
      '-q:v',
      '4',
      '-c:a',
      'aac',
      '-movflags',
      '+faststart',
      'sample.mp4',
    ], workingDirectory: dir.path);
    expect(generatedDemand.exitCode, 0);
  });

  for (final next in ['live', 'movie', 'series']) {
    test('live to $next releases the active reader before replacement', () async {
      final episode = next == 'series';
      final file = File('${dir.path}/sample.mp4');
      final length = await file.length();
      final sample = await File('${dir.path}/sample.ts').readAsBytes();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final closed = [Completer<void>(), Completer<void>()];
      final readers = <Socket>{};
      addTearDown(() {
        for (final reader in readers) {
          reader.destroy();
        }
      });
      var manifests = 0, segments = 0, opens = 0, ranges = 0;
      final held = Completer<void>();
      final cancelled = Completer<void>();
      final countUpdate = Completer<void>();
      // Keep a simulated server activity counter stale beyond local teardown.
      var reported = 0;
      unawaited(countUpdate.future.then((_) => reported = 0));
      server.listen((request) async {
        final path = request.uri.path;
        expect(request.headers.value('cookie') == null, isTrue);
        expect(request.headers.value('authorization') == null, isTrue);
        expect(request.headers.value('referer') == null, isTrue);
        expect(request.headers.value('accept-encoding') == 'identity', isTrue);
        if (path.endsWith('.mp4')) {
          expect(path.startsWith('/$next/'), isTrue);
          expect(closed.first.isCompleted, isTrue);
          expect(readers.isEmpty, isTrue);
          expect(reported, 1);
          final range = request.headers.value('range');
          if (range == null) {
            opens++;
            final response = request.response;
            response.headers.set('accept-ranges', 'bytes');
            response.contentLength = length;
            try {
              // Pace the fixture so the requested seek is outside read-ahead.
              await response.addStream(
                file.openRead().asyncMap((part) async {
                  await Future<void>.delayed(const Duration(milliseconds: 24));
                  return part;
                }),
              );
              await response.close();
            } on IOException {
              // A seek cancels the original read.
            }
            return;
          }
          ranges++;
          final offset = int.parse(range.substring(6, range.length - 1));
          expect(offset > 0 && offset < length, isTrue);
          final rangeSocket = await request.response.detachSocket(
            writeHeaders: false,
          );
          addTearDown(rangeSocket.destroy);
          void done() {
            if (!cancelled.isCompleted) cancelled.complete();
          }

          rangeSocket.listen(
            (_) {},
            onDone: done,
            onError: (Object _) => done(),
          );
          rangeSocket.write(
            'HTTP/1.1 206 Partial Content\r\n'
            'Content-Range: bytes $offset-${length - 1}/$length\r\n'
            'Content-Length: ${length - offset}\r\n\r\n',
          );
          rangeSocket.add(await file.openRead(offset, offset + 1).first);
          await rangeSocket.flush();
          held.complete();
          return;
        }
        if (path.endsWith('.m3u8')) {
          manifests++;
          if (manifests == 2 && next != 'live') {
            expect(cancelled.isCompleted, isTrue);
          }
          expect(path.endsWith('/$manifests.m3u8'), isTrue);
          request.response.write(
            '#EXTM3U\n#EXT-X-TARGETDURATION:8\n#EXTINF:8,\n/segment$manifests.ts\n#EXT-X-ENDLIST\n',
          );
          await request.response.close();
          return;
        }
        final index = segments++;
        expect(index, lessThan(2));
        expect(path == '/segment${index + 1}.ts', isTrue);
        expect(readers.isEmpty, isTrue);
        // Keep a body in flight until the client cancels it. A completed file
        // would let a leaked first reader pass this test.
        final socket = await request.response.detachSocket(writeHeaders: false);
        readers.add(socket);
        if (index == 0) reported = 1;
        void release() {
          if (!readers.remove(socket)) return;
          socket.destroy();
          closed[index].complete();
        }

        socket.listen(
          (_) {},
          onDone: release,
          onError: (Object _) => release(),
        );
        socket.write(
          'HTTP/1.1 200 OK\r\nContent-Length: ${sample.length + 1}\r\n\r\n',
        );
        socket.add(sample);
        await socket.flush();
      });

      final origin = Uri.http('127.0.0.1:${server.port}', '');
      final db = MemoryDatabase();
      db.beginSection(LibraryKind.live)
        ..stage([ListingRow('1', 'One'), ListingRow('2', 'Two')])
        ..commit();
      if (next != 'live') {
        db.beginSection(episode ? LibraryKind.series : LibraryKind.movies)
          ..stage([ListingRow('42', 'Item', format: episode ? null : 'mp4')])
          ..commit();
        if (episode)
          db.cacheEpisodes('42', 'Item', [
            EpisodeRow('102', 'Part', season: 1, format: 'mp4'),
          ]);
      }
      final diagnostics = MpvDiagnostics();
      final app = GuidecastSession(
        OriginPolicy(consentedHttp: [origin]),
        account: VaultAccount.generate(),
        databasePath: 'unused',
        openDatabase: (_) => db,
        openVault: FakeVaultStore().open,
        createPlayer: (policy) =>
            createMpvPlayer(policy, silent: true, diagnostics: diagnostics),
      );
      addTearDown(app.close);
      await app.vault.replace(
        ProviderCredentials(origin.toString(), 'test', 'synthetic'),
      );

      final phases = <(int, PlaybackPhase)>[];
      final released = <int>{};
      final events = app.player.events.listen((event) {
        expect(released.contains(event.generation), isFalse);
        expect(event is PlaybackFailed, isFalse);
        if (event case PhaseChanged(:final generation, :final phase)) {
          if (phase == PlaybackPhase.opening ||
              phase == PlaybackPhase.stopped) {
            phases.add((generation, phase));
          }
          if (phase == PlaybackPhase.stopped) released.add(generation);
        }
      });
      addTearDown(events.cancel);
      final last = next == 'live' ? 2 : 3;
      for (final generation in [1, last]) {
        final started = app.player.events.firstWhere(
          (event) =>
              event is PositionChanged &&
              event.generation == generation &&
              event.position > Duration.zero &&
              diagnostics.decodedFrames > 0,
        );
        final channel = generation == 1 ? '1' : '2';
        app.playback.tune(LiveChannel(channel));
        await started.timeout(const Duration(seconds: 10));
        expect(app.playback.status, LiveStatus.playing);
        expect(app.playback.channelId, channel);
        expect(readers.length, 1);
        if (generation == 1 && next != 'live') {
          // The library disposes the live browser on a shelf change.
          // switch_navigation_test exercises that route with a scripted engine.
          app.playback.stop();
          final watch = WatchOnDemand(
            XtreamOnDemandSession(app.player, db, app.vault, app.origins),
          );
          addTearDown(watch.stop);
          final target = OnDemandTarget(
            '42',
            'Item',
            format: 'mp4',
            episode: episode
                ? (id: '102', title: 'Part', season: 1, number: null)
                : null,
          );
          final ready = Completer<OnDemandProgress>();
          final terminal = Completer<OnDemandPhase>();
          final subscription = watch.start(target, () => true).listen((
            progress,
          ) {
            if (progress.phase.terminal) {
              terminal.complete(progress.phase);
            } else if (progress.phase == OnDemandPhase.playing &&
                progress.seekLimit != null &&
                !ready.isCompleted) {
              ready.complete(progress);
            }
          });
          addTearDown(subscription.cancel);
          watch.jump(
            await ready.future.timeout(const Duration(seconds: 8)),
            true,
          );
          await held.future.timeout(const Duration(seconds: 6));
          expect(cancelled.isCompleted, isFalse);
          watch.stop();
          expect(await terminal.future, OnDemandPhase.cancelled);
          expect(opens, 1);
          expect(ranges, 1);
        }
      }
      if (next != 'live') {
        await cancelled.future.timeout(const Duration(seconds: 3));
        expect(reported, 1);
        expect(app.playback.status, LiveStatus.playing);
      }
      countUpdate.complete();
      app.playback.stop();
      await Future.wait(closed.map((c) => c.future))
          .timeout(const Duration(seconds: 3));
      expect(readers.isEmpty, isTrue);
      expect(reported, 0);
      expect(manifests, 2);
      expect(segments, 2);
      expect(phases, [
        (1, PlaybackPhase.opening),
        (1, PlaybackPhase.stopped),
        (2, PlaybackPhase.opening),
        (2, PlaybackPhase.stopped),
        if (next != 'live') ...[
          (3, PlaybackPhase.opening),
          (3, PlaybackPhase.stopped),
        ],
      ]);
    });
  }
}
