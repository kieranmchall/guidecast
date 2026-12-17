import 'dart:async';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:guidecast/guidecast.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  test('immediate live switch releases the active reader before replacement', () async {
    final dir = await Directory.systemTemp.createTemp('guidecast-switch-');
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
    var manifests = 0, segments = 0;
    server.listen((request) async {
      final path = request.uri.path;
      expect(request.headers.value('cookie') == null, isTrue);
      expect(request.headers.value('authorization') == null, isTrue);
      expect(request.headers.value('referer') == null, isTrue);
      expect(request.headers.value('accept-encoding') == 'identity', isTrue);
      if (path.endsWith('.m3u8')) {
        manifests++;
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
      void release() {
        if (!readers.remove(socket)) return;
        socket.destroy();
        closed[index].complete();
      }

      socket.listen((_) {}, onDone: release, onError: (Object _) => release());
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
        if (phase == PlaybackPhase.opening || phase == PlaybackPhase.stopped) {
          phases.add((generation, phase));
        }
        if (phase == PlaybackPhase.stopped) released.add(generation);
      }
    });
    addTearDown(events.cancel);
    for (final generation in [1, 2]) {
      final started = app.player.events.firstWhere(
        (event) =>
            event is PositionChanged &&
            event.generation == generation &&
            event.position > Duration.zero &&
            diagnostics.decodedFrames > 0,
      );
      app.playback.tune(LiveChannel('$generation'));
      await started.timeout(const Duration(seconds: 10));
      expect(app.playback.status, LiveStatus.playing);
      expect(app.playback.channelId, '$generation');
      expect(readers.length, 1);
    }
    app.playback.stop();
    await Future.wait(closed.map((c) => c.future))
        .timeout(const Duration(seconds: 3));
    expect(readers.isEmpty, isTrue);
    expect(manifests, 2);
    expect(segments, 2);
    expect(phases, [
      (1, PlaybackPhase.opening),
      (1, PlaybackPhase.stopped),
      (2, PlaybackPhase.opening),
      (2, PlaybackPhase.stopped),
    ]);
  });
}
