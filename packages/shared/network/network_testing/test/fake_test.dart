import 'dart:async';

import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:test/test.dart';

void main() {
  final origin = Uri.https('example.invalid', '/');
  final limits = NetworkLimits(initialDelay: const Duration(milliseconds: 1));
  final provider = Uri.parse('http://source.example.org:8181');
  final policy = OriginPolicy(consentedHttp: [provider]);
  NetworkRequest poster(Uri uri) => NetworkRequest.anonymousArtwork(
    uri,
    poster: PosterAccess(
      provider: provider,
      active: () => true,
      publicReference: (_) => true,
      containsCredential: (_) => false,
    ),
  );
  NetworkResponse moved(Uri target) => NetworkResponse(
    303,
    NetworkHeaders({
      'Location': [target.toString()],
    }),
    const Stream.empty(),
  );
  test('a delayed redirect is client-bound, redacted and single-use', () async {
    var now = DateTime.utc(2027);
    final paths = <String>[];
    final transport = FakeNetworkTransport((request, _) {
      paths.add(request.uri.path);
      return request.uri.path == '/'
          ? NetworkResponse(
              302,
              NetworkHeaders({
                'Retry-After': ['60'],
                'Location': ['/next?token=marker'],
              }),
              const Stream.empty(),
            )
          : NetworkResponse(200, NetworkHeaders({}), const Stream.empty());
    });
    final client = ScopedNetworkClient(transport, OriginPolicy(), limits);
    final other = ScopedNetworkClient(transport, OriginPolicy(), limits);
    addTearDown(client.close);
    addTearDown(other.close);
    NetworkRequest request([DeferredRedirect? token]) =>
        NetworkRequest(origin, callerRetryClock: () => now, resume: token);
    final reply = await client.send(request()).response;
    final token = reply.deferred!;
    expect(reply.headers['Location'], isEmpty);
    expect('$reply $token', isNot(contains('marker')));
    now = token.until;
    final resumed = client.send(request(token));
    expect((await resumed.response).status, 200);
    resumed.cancel();
    await expectLater(
      client.send(request(token)).response,
      throwsA(NetworkFailure.refused),
    );
    final replacement = (await client.send(request()).response).deferred!;
    now = replacement.until;
    await expectLater(
      other.send(request(replacement)).response,
      throwsA(NetworkFailure.refused),
    );
    expect(paths, ['/', '/next', '/']);
  });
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

  test('provider port changes are never an external HTTP exception', () async {
    final source = provider.resolve('/first.jpg');
    final cdn = Uri.parse('http://static.example.org/cdn.jpg');
    for (final port in [80, 8182]) {
      final wrong = provider.replace(path: '/other.jpg', port: port);
      final transport = FakeNetworkTransport((request, count) {
        return moved(count == 1 ? cdn : wrong);
      });
      final client = ScopedNetworkClient(transport, policy, limits);
      addTearDown(client.close);
      await expectLater(
        client.send(poster(wrong)).response,
        throwsA(NetworkFailure.refused),
      );
      expect(transport.requests, 0);
      final call = client.send(poster(source));
      await expectLater(call.response, throwsA(NetworkFailure.refused));
      expect(call.refusal, NetworkRefusal.redirectProviderMismatch);
      expect(transport.requests, 2);
    }
  });

  test(
    'after an upgrade even the exact approved provider cannot downgrade',
    () async {
      final start = provider.resolve('/first.jpg');
      for (final upgrade in [
        Uri.parse('https://source.example.org/secure.png'),
        Uri.parse('https://static.example.org/secure.png'),
      ]) {
        final transport = FakeNetworkTransport((request, count) {
          return moved(count == 1 ? upgrade : provider.resolve('/last.png'));
        });
        final client = ScopedNetworkClient(transport, policy, limits);
        addTearDown(client.close);
        final call = client.send(poster(start));
        await expectLater(call.response, throwsA(NetworkFailure.refused));
        expect(call.refusal, NetworkRefusal.redirectDowngrade);
        expect(transport.requests, 2);
      }
    },
  );

  test(
    'revoking provider consent stops late redirects and stale requests',
    () async {
      final pending = Completer<NetworkResponse>();
      final transport = FakeNetworkTransport((_, _) => pending.future);
      final client = ScopedNetworkClient(transport, policy, limits);
      final request = poster(provider.resolve('/first.jpg'));
      final call = client.send(request);
      expect(transport.requests, 1);
      client.close();
      pending.complete(moved(provider.resolve('/second.jpg')));
      await expectLater(call.response, throwsA(NetworkFailure.closed));
      await Future<void>.delayed(Duration.zero);
      expect(transport.requests, 1);
      final fresh = FakeNetworkTransport(
        (_, _) => throw NetworkFailure.offline,
      );
      final replacement = ScopedNetworkClient(fresh, OriginPolicy(), limits);
      addTearDown(replacement.close);
      await expectLater(
        replacement.send(request).response,
        throwsA(NetworkFailure.refused),
      );
      expect(fresh.requests, 0);
    },
  );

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
