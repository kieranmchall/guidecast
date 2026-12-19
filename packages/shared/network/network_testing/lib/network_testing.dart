import 'dart:async';

import 'package:network_core/network_core.dart';
import 'package:test/test.dart';

/// A deterministic one-hop script. Keep only counts, never a history of URLs,
/// headers or credentials. Tests can control when headers and chunks arrive.
final class FakeNetworkTransport implements NetworkTransport {
  FakeNetworkTransport(this.reply);

  final FutureOr<NetworkResponse> Function(NetworkRequest request, int attempt)
  reply;
  int requests = 0;
  int aborts = 0;
  bool closed = false;

  @override
  Future<NetworkResponse> dispatch(
    NetworkRequest request,
    Future<void> abort,
  ) async {
    if (closed) throw NetworkFailure.closed;
    unawaited(
      abort.then((_) {
        aborts++;
      }),
    );
    return reply(request, ++requests);
  }

  @override
  void close() => closed = true;
}

/// Supply a fresh server or fake for each case. Routes are relative to origin.
/// /ok echoes x-example, /retry recovers after a 503 and /redirect points to /ok.
typedef NetworkFixture = ({
  NetworkClient client,
  Uri origin,
  int Function() count,
});

void networkContract(FutureOr<NetworkFixture> Function() create) {
  late NetworkFixture fixture;
  setUp(() async {
    fixture = await create();
    addTearDown(fixture.client.close);
  });

  NetworkCall send(String path, {NetworkMethod method = NetworkMethod.get}) =>
      fixture.client.send(
        NetworkRequest(
          fixture.origin.resolve(path),
          method: method,
          headers: const {'X-Example': 'synthetic'},
        ),
      );

  for (final path in ['/ok', '/retry', '/redirect']) {
    test('streams status, headers and bytes for $path', () async {
      final result = await send(path).response;
      expect(result.status, 200);
      expect(result.headers['X-Echo'], ['synthetic']);
      expect(await result.bytes.expand((bytes) => bytes).toList(), [1, 2, 3]);
      expect(fixture.count(), path == '/ok' ? 1 : 2);
    });
  }

  for (final status in [401, 403, 503]) {
    test('returns $status with a bounded number of attempts', () async {
      final result = await send('/$status').response;
      expect(result.status, status);
      await result.bytes.drain<void>();
      expect(fixture.count(), status == 503 ? 3 : 1);
    });
  }

  test('a blocked redirect retains only its fixed cause and stops', () async {
    final call = fixture.client.send(
      NetworkRequest(
        fixture.origin.resolve('/redirect'),
        allowRedirects: false,
        headers: const {'X-Example': 'synthetic'},
      ),
    );
    await expectLater(call.response, throwsA(NetworkFailure.refused));
    expect(call.refusal, NetworkRefusal.redirectDisabled);
    expect(fixture.count(), 1);
  });

  test('never replays a POST', () async {
    final result = await send('/503', method: NetworkMethod.post).response;
    await result.bytes.drain<void>();
    expect(result.status, 503);
    expect(fixture.count(), 1);
  });

  test('refused HTTP origin makes no request', () async {
    final request = NetworkRequest(
      Uri.parse('http://unapproved.invalid/private'),
    );
    await expectLater(
      fixture.client.send(request).response,
      throwsA(NetworkFailure.refused),
    );
    expect(fixture.count(), 0);
  });

  test('a poster checks current HTTP consent even for a public CDN', () async {
    final provider = Uri.parse('http://source.example.org:8181');
    final access = PosterAccess(
      provider: provider,
      active: () => true,
      publicReference: (_) => true,
      containsCredential: (_) => false,
    );
    for (final target in [
      provider.resolve('/poster.jpg'),
      Uri.parse('http://cdn.example.org/poster.jpg'),
    ]) {
      final request = NetworkRequest.anonymousArtwork(target, poster: access);
      await expectLater(
        fixture.client.send(request).response,
        throwsA(NetworkFailure.refused),
      );
    }
    expect(fixture.count(), 0);
  });

  test('closing twice prevents further work', () async {
    fixture.client.close();
    fixture.client.close();
    await expectLater(send('/ok').response, throwsA(NetworkFailure.closed));
    expect(fixture.count(), 0);
  });
}
