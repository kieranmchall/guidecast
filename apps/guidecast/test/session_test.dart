import 'dart:io';

import 'package:guidecast/guidecast.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:test/test.dart';

// A consumer knows only the contract and is unchanged across bindings.
class _Consumer {
  _Consumer(this.client);
  final NetworkClient client;
  Future<List<int>> read(Uri uri) async {
    final reply = await client.send(NetworkRequest(uri)).response;
    return reply.bytes.expand((bytes) => bytes).toList();
  }
}

void main() {
  for (final fake in [true, false]) {
    test('session owns one client and can substitute fake=$fake', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var requests = 0;
      server.listen((request) {
        requests++;
        request.response.add([1, 2]);
        request.response.close();
      });
      final uri = Uri.http('127.0.0.1:${server.port}', '/');
      final policy = OriginPolicy(consentedHttp: [uri]);
      final session = fake
          ? GuidecastSession(
              policy,
              connect: (origins) => ScopedNetworkClient(
                FakeNetworkTransport(
                  (_, _) => NetworkResponse(
                    200,
                    NetworkHeaders({}),
                    Stream.value([1, 2]),
                  ),
                ),
                origins,
                NetworkLimits(),
              ),
            )
          : GuidecastSession(policy);
      final consumer = _Consumer(session.network);
      expect(await consumer.read(uri), [1, 2]);
      expect(requests, fake ? 0 : 1);
      session.close();
      await expectLater(consumer.read(uri), throwsA(NetworkFailure.closed));
    });
  }
}
