import 'dart:async';
import 'dart:io';

import 'package:network_core/network_core.dart';
import 'package:network_dio/src/artwork.dart';
import 'package:network_dio/src/transport.dart';
import 'package:test/test.dart';

void main() {
  final target = Uri.parse('https://static.example.org/i/a.jpg');
  final public = InternetAddress('93.184.216.34');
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
