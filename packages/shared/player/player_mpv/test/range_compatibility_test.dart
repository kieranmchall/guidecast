import 'dart:io';

import 'package:network_core/network_core.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:test/test.dart';

const _public = '2606:4700:4700::1111';

// All connection attempts are confined to the loopback fixture, including
// attempts to use a forbidden host or port. Count before accepting any pin.
final class _Local extends IOOverrides {
  _Local(this.provider, this.image);
  final int provider, image;
  final pins = <int>[];
  @override
  Future<ConnectionTask<Socket>> socketStartConnect(
    dynamic address,
    int port, {
    dynamic sourceAddress,
    int sourcePort = 0,
  }) {
    final local = InternetAddress.loopbackIPv4;
    if (port == provider && address.toString() == local.address) {
      return super.socketStartConnect(local, provider);
    }
    pins.add(port);
    if (address is! InternetAddress ||
        address.address != _public ||
        !{8443, 9443}.contains(port)) {
      throw StateError('Unexpected destination');
    }
    return super.socketStartConnect(local, image);
  }
}

void main() {
  late Directory directory;
  late SecurityContext context;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('guidecast_range_');
    addTearDown(() => directory.delete(recursive: true));
    final key = '${directory.path}/fixture.key';
    final cert = '${directory.path}/fixture.pem';
    final config = File('${directory.path}/fixture.cnf');
    await config.writeAsString('''
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=fixture.invalid
[ext]
subjectAltName=IP:$_public
basicConstraints=critical,CA:TRUE
''');
    final generated = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-days',
      '1',
      '-config',
      config.path,
      '-keyout',
      key,
      '-out',
      cert,
    ]);
    expect(generated.exitCode, 0);
    context = SecurityContext()
      ..useCertificateChain(cert)
      ..usePrivateKey(key);
    // Only this synthetic test isolate trusts the one-day fixture certificate.
    // The production TLS verifier still checks the address in its SAN.
    SecurityContext.defaultContext.setTrustedCertificates(cert);
    for (final ext in ['mp4', 'mkv']) {
      final video = await Process.run('ffmpeg', [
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
        'fixture.$ext',
      ], workingDirectory: directory.path);
      expect(video.exitCode, 0);
    }
  });
  for (final mode in [
    'mp4',
    'mkv',
    'weak',
    'wrong',
    'private',
    'privileged',
    'denied',
  ]) {
    test('a provider-issued secure port change during seek — $mode', () async {
      final provider = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => provider.close(force: true));
      final media = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        context,
      );
      addTearDown(() => media.close(force: true));
      final local = _Local(provider.port, media.port);
      final start = Uri.http('127.0.0.1:${provider.port}', '/synthetic/login');
      final opening = Uri.parse('https://[$_public]:8443/file');
      final replacement = opening.replace(
        port: mode == 'privileged' ? 22 : 9443,
        host: mode == 'private' ? '::1' : _public,
      );
      final player = createMpvPlayer(
        OriginPolicy(consentedHttp: [start]),
        silent: true,
      );
      addTearDown(player.dispose);
      final ext = mode == 'mkv' ? 'mkv' : 'mp4';
      final file = File('${directory.path}/fixture.$ext');
      final length = await file.length();
      var seeking = false, opens = 0, replacements = 0;
      provider.listen((request) async {
        expect(request.uri.path, start.path);
        if (request.headers['range'] == null) opens++;
        request.response
          ..statusCode = 302
          ..headers.set('set-cookie', 'marker=private')
          ..headers.set(
            'location',
            (seeking ? replacement : opening).toString(),
          );
        await request.response.close();
      });
      media.listen((request) async {
        expect(request.uri.path, '/file');
        expect(request.uri.hasQuery, isFalse);
        for (final header in [
          'cookie',
          'authorization',
          'referer',
          'if-range',
        ]) {
          expect(request.headers[header], isNull);
        }
        final changed = request.headers.port == 9443;
        if (changed) replacements++;
        final response = request.response;
        final range = request.headers.value('range')!;
        final offset = int.parse(range.substring(6, range.length - 1));
        try {
          if (changed && mode == 'denied') {
            response.statusCode = 403;
          } else {
            response
              ..statusCode = 206
              ..headers.set(
                'etag',
                mode == 'weak'
                    ? 'W/"test"'
                    : changed && mode == 'wrong'
                    ? '"other"'
                    : '"test"',
              )
              ..headers.set(
                'content-range',
                'bytes $offset-${length - 1}/$length',
              )
              ..contentLength = length - offset;
            await response.addStream(
              file.openRead(offset).asyncMap((bytes) async {
                await Future<void>.delayed(const Duration(milliseconds: 28));
                return bytes;
              }),
            );
          }
          await response.close();
        } on IOException {
          // The player closes the previous response before each range.
        }
      });
      await IOOverrides.runWithIOOverrides(() async {
        final generation = await player.open(
          MediaKind.onDemand,
          (tune) async => MediaSource(
            start,
            ext == 'mp4' ? StreamFormat.mp4 : StreamFormat.mkv,
            permitsHandoff: (target) => tune.active && target.path == '/file',
          ),
        );
        final result = player.events.firstWhere(
          (e) =>
              e is PlaybackFailed ||
              e is PositionChanged && e.position.inMilliseconds > 17200,
        );
        seeking = true;
        player.seek(const Duration(seconds: 17));
        final event = await result.timeout(const Duration(seconds: 10));
        expect(event.generation, generation);
        expect(opens, 1);
        expect(local.pins.first, 8443);
        if (mode == 'mp4' || mode == 'mkv') {
          expect(event, isA<PositionChanged>());
          expect(replacements, greaterThan(0));
        } else {
          final failure = event as PlaybackFailed;
          expect(failure.inputProblem?.operation, InputOperation.range);
          expect(failure.inputProblem?.stage, InputStage.response);
          expect(failure.inputProblem?.cause, switch (mode) {
            'wrong' => InputCause.representation,
            'denied' => InputCause.denied,
            'private' => InputCause.hostChange,
            _ => InputCause.portChange,
          });
          final refused = mode != 'wrong' && mode != 'denied';
          expect(replacements, refused ? 0 : 1);
          if (refused) expect(local.pins, everyElement(8443));
        }
        player.stop();
      }, local);
    });
  }
}
