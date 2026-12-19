import 'dart:async';
import 'dart:io';

import 'package:network_core/network_core.dart';
import 'package:network_dio/src/artwork.dart';
import 'package:network_dio/src/transport.dart';
import 'package:test/test.dart';

PosterAccess _access(Uri provider) => PosterAccess(
  provider: provider,
  active: () => true,
  publicReference: (_) => true,
  containsCredential: (_) => false,
);

void main() {
  final target = Uri.parse('https://static.example.org/i/a.jpg');
  final public = InternetAddress('93.184.216.34');
  final provider = Uri.parse('http://source.example.org:8181');
  final policy = OriginPolicy(consentedHttp: [provider]);

  test(
    'every approved HTTP hop is anonymous, resolved and pinned afresh',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final observed = <String>[];
      server.listen((request) async {
        final headers = request.headers;
        observed.add(headers.value('host')! + request.uri.path);
        expect(request.method, 'GET');
        for (final name in [
          'cookie',
          'authorization',
          'proxy-authorization',
          'referer',
          'origin',
        ]) {
          expect(headers[name], isNull);
        }
        final response = request.response;
        final location = switch (request.uri.path) {
          '/posters/one.jpg' => 'two.jpg',
          '/posters/two.jpg' => provider.resolve('/three.jpg').toString(),
          '/external.jpg' => 'http://other.example.org/four.jpg',
          _ => null,
        };
        if (location != null) {
          response.statusCode = 301;
          response.headers.set('Location', location);
          response.cookies.add(Cookie('example', 'marker'));
          response.add([99]);
        } else {
          response.add([42]);
        }
        await response.close();
      });
      final resolved = <String>[], ports = <int>[];
      final limits = NetworkLimits(maxRetries: 0);
      final transport = DioTransport(
        limits,
        resolve: (host) async {
          resolved.add(host);
          return [public];
        },
        connect: (address, port) {
          expect(address, same(public));
          ports.add(port);
          return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
        },
      );
      final client = ScopedNetworkClient(transport, policy, limits);
      addTearDown(client.close);
      final external = Uri.parse('http://static.example.org/external.jpg');
      for (final uri in [provider.resolve('/posters/one.jpg'), external]) {
        final call = client.send(
          NetworkRequest.anonymousArtwork(uri, poster: _access(provider)),
        );
        final response = await call.response;
        expect(await response.bytes.expand((bytes) => bytes).toList(), [42]);
      }
      expect(resolved, [
        ...List.filled(3, provider.host),
        'static.example.org',
        'other.example.org',
      ]);
      expect(ports, [8181, 8181, 8181, 80, 80]);
      expect(observed, [
        'source.example.org:8181/posters/one.jpg',
        'source.example.org:8181/posters/two.jpg',
        'source.example.org:8181/three.jpg',
        'static.example.org/external.jpg',
        'other.example.org/four.jpg',
      ]);
      expect(policy.allows(external), isFalse);
      await expectLater(
        client.send(NetworkRequest(external)).response,
        throwsA(NetworkFailure.refused),
      );
      expect(ports, hasLength(5));
    },
  );

  test(
    'a mixed DNS answer on a relative redirect never opens a second socket',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var requests = 0, connections = 0, lookups = 0;
      server.listen((request) async {
        requests++;
        request.response.statusCode = 302;
        request.response.headers.set('Location', '/next.png');
        await request.response.close();
      });
      final limits = NetworkLimits();
      final client = ScopedNetworkClient(
        DioTransport(
          limits,
          resolve: (_) async => [
            public,
            if (++lookups > 1) InternetAddress.loopbackIPv4,
          ],
          connect: (_, _) {
            connections++;
            return Socket.startConnect(
              InternetAddress.loopbackIPv4,
              server.port,
            );
          },
        ),
        policy,
        limits,
      );
      addTearDown(client.close);
      final call = client.send(
        NetworkRequest.anonymousArtwork(
          provider.resolve('/first.png'),
          poster: _access(provider),
        ),
      );
      await expectLater(call.response, throwsA(NetworkFailure.refused));
      expect(call.refusal, NetworkRefusal.nonPublicAddress);
      expect([lookups, connections, requests], [2, 1, 1]);
      // Public-address checks apply even to the first provider request.
      final direct = client.send(
        NetworkRequest.anonymousArtwork(
          provider.resolve('/direct.png'),
          poster: _access(provider),
        ),
      );
      await expectLater(direct.response, throwsA(NetworkFailure.refused));
      expect(direct.refusal, NetworkRefusal.nonPublicAddress);
      expect([lookups, connections, requests], [3, 1, 1]);
    },
  );
  test('cancelling one Dio image during DNS prevents TCP without closing the session', () async {
    final limits = NetworkLimits(maxRetries: 0);
    final started = Completer<void>(),
        answer = Completer<List<InternetAddress>>();
    var connections = 0;
    final transport = DioTransport(
      limits,
      resolve: (host) async {
        started.complete();
        return answer.future;
      },
      connect: (_, _) async {
        connections++;
        throw NetworkFailure.offline;
      },
    );
    final client = ScopedNetworkClient(transport, OriginPolicy(), limits);
    addTearDown(client.close);
    final call = client.send(NetworkRequest.anonymousArtwork(target));
    final cancelled = expectLater(
      call.response,
      throwsA(NetworkFailure.cancelled),
    );
    await started.future.timeout(const Duration(seconds: 5));
    call.cancel();
    answer.complete([public]);
    await cancelled;
    await Future<void>.delayed(Duration.zero);
    expect(connections, 0);
  });
  test(
    'Dio keeps DNS refusal details without connecting or retrying',
    () async {
      for (final mixed in [false, true]) {
        var lookups = 0, connections = 0;
        final limits = NetworkLimits();
        final transport = DioTransport(
          limits,
          resolve: (_) async {
            lookups++;
            return mixed ? [public, InternetAddress.loopbackIPv4] : [];
          },
          connect: (_, _) async {
            connections++;
            throw NetworkFailure.offline;
          },
        );
        final client = ScopedNetworkClient(transport, OriginPolicy(), limits);
        addTearDown(client.close);
        final call = client.send(NetworkRequest.anonymousArtwork(target));
        await expectLater(call.response, throwsA(NetworkFailure.refused));
        expect(
          call.refusal,
          mixed ? NetworkRefusal.nonPublicAddress : NetworkRefusal.noAddress,
        );
        expect(lookups, 1);
        expect(connections, 0);
      }
    },
  );
  test('no socket for mixed, special or empty artwork DNS answers', () async {
    var connections = 0;
    for (final address in [
      '127.0.0.1',
      '10.0.0.1',
      '169.254.169.254',
      '172.16.1.1',
      '192.168.1.2',
      '100.64.0.1',
      '::1',
      'fc00::1',
      'fe80::1',
      '::ffff:127.0.0.1',
      '2001:db8::1',
      '2002::1',
      '64:ff9b::1',
      null,
    ]) {
      await expectLater(
        connectArtwork(
          target,
          () => true,
          resolve: (_) async =>
              address == null ? [] : [public, InternetAddress(address)],
          connect: (_, _) async {
            connections++;
            throw NetworkFailure.offline;
          },
        ),
        throwsA(
          address == null
              ? NetworkRefusal.noAddress
              : NetworkRefusal.nonPublicAddress,
        ),
      );
    }
    expect(connections, 0);
  });
  test(
    'pin validated IPv4 and IPv6 answers and stop after cancellation',
    () async {
      for (final address in [public, InternetAddress('2606:4700:4700::1111')]) {
        var lookups = 0, connections = 0;
        for (final cancel in [true, false]) {
          bool active = true;
          await expectLater(
            connectArtwork(
              target,
              () => active,
              resolve: (_) async {
                lookups++;
                active = !cancel;
                return [address];
              },
              connect: (answer, port) async {
                expect(answer, same(address));
                expect(port, 443);
                connections++;
                throw NetworkFailure.offline;
              },
            ),
            throwsA(cancel ? NetworkFailure.refused : NetworkFailure.offline),
          );
        }
        expect(lookups, 2);
        expect(connections, 1);
      }
    },
  );
}
