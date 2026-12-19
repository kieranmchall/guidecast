import 'dart:io';

import 'package:network_core/network_core.dart';
import 'package:network_dio/src/transport.dart';
import 'package:test/test.dart';

void main() {
  test('versioned artwork stays anonymous and pinned at every hop', () async {
    final local = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => local.close(force: true));
    final origin = Uri.https('source.invalid');
    final image = Uri.parse('http://static.example.org/v1.2/Test%20(2001).jpg');
    const moved = '//cdn.example.org/v1.3/Test%20(2001).jpg';
    var location = moved;
    final requests = <String>[];
    local.listen((request) async {
      requests.add(request.uri.path);
      for (final name in ['cookie', 'authorization', 'referer', 'origin']) {
        expect(request.headers[name], isNull);
      }
      final reply = request.response;
      if (request.uri.path == image.path) {
        reply.statusCode = 302;
        reply.headers.set('Location', location);
        reply.cookies.add(Cookie('example', 'marker'));
      } else {
        reply.add([42]);
      }
      await reply.close();
    });
    final limits = NetworkLimits();
    final pinned = InternetAddress('93.184.216.34');
    final resolved = <String>[];
    final client = ScopedNetworkClient(
      DioTransport(
        limits,
        resolve: (host) async {
          resolved.add(host);
          return [pinned];
        },
        connect: (answer, port) {
          expect(answer, same(pinned));
          expect(port, 80);
          return Socket.startConnect(InternetAddress.loopbackIPv4, local.port);
        },
      ),
      OriginPolicy(),
      limits,
    );
    addTearDown(client.close);
    NetworkCall load() => client.send(
      NetworkRequest.anonymousArtwork(
        image,
        poster: PosterAccess(
          provider: origin,
          active: () => true,
          publicReference: (_) => true,
          containsCredential: (value) => value.contains('echo'),
        ),
      ),
    );
    final success = await load().response;
    expect(await success.bytes.expand((part) => part).toList(), [42]);
    expect(resolved, ['static.example.org', 'cdn.example.org']);
    expect(requests, [image.path, '/v1.3/Test%20(2001).jpg']);
    for (final bad in [
      '/v1.3/../card.jpg',
      '/v1..3/card.jpg',
      '/v1.3%2Fnew/card.jpg',
      '/v1.3/echo%20(2001).jpg',
      '/v1.3/Test%20(token).jpg',
      '/v1.3/Test.jpg?token=marker',
      '//127.0.0.1/v1.3/card.jpg',
    ]) {
      location = bad;
      resolved.clear();
      await expectLater(load().response, throwsA(NetworkFailure.refused));
      expect(resolved, [image.host]);
    }
  });
}
