import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:network_dio/src/transport.dart';
import 'package:network_testing/network_testing.dart';
import 'package:test/test.dart';

const sentinel = 'synthetic-secret-33';

Future<HttpServer> listen(void Function(HttpRequest request) handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen(handler);
  return server;
}

Uri origin(HttpServer server) => Uri.http('127.0.0.1:${server.port}', '/');

NetworkClient connect(HttpServer server, {NetworkLimits? limits}) {
  final client = createNetworkClient(
    OriginPolicy(consentedHttp: [origin(server)]),
    limits:
        limits ?? NetworkLimits(initialDelay: const Duration(milliseconds: 1)),
  );
  addTearDown(client.close);
  return client;
}

void main() {
  networkContract(() async {
    var count = 0;
    final server = await listen((request) {
      count++;
      final path = request.uri.path;
      final response = request.response;
      response.statusCode = switch (path) {
        '/retry' when count == 1 => 503,
        '/redirect' => 302,
        _ => int.tryParse(path.substring(1)) ?? 200,
      };
      if (path == '/redirect') response.headers.set('location', '/ok');
      response.headers.set(
        'x-echo',
        request.headers.value('x-example') ?? 'absent',
      );
      response.add([1, 2, 3]);
      unawaited(response.close());
    });
    return (
      client: connect(server),
      origin: origin(server),
      count: () => count,
    );
  });

  test('pool is reused and POST body is sent unchanged', () async {
    final ports = <int>{};
    final server = await listen((request) async {
      ports.add(request.connectionInfo!.remotePort);
      final data = await request.expand((chunk) => chunk).toList();
      request.response.add(data);
      await request.response.close();
    });
    final client = connect(server);
    for (final body in [
      [1, 2, 3],
      [4, 5],
    ]) {
      final result = await client
          .send(
            NetworkRequest(
              origin(server),
              method: NetworkMethod.post,
              body: body,
              headers: const {'content-type': 'application/octet-stream'},
            ),
          )
          .response;
      expect(await result.bytes.expand((data) => data).toList(), body);
    }
    expect(ports, hasLength(1));
  });

  test('unapproved direct destination and cross-origin redirect receive zero requests', () async {
    var denied = 0;
    var sent = 0;
    final other = await listen((request) {
      denied++;
      unawaited(request.response.close());
    });
    final server = await listen((request) {
      sent++;
      request.response.statusCode = 307;
      request.response.headers.set(
        'location',
        origin(other).resolve('/$sentinel').toString(),
      );
      unawaited(request.response.close());
    });
    final client = connect(server);
    final diagnostics = <String>[];
    await runZoned(
      () async {
        for (final url in [origin(other), origin(server)]) {
          final request = NetworkRequest(
            url.resolve('/$sentinel?q=$sentinel'),
            headers: const {'Authorization': sentinel},
          );
          diagnostics.add('$request ${request.headers}');
          try {
            await client.send(request).response;
            fail('expected refusal');
          } on NetworkFailure catch (error, stack) {
            expect(error, NetworkFailure.refused);
            diagnostics.add('$error $stack');
          }
        }
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => diagnostics.add(line),
      ),
    );
    expect(diagnostics.join(), isNot(contains(sentinel)));
    expect(denied, 0);
    expect(sent, 1);
  });

  test('same-origin redirects cannot loop indefinitely', () async {
    var count = 0;
    final server = await listen((request) {
      count++;
      request.response.statusCode = 302;
      request.response.headers.set('location', '/again');
      unawaited(request.response.close());
    });
    final client = connect(server, limits: NetworkLimits(maxRedirects: 2));
    await expectLater(
      client.send(NetworkRequest(origin(server))).response,
      throwsA(NetworkFailure.refused),
    );
    expect(count, 3);
  });

  test(
    'first XMLTV chunk is usable while the server is waiting, then cancel',
    () async {
      var count = 0;
      final server = await listen((request) async {
        count++;
        request.response.bufferOutput = false;
        request.response.write('<tv>');
        await request.response.flush();
      });
      final call = connect(server).send(NetworkRequest(origin(server)));
      final stream = StreamIterator(
        utf8.decoder.bind((await call.response).bytes),
      );
      expect(await stream.moveNext(), isTrue);
      expect(stream.current, '<tv>');
      call.cancel();
      await expectLater(stream.moveNext(), throwsA(NetworkFailure.cancelled));
      expect(count, 1);
    },
  );

  test('a truncated body fails once without a hidden restart or payload diagnostics', () async {
    var count = 0;
    final server = await listen((request) async {
      count++;
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket.write(
        'HTTP/1.1 200 OK\r\nContent-Length: 500\r\nX-Key: $sentinel\r\n\r\n$sentinel',
      );
      await socket.flush();
      await socket.close();
    });
    final response = await connect(server)
        .send(NetworkRequest(origin(server).resolve('/$sentinel')))
        .response;
    expect('$response ${response.headers}', isNot(contains(sentinel)));
    final bytes = <int>[];
    try {
      await response.bytes.forEach(bytes.addAll);
      fail('expected interruption');
    } on NetworkFailure catch (error, stack) {
      expect(error, NetworkFailure.interrupted);
      expect('$error $stack', isNot(contains(sentinel)));
    }
    expect(utf8.decode(bytes), sentinel);
    expect(count, 1);
  });

  for (final headersSent in [true, false]) {
    test('bounded timeout with headersSent=$headersSent', () async {
      var count = 0;
      final server = await listen((request) async {
        count++;
        if (headersSent) {
          request.response.bufferOutput = false;
          request.response.write('chunk');
          await request.response.flush();
        }
      });
      final client = connect(
        server,
        limits: NetworkLimits(
          read: const Duration(milliseconds: 300),
          initialDelay: const Duration(milliseconds: 1),
          maxRetries: 1,
        ),
      );
      final response = client.send(NetworkRequest(origin(server))).response;
      await expectLater(
        response.then((r) => r.bytes.drain<void>()),
        throwsA(NetworkFailure.timeout),
      );
      expect(count, headersSent ? 1 : 2);
    });
  }

  test('closing the client cancels an in-flight header wait', () async {
    final started = Completer<void>();
    final server = await listen((_) => started.complete());
    final client = connect(server);
    final call = client.send(NetworkRequest(origin(server)));
    await started.future;
    client.close();
    await expectLater(call.response, throwsA(NetworkFailure.closed));
  });

  test(
    'a closed loopback port produces only a sanitised offline error',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = connect(server);
      final request = NetworkRequest(origin(server).resolve('/$sentinel'));
      await server.close(force: true);
      await expectLater(
        client.send(request).response,
        throwsA(NetworkFailure.offline),
      );
    },
  );

  test(
    'system trust rejects a synthetic self-signed server before HTTP',
    () async {
      final dir = await Directory.systemTemp.createTemp('guidecast-tls-');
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
        '-addext',
        'subjectAltName=IP:127.0.0.1',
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
      final client = createNetworkClient(OriginPolicy());
      addTearDown(client.close);
      await expectLater(
        client
            .send(
              NetworkRequest(
                Uri.https('127.0.0.1:${server.port}', '/$sentinel'),
              ),
            )
            .response,
        throwsA(NetworkFailure.tls),
      );
      // An HTTP poster upgrade must still verify the requested hostname and
      // system trust. Only the injected socket routes to the loopback server.
      final start = await listen((request) {
        request.response.statusCode = 308;
        request.response.headers.set(
          'Location',
          'https://static.example.org/next.png',
        );
        unawaited(request.response.close());
      });
      final limits = NetworkLimits(maxRetries: 0);
      final ports = <int>[];
      final posters = ScopedNetworkClient(
        DioTransport(
          limits,
          resolve: (_) async => [InternetAddress('93.184.216.34')],
          connect: (_, port) {
            ports.add(port);
            return Socket.startConnect(
              InternetAddress.loopbackIPv4,
              port == 80 ? start.port : server.port,
            );
          },
        ),
        OriginPolicy(),
        limits,
      );
      addTearDown(posters.close);
      final poster = NetworkRequest.anonymousArtwork(
        Uri.parse('http://images.example.org/first.png'),
        poster: PosterAccess(
          provider: Uri.parse('https://source.example.org'),
          active: () => true,
          publicReference: (_) => true,
          containsCredential: (_) => false,
        ),
      );
      await expectLater(
        posters.send(poster).response,
        throwsA(NetworkFailure.tls),
      );
      for (final host in ['93.184.216.34', '[2606:4700:4700::1111]']) {
        final request = NetworkRequest.anonymousArtwork(
          Uri.parse('https://$host/next.png'),
          poster: poster.poster,
        );
        await expectLater(
          posters.send(request).response,
          throwsA(NetworkFailure.tls),
        );
      }
      expect(ports, [80, 443, 443, 443]);
      expect(count, 0);
    },
  );
}
