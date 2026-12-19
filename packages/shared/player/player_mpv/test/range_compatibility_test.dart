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
    final root = '${directory.path}/root.pem';
    final rootKey = '${directory.path}/root.key';
    final key = '${directory.path}/server.key';
    final cert = '${directory.path}/server.pem';
    final request = '${directory.path}/server.csr';
    final config = File('${directory.path}/fixture.cnf');
    await config.writeAsString('''
[req]
distinguished_name=dn
prompt=no
[dn]
CN=fixture.invalid
[root]
basicConstraints=critical,CA:TRUE,pathlen:0
keyUsage=critical,keyCertSign,cRLSign
subjectKeyIdentifier=hash
[server]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:$_public
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid
''');
    Future<void> generate(List<String> args) async {
      final result = await Process.run('openssl', args);
      expect(result.exitCode, 0);
    }

    // macOS validates the leaf's purpose separately from trust in the issuer.
    // Trust only the test root in this isolate, with no verifier override.
    final req = [
      'req',
      '-newkey',
      'rsa:2048',
      '-sha256',
      '-nodes',
      '-config',
      config.path,
    ];
    await generate([
      ...req,
      '-x509',
      '-days',
      '2',
      '-extensions',
      'root',
      '-subj',
      '/CN=Guidecast test issuer',
      '-keyout',
      rootKey,
      '-out',
      root,
    ]);
    await generate([...req, '-new', '-keyout', key, '-out', request]);
    await generate([
      'x509',
      '-req',
      '-sha256',
      '-days',
      '1',
      '-in',
      request,
      '-CA',
      root,
      '-CAkey',
      rootKey,
      '-set_serial',
      '2',
      '-extfile',
      config.path,
      '-extensions',
      'server',
      '-out',
      cert,
    ]);
    context = SecurityContext()
      ..useCertificateChain(cert)
      ..usePrivateKey(key);
    SecurityContext.defaultContext.setTrustedCertificates(root);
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
    'missing',
    'unsatisfied',
    'backoff',
    'private',
    'privileged',
    'denied',
    'legal',
    'busy',
    'busyBackoff',
    'timeout',
    'timeoutBackoff',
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
          if (changed &&
              [
                'denied',
                'legal',
                'busy',
                'busyBackoff',
                'timeout',
                'timeoutBackoff',
              ].contains(mode)) {
            response.statusCode = switch (mode) {
              'denied' => 403,
              'legal' => 451,
              'timeout' || 'timeoutBackoff' => 408,
              _ => 503,
            };
            if (mode.endsWith('Backoff'))
              response.headers.set('retry-after', '60');
          } else if (changed && (mode == 'unsatisfied' || mode == 'backoff')) {
            response.statusCode = 416;
            response.headers.set('content-range', 'bytes */$length');
            if (mode == 'backoff') response.headers.set('retry-after', '60');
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
            if (changed && mode == 'missing')
              response.headers.removeAll('etag');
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
            'denied' || 'legal' => InputCause.denied,
            'busy' => InputCause.server,
            'timeout' => InputCause.interrupted,
            'private' => InputCause.address,
            'missing' => InputCause.missingValidator,
            'unsatisfied' => InputCause.unsatisfiedRange,
            'backoff' ||
            'busyBackoff' ||
            'timeoutBackoff' => InputCause.backoff,
            _ => InputCause.portChange,
          });
          if ([
            'unsatisfied',
            'denied',
            'legal',
            'busy',
            'timeout',
          ].contains(mode))
            expect(failure.failure, PlayerFailure.serverRejected);
          if (mode == 'backoff' || mode.endsWith('Backoff'))
            expect(failure.failure, PlayerFailure.providerLimit);
          final refused = ['weak', 'private', 'privileged'].contains(mode);
          expect(replacements, refused ? 0 : 1);
          if (refused) expect(local.pins, everyElement(8443));
        }
        player.stop();
      }, local);
    });
  }
}
