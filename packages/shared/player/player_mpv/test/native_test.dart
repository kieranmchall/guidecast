import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:network_core/network_core.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/src/destination.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

/// The simulated media destination is never contacted. Only the local
/// fixture may be reached, including when the implementation regresses.
final class _LoopbackOnly extends IOOverrides {
  _LoopbackOnly(this.host, this.port);
  final String host;
  final int port;
  int pinned = 0;
  @override
  Future<ConnectionTask<Socket>> socketStartConnect(
    dynamic address,
    int port, {
    dynamic sourceAddress,
    int sourcePort = 0,
  }) {
    if (address is InternetAddress && address.address == host) {
      pinned++;
    } else if (address.toString() != InternetAddress.loopbackIPv4.address) {
      throw StateError('Unpinned destination');
    }
    if (port != this.port) throw StateError('Invalid port');
    return super.socketStartConnect(InternetAddress.loopbackIPv4, port);
  }
}

void main() {
  final fixtures = Fixtures();
  setUpAll(fixtures.start);
  tearDownAll(fixtures.close);

  PlayerEngine create() => createMpvPlayer(fixtures.policy, silent: true);
  final movie = fixtures.source('/movie.mp4', StreamFormat.mp4);
  final live = fixtures.source('/index.m3u8', StreamFormat.hls);
  test(
    'embedded languages, active streams and IDs belong to one tune',
    () async {
      final sample = Fixtures();
      await sample.start();
      addTearDown(sample.close);
      final player = createMpvPlayer(sample.policy, silent: true);
      addTearDown(player.dispose);
      final events = <PlayerEvent>[];
      final sub = player.events.listen(events.add);
      addTearDown(sub.cancel);
      final tracks = player.events
          .where((e) => e is TracksChanged)
          .cast<TracksChanged>();
      final pending = tracks.first;
      final first = await player.open(
        MediaKind.onDemand,
        sample.source('/movie.mp4', StreamFormat.mp4),
      );
      final start = await pending;
      expect(start.audioLanguages, {
        1: TrackLanguage.english,
        2: TrackLanguage.french,
      });
      expect(start.subtitleLanguages, {1: TrackLanguage.spanish});
      Future<TracksChanged> change(
        TrackKind kind,
        int? id,
        TracksChanged snapshot,
      ) async {
        final changed = tracks.firstWhere(
          (e) =>
              e.generation == first &&
              (kind == TrackKind.audio ? e.audio : e.subtitle) == id,
        );
        player.select(kind, id, expected: snapshot);
        return changed.timeout(const Duration(seconds: 4));
      }

      final audio = start.audio == 2
          ? start
          : await change(TrackKind.audio, 2, start);
      final captions = audio.subtitle == 1
          ? audio
          : await change(TrackKind.subtitle, 1, audio);
      final off = await change(TrackKind.subtitle, null, captions);
      expect(off.audio, 2);
      expect(
        events.whereType<PhaseChanged>().where(
          (e) => e.phase == PlaybackPhase.opening,
        ),
        hasLength(1),
      );
      final nextTracks = tracks.first;
      final next = await player.open(
        MediaKind.onDemand,
        sample.source('/classic.mp4', StreamFormat.mp4),
      );
      final single = await nextTracks;
      expect(single.generation, next);
      expect(single.capabilities.audio, [1]);
      expect(single.capabilities.subtitles, isEmpty);
      expect(
        () => player.select(TrackKind.audio, 1, expected: off),
        throwsA(PlayerFailure.cancelled),
      );
    },
  );
  test('source pixels and fractional rates survive a switch from HLS to a 4:3 film', () async {
    final player = create();
    addTearDown(player.dispose);
    final events = <PlayerEvent>[];
    final subscription = player.events.listen(events.add);
    addTearDown(subscription.cancel);
    final channel = await player.open(MediaKind.live, live);
    final first = events.whereType<VideoChanged>().last;
    expect(first.generation, channel);
    expect(first.video, (
      codec: VideoEncoding.mpeg2,
      width: 1280,
      height: 720,
      fps: 24.0,
    ));
    final film = await player.open(
      MediaKind.onDemand,
      fixtures.source('/classic.mp4', StreamFormat.mp4),
    );
    final next = events.whereType<VideoChanged>().last;
    expect(next.generation, film);
    expect(next.video.codec, VideoEncoding.mpeg4);
    expect(next.video.width, 640);
    expect(next.video.height, 480);
    expect(next.video.fps, closeTo(30000 / 1001, 0.001));
    expect(fixtures.requests.where((p) => p == '/classic.mp4'), hasLength(1));
  });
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
      final diagnostic = MpvDiagnostics();
      final player = createMpvPlayer(
        fixtures.policy,
        silent: true,
        diagnostics: diagnostic,
      );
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
      expect(diagnostic.refusal, MediaRefusal.tls);
      expect(count, 0);
      await expectLater(
        player.open(
          MediaKind.live,
          (_) async => MediaSource(
            Uri.http('127.0.0.1:${server.port}', '/private'),
            StreamFormat.transportStream,
          ),
        ),
        throwsA(PlayerFailure.refused),
      );
      expect(diagnostic.refusal, MediaRefusal.localPolicy);
      expect(count, 0);
    },
  );

  test('media destinations reject local and special IPv4 and IPv6 answers', () {
    for (final literal in [
      '0.0.0.0',
      '10.0.0.1',
      '127.0.0.1',
      '192.168.1.1',
      '100.64.0.1',
      '172.31.255.255',
      '169.254.169.254',
      '198.18.0.1',
      '192.0.2.2',
      '224.0.0.1',
      '255.255.255.255',
      '::',
      '::1',
      'fe80::1',
      'fd00::1',
      '::ffff:127.0.0.1',
      '2002::1',
      '2001:db8::1',
      '64:ff9b::1',
    ]) {
      expect(publicMediaAddress(InternetAddress(literal)), isFalse);
    }
  });

  test(
    'only interactive movies follow a checked handoff with a pinned socket',
    () async {
      final host = InternetAddress.fromRawAddress(
        Uint8List.fromList([93, 184, 216, 34]),
      ).address;
      final only = _LoopbackOnly(host, fixtures.server.port);
      final target = fixtures.address('/movie.mkv').replace(host: host);
      fixtures.redirects['/handoff'] = target.toString();
      final start = fixtures.address('/handoff');
      expect(fixtures.policy.isMediaCandidate(start, target), isFalse);
      expect(
        fixtures.policy.isMediaCandidate(
          start,
          target.replace(scheme: 'https'),
        ),
        isTrue,
      );
      final strict = create();
      addTearDown(strict.dispose);
      await IOOverrides.runWithIOOverrides(() async {
        for (final format in StreamFormat.values) {
          await expectLater(
            strict.open(
              MediaKind.onDemand,
              (_) async =>
                  MediaSource(start, format, permitsHandoff: (_) => true),
            ),
            throwsA(PlayerFailure.refused),
          );
        }
        for (final format in [StreamFormat.mp4, StreamFormat.mkv]) {
          await expectLater(
            strict.open(
              MediaKind.live,
              (_) async =>
                  MediaSource(start, format, permitsHandoff: (_) => true),
            ),
            throwsA(PlayerFailure.refused),
          );
        }
      }, only);
      expect(only.pinned, 0);
      final player = createMpvPlayer(
        OriginPolicy(
          consentedHttp: [
            start,
            target,
            target.replace(host: '127.0.0.2'),
            target.replace(host: '192.168.0.1'),
          ],
        ),
        silent: true,
      );
      addTearDown(player.dispose);
      await IOOverrides.runWithIOOverrides(() async {
        await expectLater(
          player.open(
            MediaKind.onDemand,
            (_) async => MediaSource(start, StreamFormat.mkv),
          ),
          throwsA(PlayerFailure.refused),
        );
        expect(only.pinned, 0);
        for (final blocked in [
          target.replace(path: '/echo'),
          target.replace(query: 'key=value'),
          target.replace(host: '127.0.0.2'),
          target.replace(host: '192.168.0.1'),
          target.replace(userInfo: 'test'),
          target.replace(fragment: 'bad'),
        ]) {
          fixtures.redirects['/handoff'] = blocked.toString();
          await expectLater(
            player.open(
              MediaKind.onDemand,
              (_) async => MediaSource(
                start,
                StreamFormat.mkv,
                permitsHandoff: (uri) => !uri.path.contains('echo'),
              ),
            ),
            throwsA(PlayerFailure.refused),
          );
        }
        expect(only.pinned, 0);
        fixtures.redirects['/handoff'] = target
            .replace(path: '/third')
            .toString();
        fixtures.redirects['/third'] = start.toString();
        await expectLater(
          player.open(
            MediaKind.onDemand,
            (_) async => MediaSource(
              start,
              StreamFormat.mkv,
              permitsHandoff: (_) => true,
            ),
          ),
          throwsA(PlayerFailure.refused),
        );
        expect(only.pinned, 1);
        fixtures.redirects['/handoff'] = target.toString();
        await player.open(
          MediaKind.onDemand,
          (_) async =>
              MediaSource(start, StreamFormat.mkv, permitsHandoff: (_) => true),
        );
        expect(only.pinned, greaterThan(1));
        player.stop();
      }, only);
      expect(
        fixtures.policy.isMediaCandidate(
          start.replace(scheme: 'https'),
          target,
        ),
        isFalse,
      );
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
