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
  _LoopbackOnly(this.host, this.port, [this.alternate]);
  final String? alternate;
  int alternatePins = 0;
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
    } else if (address is InternetAddress && address.address == alternate) {
      alternatePins++;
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
  for (final format in [StreamFormat.mp4, StreamFormat.mkv]) {
    test(
      'on-demand ${format.name} reports media duration and seeks near a saved checkpoint',
      () async {
        final player = create();
        addTearDown(player.dispose);
        final samples = player.events
            .where((event) => event is PositionChanged)
            .cast<PositionChanged>();
        final first = samples.firstWhere((event) => event.duration != null);
        final generation = await player.open(
          MediaKind.onDemand,
          fixtures.source('/movie.${format.name}', format),
        );
        final opened = await first.timeout(const Duration(seconds: 5));
        expect(opened.duration!.inMilliseconds, closeTo(12000, 500));
        const resume = Duration(seconds: 8);
        final sought = samples.firstWhere(
          (event) => event.position >= resume - const Duration(seconds: 1),
        );
        player.seek(resume);
        final observed = await sought.timeout(const Duration(seconds: 5));
        expect(observed.generation, generation);
        expect(
          (observed.position - resume).abs(),
          lessThan(const Duration(seconds: 1)),
        );
      },
    );
  }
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
      final player = create();
      addTearDown(player.dispose);
      await IOOverrides.runWithIOOverrides(() async {
        for (final format in StreamFormat.values) {
          final file = format == StreamFormat.mp4 || format == StreamFormat.mkv;
          await expectLater(
            player.open(
              file ? MediaKind.live : MediaKind.onDemand,
              (_) async =>
                  MediaSource(start, format, permitsHandoff: (_) => true),
            ),
            throwsA(PlayerFailure.refused),
          );
          if (file) {
            await expectLater(
              player.open(
                MediaKind.onDemand,
                (_) async => MediaSource(start, format),
              ),
              throwsA(PlayerFailure.refused),
            );
          }
        }
        expect(only.pinned, 0);
        for (final blocked in [
          target.replace(path: '/echo'),
          target.replace(path: '/double//segment'),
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
            throwsA(PlayerFailure.redirectBlocked),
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
          throwsA(PlayerFailure.redirectBlocked),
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
          interactivePlayback: true,
        ),
        isFalse,
      );
    },
  );

  test('delegated files reject inconsistent ranges and keep sequential playback without support', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final start = Uri.http('127.0.0.1:${server.port}', '/open');
    final target = start.replace(
      host: InternetAddress.fromRawAddress(
        Uint8List.fromList([93, 184, 216, 34]),
      ).address,
      path: '/media',
    );
    final file = File('${fixtures.directory.path}/movie.mp4');
    final size = await file.length();
    final only = _LoopbackOnly(target.host, server.port);
    final player = createMpvPlayer(
      OriginPolicy(consentedHttp: [start]),
      silent: true,
    );
    addTearDown(player.dispose);
    var mediaRequests = 0;
    late String mode;
    server.listen((request) async {
      final response = request.response;
      try {
        if (request.uri.path == '/open') {
          expect(request.headers.value('range'), isNull);
          response.statusCode = 302;
          response.headers.set('location', target.toString());
        } else {
          mediaRequests++;
          expect(request.headers.value('range'), 'bytes=0-');
          switch (mode) {
            case 'timeout':
            case 'timeoutBackoff':
              response.statusCode = 408;
              if (mode == 'timeoutBackoff')
                response.headers.set('retry-after', '60');
            case 'ignored':
            case 'unknown':
            case 'advertised':
              if (mode != 'unknown') response.contentLength = size;
              if (mode != 'ignored')
                response.headers.set('accept-ranges', 'BYTES');
              await response.addStream(file.openRead());
            case 'short':
            case 'overlong':
            case 'compressed':
              response.statusCode = 206;
              response.headers.set('content-range', 'bytes 0-1/2');
              if (mode == 'compressed')
                response.headers.set('content-encoding', 'gzip');
              response.add(
                List.filled(
                  mode == 'short'
                      ? 1
                      : mode == 'overlong'
                      ? 3
                      : 2,
                  0,
                ),
              );
            default:
              response.statusCode = 206;
              response.headers.set('content-range', mode);
              response.contentLength = 1;
              response.add([0]);
          }
        }
        await response.close();
      } on IOException {
        // Cancellation closes the active response.
      }
    });

    await IOOverrides.runWithIOOverrides(() async {
      Future<int> open() => player.open(
        MediaKind.onDemand,
        (_) async => MediaSource(
          start,
          StreamFormat.mp4,
          permitsHandoff: (uri) => uri == target,
        ),
      );
      for (final (scenario, failure, cause) in [
        ('timeout', PlayerFailure.serverRejected, InputCause.interrupted),
        ('timeoutBackoff', PlayerFailure.providerLimit, InputCause.backoff),
      ]) {
        mode = scenario;
        mediaRequests = 0;
        final event = player.events.firstWhere((e) => e is PlaybackFailed);
        await expectLater(open(), throwsA(failure));
        expect((await event as PlaybackFailed).inputProblem, (
          operation: InputOperation.open,
          stage: InputStage.response,
          cause: cause,
        ));
        expect(mediaRequests, 1);
      }
      for (final invalid in [
        'bytes 1-1/2',
        'bytes 0-0/2',
        'bytes 0-0/*',
        'bytes 0-1/2',
        'items 0-0/1',
        'short',
        'overlong',
        'compressed',
      ]) {
        mode = invalid;
        mediaRequests = 0;
        await expectLater(open(), throwsA(PlayerFailure.transport));
        expect(mediaRequests, 1);
      }
      for (final response in ['ignored', 'unknown', 'advertised']) {
        mode = response;
        mediaRequests = 0;
        final tracks = player.events.firstWhere((e) => e is TracksChanged);
        await open();
        expect(
          (await tracks as TracksChanged).capabilities.seek,
          mode == 'advertised',
        );
        if (mode != 'advertised') {
          expect(
            () => player.seek(const Duration(seconds: 1)),
            throwsA(PlayerFailure.unsupported),
          );
        }
        player.stop();
        expect(mediaRequests, 1);
      }
    }, only);
  });

  group('provider reselects media during a seek', () {
    setUpAll(() async {
      for (final ext in ['mp4', 'mkv']) {
        final generated = await Process.run('ffmpeg', [
          '-loglevel',
          'error',
          '-f',
          'lavfi',
          '-i',
          'testsrc2=size=512x288:rate=24:duration=22',
          '-c:v',
          'mpeg4',
          '-q:v',
          '4',
          if (ext == 'mp4') ...['-movflags', '+faststart'],
          'seek.$ext',
        ], workingDirectory: fixtures.directory.path);
        expect(generated.exitCode, 0);
      }
    });

    for (final mode in [
      'mp4',
      'mkv',
      'direct',
      'directWrongTag',
      'directLaterWrongTag',
      'directIndirect',
      'indirect',
      'port',
      'scheme',
      'private',
      'echo',
      'query',
      'revoked',
      'onward',
      'wrongTotal',
      'wrongTag',
      'wrongTag200',
      'opaque',
      'opaqueMismatch',
      'ignored',
    ]) {
      test(mode, () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final start = Uri.http('127.0.0.1:${server.port}', '/synthetic/login');
        Uri media(int end) => start.replace(
          host: InternetAddress.fromRawAddress(
            Uint8List.fromList([93, 184, 216, end]),
          ).address,
          path: '/anonymous',
        );
        final initial = media(34), alternate = media(35);
        final only = _LoopbackOnly(initial.host, server.port, alternate.host);
        final policy = OriginPolicy(consentedHttp: [start]);
        final player = createMpvPlayer(policy, silent: true);
        addTearDown(player.dispose);
        final ext = mode == 'mkv' ? 'mkv' : 'mp4';
        final file = File('${fixtures.directory.path}/seek.$ext');
        final size = await file.length();
        var seeking = false, allowed = true, later = false;
        var starts = 0, rangeRequests = 0, alternateReads = 0;
        server.listen((request) async {
          final response = request.response;
          final range = request.headers.value('range');
          final host = request.headers.host;
          void redirect(Uri target) {
            response.statusCode = 302;
            response.headers.set('location', target.toString());
          }

          try {
            if (host == start.host) {
              response.headers.set('set-cookie', 'session=synthetic');
              if (mode.startsWith('direct') && range == null) {
                starts++;
                response.headers.set('accept-ranges', 'bytes');
                response.headers.set('etag', '"same"');
                response.contentLength = size;
                await response.addStream(
                  file.openRead().asyncMap((part) async {
                    await Future<void>.delayed(
                      const Duration(milliseconds: 28),
                    );
                    return part;
                  }),
                );
              } else if (!seeking || range == null) {
                if (range == null) starts++;
                redirect(initial);
              } else {
                if (request.uri.path == start.path) rangeRequests++;
                if (mode == 'revoked') allowed = false;
                redirect(switch (mode) {
                  'indirect' || 'directIndirect'
                      when request.uri.path == start.path =>
                    start.replace(path: '/other'),
                  'port' => alternate.replace(port: 1),
                  'scheme' => alternate.replace(scheme: 'https'),
                  'private' => alternate.replace(host: '127.0.0.2'),
                  'echo' => alternate.replace(path: '/synthetic'),
                  'query' => alternate.replace(query: 'ticket=synthetic'),
                  _ => alternate,
                });
              }
            } else {
              final changed = host == alternate.host;
              if (changed) alternateReads++;
              expect(request.uri.path, '/anonymous');
              expect(request.uri.hasQuery, isFalse);
              for (final header in [
                'cookie',
                'authorization',
                'referer',
                'if-range',
              ]) {
                expect(request.headers[header], isNull);
              }
              final offset = int.parse(range!.substring(6, range.length - 1));
              if (changed) expect(offset, greaterThan(0));
              if (mode == 'onward' && changed) {
                redirect(initial);
              } else {
                final bytes = file.openRead(offset).asyncMap((part) async {
                  await Future<void>.delayed(const Duration(milliseconds: 28));
                  return part;
                });
                if (mode.startsWith('opaque')) {
                  // HttpServer only writes ASCII field values. Emit an RFC
                  // 9110 opaque validator as octets on this loopback socket.
                  final socket = await response.detachSocket(
                    writeHeaders: false,
                  );
                  try {
                    final tag = changed && mode == 'opaqueMismatch'
                        ? '"tag\x80\xfe"'
                        : '"tag\x80\xff"';
                    socket.add(
                      ('HTTP/1.1 206 Partial Content\r\n'
                              'Connection: close\r\nETag: $tag\r\n'
                              'Content-Range: bytes $offset-${size - 1}/$size\r\n'
                              'Content-Length: ${size - offset}\r\n\r\n')
                          .codeUnits,
                    );
                    await socket.addStream(bytes);
                    await socket.flush();
                  } finally {
                    socket.destroy();
                  }
                  return;
                }
                final total = changed && mode == 'wrongTotal' ? size + 1 : size;
                response.statusCode = changed && mode == 'ignored' ? 200 : 206;
                response.headers.set(
                  'etag',
                  changed &&
                          (mode.startsWith('wrongTag') ||
                              mode == 'directWrongTag' ||
                              later && mode == 'directLaterWrongTag')
                      ? '"other"'
                      : '"same"',
                );
                response.headers.set(
                  'content-range',
                  'bytes $offset-${total - 1}/$total',
                );
                if (mode == 'wrongTag200' && offset == 0) {
                  response.statusCode = 200;
                  response.headers.removeAll('content-range');
                  response.headers.set('accept-ranges', 'bytes');
                }
                response.contentLength = size - offset;
                await response.addStream(bytes);
              }
            }
            await response.close();
          } on IOException {
            // Seeking cancels the preceding response.
          }
        });
        await IOOverrides.runWithIOOverrides(() async {
          final generation = await player.open(
            MediaKind.onDemand,
            (tune) async => MediaSource(
              start,
              ext == 'mkv' ? StreamFormat.mkv : StreamFormat.mp4,
              permitsHandoff: (target) =>
                  tune.active && allowed && !target.path.contains('synthetic'),
            ),
          );
          final outcome = player.events.firstWhere(
            (e) =>
                e is PlaybackFailed ||
                e is PositionChanged && e.position.inMilliseconds > 17200,
          );
          seeking = true;
          player.seek(const Duration(seconds: 17));
          final result = await outcome.timeout(const Duration(seconds: 8));
          expect(result.generation, generation);
          if ([
            'mp4',
            'mkv',
            'direct',
            'directLaterWrongTag',
            'opaque',
          ].contains(mode)) {
            expect(result, isA<PositionChanged>());
            expect(alternateReads, greaterThan(0));
            if (mode == 'mp4' || mode == 'directLaterWrongTag') {
              later = true;
              final prior = alternateReads;
              final again = player.events.firstWhere(
                (e) =>
                    e is PlaybackFailed ||
                    e is PositionChanged &&
                        e.position.inMilliseconds > 9200 &&
                        e.position.inSeconds < 12,
              );
              player.seek(const Duration(seconds: 9));
              final repeated = await again.timeout(const Duration(seconds: 8));
              if (mode == 'directLaterWrongTag') {
                expect(
                  (repeated as PlaybackFailed).failure,
                  PlayerFailure.transport,
                );
              } else {
                expect(repeated, isA<PositionChanged>());
              }
              expect(alternateReads, greaterThan(prior));
            }
          } else {
            final dataError = [
              'wrongTotal',
              'directWrongTag',
              'wrongTag',
              'wrongTag200',
              'opaqueMismatch',
              'ignored',
            ].contains(mode);
            expect(
              (result as PlaybackFailed).failure,
              dataError
                  ? PlayerFailure.transport
                  : PlayerFailure.redirectBlocked,
            );
            final cause = switch (mode) {
              'opaqueMismatch' => InputCause.representation,
              'echo' || 'query' => InputCause.unsafe,
              'private' => InputCause.address,
              'scheme' => InputCause.schemeChange,
              'port' => InputCause.portChange,
              _ => null,
            };
            if (cause != null) {
              expect(result.inputProblem?.cause, cause);
              expect(result.inputProblem?.operation, InputOperation.range);
              expect(result.inputProblem?.stage, InputStage.response);
            }
            expect(rangeRequests, 1);
            expect(alternateReads, dataError || mode == 'onward' ? 1 : 0);
          }
          expect(only.alternatePins, alternateReads);
          expect(policy.allows(alternate), isFalse);
          expect(starts, 1);
          player.stop();
        }, only);
      });
    }
  });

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
      ('#EXTM3U\n#EXT-X-ALLOW-CACHE:maybe', 'unknownFeature'),
      ('#EXTM3U\n#EXT-X-ALLOW-CACHE:YES:extra', 'unknownFeature'),
      ('#EXTM3U\n#EXT-X-ALLOW-CACHE-X:NO', 'unknownFeature'),
      ('#EXTM3U\n#EXT-X-ALLOW-CACHE:NO\n#EXT-X-KEY:URI="marker"', 'key'),
      ('#EXTM3U\n#EXT-X-STREAM-INF:marker', 'masterPlaylist'),
      ('#EXTM3U\n#EXT-X-MEDIA:marker', 'alternateRendition'),
      ('#EXTM3U\n#EXT-X-KEY:URI="marker"', 'key'),
      ('#EXTM3U\n#EXT-X-BYTERANGE:marker', 'byteRange'),
      ('#EXTM3U\n#EXT-X-DISCONTINUITY', 'discontinuity'),
      ('#EXTM3U\n#EXT-X-MAP:marker', 'initMap'),
      ('#EXTM3U\n#EXTINF:2,\npart.ts\n#EXT-X-marker', 'unknownFeature'),
      (
        '#EXTM3U\n#EXTINF:2,\npart.ts\n#EXT-X-PROGRAM-DATE-TIME-X:marker',
        'unknownFeature',
      ),
      (
        '#EXTM3U\n#EXTINF:2,\n#EXT-X-PROGRAM-DATE-TIME:2026-12-17T19:40:00Z\n'
            '# marker\npart.ts\n#EXT-X-KEY:URI="marker"',
        'key',
      ),
    ].indexed) {
      test('manifest $index $code', () async {
        reply = body;
        await check('hls.open.manifest.$code');
      });
    }
  });

  test('live deadline and native EOF retain distinct startup results', () {
    final startup = LiveStartup(StreamFormat.transportStream);
    expect(
      startup.deadline()?.result,
      'unsupported.ts.open.startup.startupTimeout',
    );
    startup.endOfInput(188);
    expect(startup.event(3)?.result, 'unsupported.ts.open.startup.earlyEnd');
    expect(
      startup.event(-1)?.result,
      'unsupported.ts.open.startup.playerError',
    );
    for (final event in [-2, 0, 1, 2, 4, 99]) {
      expect(startup.event(event), isNull);
    }
    startup.started();
    expect(startup.deadline(), isNull);
    expect(startup.event(3), isNull);
    expect(startup.event(-1), isNull);
  });

  test('confirmed empty live input takes precedence over native signals', () {
    final startup = LiveStartup(StreamFormat.transportStream)..endOfInput(0);
    for (final detail in [
      startup.event(3),
      startup.event(-1),
      startup.deadline(),
    ]) {
      expect(detail?.result, 'unsupported.ts.open.startup.emptyInput');
    }
    final hls = LiveStartup(StreamFormat.hls);
    expect(hls.event(3)?.result, 'unsupported.hls.open.startup.earlyEnd');
    expect(
      hls.deadline()?.result,
      'unsupported.hls.open.startup.startupTimeout',
    );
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
