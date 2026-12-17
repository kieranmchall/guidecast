import 'dart:async';

import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:test/test.dart';

void main() {
  final origin = Uri.https('example.invalid', '/');
  final limits = NetworkLimits(initialDelay: const Duration(milliseconds: 1));
  networkContract(() {
    final transport = FakeNetworkTransport((request, attempt) {
      final path = request.uri.path;
      final status = switch (path) {
        '/retry' when attempt == 1 => 503,
        '/redirect' => 302,
        _ => int.tryParse(path.substring(1)) ?? 200,
      };
      return NetworkResponse(
        status,
        NetworkHeaders({
          'location': ['/ok'],
          'x-echo': [request.headers['x-example']!],
        }),
        Stream.fromIterable([
          [1],
          [2, 3],
        ]),
      );
    });
    return (
      client: ScopedNetworkClient(transport, OriginPolicy(), limits),
      origin: origin,
      count: () => transport.requests,
    );
  });

  test(
    'cancellation during a body interrupts the consumer and aborts upstream',
    () async {
      final chunks = StreamController<List<int>>();
      final transport = FakeNetworkTransport(
        (_, _) => NetworkResponse(200, NetworkHeaders({}), chunks.stream),
      );
      final client = ScopedNetworkClient(transport, OriginPolicy(), limits);
      addTearDown(client.close);
      final call = client.send(NetworkRequest(origin));
      final body = StreamIterator((await call.response).bytes);
      chunks.add([1]);
      expect(await body.moveNext(), isTrue);
      call.cancel();
      await expectLater(body.moveNext(), throwsA(NetworkFailure.cancelled));
      expect(chunks.hasListener, isFalse);
      expect(transport.aborts, 1);
      expect(transport.requests, 1);
      await chunks.close();
    },
  );

  test('pausing and cancelling the subscription propagate upstream', () async {
    final chunks = StreamController<List<int>>();
    final transport = FakeNetworkTransport(
      (_, _) => NetworkResponse(200, NetworkHeaders({}), chunks.stream),
    );
    final client = ScopedNetworkClient(transport, OriginPolicy(), limits);
    addTearDown(client.close);
    final response = await client.send(NetworkRequest(origin)).response;
    expect(chunks.isPaused, isTrue);
    final subscription = response.bytes.listen((_) {});
    expect(chunks.isPaused, isFalse);
    subscription.pause();
    expect(chunks.isPaused, isTrue);
    await subscription.cancel();
    expect(chunks.hasListener, isFalse);
    expect(transport.aborts, 1);
    await chunks.close();
  });

  test(
    'late adapter errors after cancellation cannot replace the outcome',
    () async {
      final pending = Completer<NetworkResponse>();
      final transport = FakeNetworkTransport((_, _) => pending.future);
      final client = ScopedNetworkClient(transport, OriginPolicy(), limits);
      addTearDown(client.close);
      final call = client.send(NetworkRequest(origin));
      call.cancel();
      await expectLater(call.response, throwsA(NetworkFailure.cancelled));
      pending.completeError(StateError('synthetic-secret-33'));
      await Future<void>.delayed(Duration.zero);
      expect(transport.requests, 1);
      expect(transport.aborts, 1);
    },
  );

  test('vendor errors and payloads do not cross the contract', () async {
    final transport = FakeNetworkTransport(
      (_, _) => throw StateError('synthetic-secret-33'),
    );
    final client = ScopedNetworkClient(transport, OriginPolicy(), limits);
    addTearDown(client.close);
    await expectLater(
      client.send(NetworkRequest(origin)).response,
      throwsA(NetworkFailure.invalidResponse),
    );
    expect(transport.requests, 1);
  });

  for (final reason in [
    NetworkFailure.tls,
    NetworkFailure.refused,
    NetworkFailure.offline,
    NetworkFailure.timeout,
  ]) {
    test('bounds retries for $reason', () async {
      final transport = FakeNetworkTransport((_, _) => throw reason);
      final client = ScopedNetworkClient(transport, OriginPolicy(), limits);
      addTearDown(client.close);
      await expectLater(
        client.send(NetworkRequest(origin)).response,
        throwsA(reason),
      );
      expect(transport.requests, switch (reason) {
        NetworkFailure.offline || NetworkFailure.timeout => 3,
        _ => 1,
      });
    });
  }
}
