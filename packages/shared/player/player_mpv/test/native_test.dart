import 'dart:async';
import 'dart:io';

import 'package:network_core/network_core.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

void main() {
  final fixtures = Fixtures();
  setUpAll(fixtures.start);
  tearDownAll(fixtures.close);

  PlayerEngine create() => createMpvPlayer(fixtures.policy, silent: true);
  final movie = fixtures.source('/movie.mp4', StreamFormat.mp4);
  final live = fixtures.source('/index.m3u8', StreamFormat.hls);
  group('libmpv MP4', () => playerContract(create, movie, live));
  group(
    'libmpv MKV',
    () => playerContract(
      create,
      fixtures.source('/movie.mkv', StreamFormat.mkv),
      live,
    ),
  );

  test(
    'system trust rejects a synthetic self-signed server before HTTP',
    () async {
      final dir = await Directory.systemTemp.createTemp('guidecast-media-tls-');
      addTearDown(() => dir.delete(recursive: true));
      final key = '${dir.path}/key.pem';
      final cert = '${dir.path}/cert.pem';
      final result = await Process.run('openssl', [
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-keyout',
        key,
        '-out',
        cert,
        '-days',
        '1',
        '-subj',
        '/CN=localhost',
      ]);
      expect(result.exitCode, 0);
      final context = SecurityContext()
        ..useCertificateChain(cert)
        ..usePrivateKey(key);
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        context,
      );
      addTearDown(() => server.close(force: true));
      var count = 0;
      server.listen(
        (request) {
          count++;
          unawaited(request.response.close());
        },
        onError: (Object error) {
          expect(error, isA<TlsException>());
        },
      );
      final player = create();
      addTearDown(player.dispose);
      await expectLater(
        player.open(
          MediaKind.live,
          (_) async => MediaSource(
            Uri.https('127.0.0.1:${server.port}', '/private'),
            StreamFormat.hls,
          ),
        ),
        throwsA(PlayerFailure.refused),
      );
      expect(count, 0);
    },
  );

  test('supersede a native stream blocked waiting for bytes', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final sent = Completer<void>();
    server.listen((request) async {
      request.response.add(List.filled(188, 0));
      await request.response.flush();
      sent.complete();
    });
    final stalled = Uri.http('127.0.0.1:${server.port}', '/stall');
    final player = createMpvPlayer(
      OriginPolicy(consentedHttp: [fixtures.address('/'), stalled]),
      silent: true,
    );
    addTearDown(player.dispose);
    final pending = player.open(
      MediaKind.live,
      (_) async => MediaSource(stalled, StreamFormat.transportStream),
    );
    final cancelled = expectLater(pending, throwsA(PlayerFailure.cancelled));
    await sent.future;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await player.open(MediaKind.onDemand, movie);
    await cancelled;
  });

  test('direct TS decodes after a same-origin redirect', () async {
    fixtures.redirects['/tune'] = '/part0.ts';
    final player = create();
    addTearDown(player.dispose);
    final audio = player.events.firstWhere(
      (e) => e is TracksChanged && e.audio != null,
    );
    await player.open(
      MediaKind.live,
      fixtures.source('/tune', StreamFormat.transportStream),
    );
    await audio;
  });

  test('unapproved HTTP, segment, redirect and external subtitle receive zero traffic', () async {
    final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => other.close(force: true));
    var hits = 0;
    other.listen((request) {
      hits++;
      request.response.close();
    });
    final blocked = 'http://127.0.0.1:${other.port}/synthetic-secret';
    final player = create();
    addTearDown(player.dispose);
    final seen = <PlayerEvent>[];
    player.events.listen(seen.add);
    fixtures.manifests['/bad'] =
        '#EXTM3U\n#EXTINF:2,\npart0.ts\n#EXTINF:2,\n$blocked\n';
    fixtures.manifests['/alt'] =
        '#EXTM3U\n#EXT-X-MEDIA:TYPE=SUBTITLES,URI="$blocked"\n';
    fixtures.redirects['/away'] = blocked;
    fixtures.manifests['/via'] = '#EXTM3U\n#EXTINF:2,\naway\n#EXT-X-ENDLIST\n';
    final denied = createMpvPlayer(
      OriginPolicy(consentedHttp: [fixtures.address('/'), Uri.parse(blocked)]),
      silent: true,
    );
    addTearDown(denied.dispose);
    denied.events.listen(seen.add);
    await expectLater(
      player.open(
        MediaKind.live,
        (_) async =>
            MediaSource(Uri.parse(blocked), StreamFormat.transportStream),
      ),
      throwsA(PlayerFailure.refused),
    );
    for (final path in ['/bad', '/away', '/via', '/alt']) {
      await expectLater(
        denied.open(MediaKind.live, fixtures.source(path, StreamFormat.hls)),
        throwsA(
          path == '/alt' ? PlayerFailure.unsupported : PlayerFailure.refused,
        ),
      );
    }
    expect(hits, 0);
    expect(seen.join(), isNot(contains('synthetic-secret')));
  });
}
