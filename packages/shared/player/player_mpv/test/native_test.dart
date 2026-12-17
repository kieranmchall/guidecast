import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:network_core/network_core.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/src/destination.dart';
import 'package:player_mpv/src/unsupported.dart';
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

  group('incompatible live input', () {
    late HttpServer server;
    late Uri address;
    late PlayerEngine player;
    late MpvDiagnostics diagnostics;
    late List<String> requests;
    late Object reply;
    late bool refresh;
    late String segment;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      address = Uri.http('127.0.0.1:${server.port}', '/marker');
      diagnostics = MpvDiagnostics();
      player = createMpvPlayer(
        OriginPolicy(consentedHttp: [address]),
        silent: true,
        diagnostics: diagnostics,
      );
      addTearDown(player.dispose);
      requests = [];
      refresh = false;
      segment = 'part0.ts';
      server.listen((request) async {
        requests.add(request.uri.path);
        final response = request.response;
        try {
          if (request.uri.path == '/part.ts') {
            await response.addStream(
              File('${fixtures.directory.path}/$segment').openRead(),
            );
          } else if (refresh && requests.length == 1) {
            response.write(
              '#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:2,\npart.ts\n',
            );
          } else if (reply case final int status) {
            response.statusCode = status;
          } else if (reply case final List<int> bytes) {
            response.add(bytes);
          } else {
            response.write(reply);
          }
          await response.close();
        } on IOException {
          // The player closes rejected and oversized responses.
        }
      });
    });

    Future<void> check(
      String code, {
      StreamFormat format = StreamFormat.hls,
      PlayerFailure expected = PlayerFailure.unsupported,
    }) async {
      final failure = player.events
          .where((event) => event is PlaybackFailed)
          .cast<PlaybackFailed>()
          .first;
      late Tune opening;
      try {
        await player.open(MediaKind.live, (tune) async {
          opening = tune;
          return MediaSource(address, format);
        });
      } on PlayerFailure catch (error) {
        // A refresh may fail after playback started, when only the event fires.
        expect(error, expected);
        expect(opening.unsupported?.result, 'unsupported.$code');
      }
      final event = await failure.timeout(const Duration(seconds: 5));
      expect(event.failure, expected);
      expect(event.unsupported, same(opening.unsupported));
      expect(event.unsupported?.result, 'unsupported.$code');
      expect(diagnostics.unsupportedResult, 'unsupported.$code');
      expect(diagnostics.unsupportedResult, isNot(contains('marker')));
      expect(diagnostics.refusal, isNull);
      expect(requests, [
        '/marker',
        if (refresh || expected == PlayerFailure.decode) '/part.ts',
        if (refresh) '/marker',
      ]);
    }

    for (final status in [404, 415]) {
      test('initial HLS HTTP $status', () async {
        reply = status;
        await check('hls.open.response.http$status');
        await expectLater(
          player.open(MediaKind.live, (_) async => throw PlayerFailure.refused),
          throwsA(PlayerFailure.refused),
        );
        expect(diagnostics.unsupportedResult, isNull);
        expect(requests, ['/marker']);
      });
      test('initial TS HTTP $status', () async {
        reply = status;
        await check(
          'ts.open.response.http$status',
          format: StreamFormat.transportStream,
        );
      });
      test('refreshed HLS HTTP $status', () async {
        reply = status;
        refresh = true;
        await check('hls.refresh.response.http$status');
      });
    }

    test('native frame limit preserves the existing decode event', () async {
      segment = 'wide.ts';
      final generated = await Process.run('ffmpeg', [
        '-loglevel',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc2=size=8256x32:rate=24:duration=1',
        '-c:v',
        'mpeg2video',
        '-f',
        'mpegts',
        segment,
      ], workingDirectory: fixtures.directory.path);
      expect(generated.exitCode, 0);
      reply = '#EXTM3U\n#EXTINF:1,\npart.ts\n#EXT-X-ENDLIST\n';
      await check(
        'hls.player.render.frameLimit',
        expected: PlayerFailure.decode,
      );
    });
    test('non-UTF8 manifest', () async {
      reply = [255, 254];
      await check('hls.open.manifest.invalidEncoding');
    });
    test('oversized manifest', () async {
      reply = Uint8List(1024 * 1024 + 1);
      await check('hls.open.manifest.oversized');
    });
    test('new unrecognised feature during refresh', () async {
      reply = '#EXTM3U\n#EXT-X-marker:marker\n';
      refresh = true;
      await check('hls.refresh.manifest.unknownFeature');
    });
    for (final (index, (body, code)) in [
      ('marker', 'invalidHeader'),
      ('#EXTM3U\n', 'empty'),
      ('#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:marker', 'invalidSequence'),
      ('#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:-1', 'invalidSequence'),
      ('#EXTM3U\n#EXT-X-TARGETDURATION:marker', 'invalidTargetDuration'),
      ('#EXTM3U\n#EXT-X-TARGETDURATION:0', 'invalidTargetDuration'),
      ('#EXTM3U\n#EXT-X-TARGETDURATION:121', 'targetLimit'),
      ('#EXTM3U\npart.ts', 'missingDuration'),
      ('#EXTM3U\n#EXTINF:1,', 'missingSegment'),
      ('#EXTM3U\n#EXTINF:1,\n#EXTINF:1,', 'missingSegment'),
      ('#EXTM3U\n#EXT-X-ENDLIST\npart.ts', 'afterEnd'),
      ('#EXTM3U\n#EXT-X-STREAM-INF:marker', 'masterPlaylist'),
      ('#EXTM3U\n#EXT-X-MEDIA:marker', 'alternateRendition'),
      ('#EXTM3U\n#EXT-X-KEY:URI="marker"', 'key'),
      ('#EXTM3U\n#EXT-X-BYTERANGE:marker', 'byteRange'),
      ('#EXTM3U\n#EXT-X-DISCONTINUITY', 'discontinuity'),
      ('#EXTM3U\n#EXT-X-MAP:marker', 'initMap'),
      ('#EXTM3U\n#EXTINF:2,\npart.ts\n#EXT-X-marker', 'unknownFeature'),
    ].indexed) {
      test('manifest $index $code', () async {
        reply = body;
        await check('hls.open.manifest.$code');
      });
    }
  });

  test('player limits report only fixed causes at unchanged boundaries', () {
    String? result(UnsupportedCause? cause) => cause == null
        ? null
        : UnsupportedMedia(
            StreamFormat.hls,
            UnsupportedOperation.player,
            cause,
          ).result;
    expect(result(UnsupportedChecks.tracks(256)), isNull);
    expect(
      result(UnsupportedChecks.tracks(257)),
      'unsupported.hls.player.tracks.trackLimit',
    );
    expect(result(UnsupportedChecks.frame(4096, 2160)), isNull);
    expect(result(UnsupportedChecks.frame(8192, 32)), isNull);
    for (final (width, height) in [(4096, 2161), (8193, 32), (32, 8193)]) {
      expect(
        result(UnsupportedChecks.frame(width, height)),
        'unsupported.hls.player.render.frameLimit',
      );
    }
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
