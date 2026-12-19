import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:network_core/network_core.dart';
import 'package:test/test.dart';

class _Unavailable implements NetworkTransport {
  int count = 0;
  @override
  Future<NetworkResponse> dispatch(
    NetworkRequest request,
    Future<void> abort,
  ) async {
    count++;
    throw NetworkFailure.offline;
  }

  @override
  void close() {}
}

class _SlowPosters implements NetworkTransport {
  int count = 0;

  @override
  Future<NetworkResponse> dispatch(
    NetworkRequest request,
    Future<void> abort,
  ) async {
    count++;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    return NetworkResponse(
      307,
      NetworkHeaders({
        'location': ['/$count.jpg'],
      }),
      const Stream.empty(),
    );
  }

  @override
  void close() {}
}

void main() {
  test('Retry-After retains a bounded HTTP deadline and rejects ambiguity', () {
    final now = DateTime.utc(2027);
    DateTime? deadline(List<String> values) =>
        NetworkHeaders({'Retry-After': values}).retryAfter(now);
    expect(deadline([' 90 ']), now.add(const Duration(seconds: 90)));
    expect(
      deadline(['Fri, 01 Jan 2027 00:01:30 GMT']),
      now.add(const Duration(seconds: 90)),
    );
    expect(deadline(['9' * 80]), DateTime.utc(9999, 12, 31));
    for (final header in [
      <String>[],
      ['-1'],
      ['1', '2'],
      ['secret'],
      ['Fri, 30 Feb 2027 12:34:56 GMT'],
    ]) {
      expect(deadline(header), isNull);
    }
  });

  final http = Uri.parse('http://provider.invalid:8080/base');
  final https = Uri.parse('https://provider.invalid');
  final policy = OriginPolicy(consentedHttp: [http]);

  test('IP spelling and port changes cannot bypass provider consent', () {
    final provider = Uri.parse('http://[2606:4700:4700::1111]:8181');
    final consent = OriginPolicy(consentedHttp: [provider]);
    final access = PosterAccess(
      provider: provider,
      active: () => true,
      publicReference: (_) => true,
      containsCredential: (_) => false,
    );
    final mapped = PosterAccess(
      provider: Uri.parse('https://[::ffff:93.184.216.34]'),
      active: () => true,
      publicReference: (_) => true,
      containsCredential: (_) => false,
    );
    expect(
      policy.posterRefusal(mapped, Uri.parse('http://93.184.216.34/card.png')),
      NetworkRefusal.providerMismatch,
    );
    expect(
      consent.posterRefusal(
        access,
        Uri.parse('http://93.184.216.34:65536/card.png'),
      ),
      NetworkRefusal.posterPort,
    );
    final origin = provider.resolve('/card.png');
    expect(policy.allowsPoster(access, origin), isFalse);
    expect(consent.allowsPoster(access, origin), isTrue);
    for (final host in [
      '2606:4700:4700::1111',
      '2606:4700:4700:0:0:0:0:1111',
    ]) {
      final target = Uri.parse('http://[$host]/card.png');
      expect(
        consent.posterRefusal(access, target),
        NetworkRefusal.providerMismatch,
      );
      expect(
        () => consent.posterRedirect(access, origin, target.toString()),
        throwsA(NetworkRefusal.redirectProviderMismatch),
      );
      expect(
        consent.allowsPublicArtwork(target.replace(scheme: 'https', port: 443)),
        isFalse,
      );
    }
  });

  test(
    'ordinary artwork still allows only anonymous external HTTPS images',
    () async {
      final image = Uri.parse('https://static.example.org/cards/item.jpg');
      final request = policy.artwork(https, image);
      expect(request.publicArtwork, isTrue);
      expect(request.headers, isEmpty);
      expect(request.body, isNull);
      expect(request.method, NetworkMethod.get);
      expect(request.allowRedirects, isFalse);
      expect(
        policy.artwork(http, http.resolve('/art.png')).publicArtwork,
        isFalse,
      );
      final transport = _Unavailable();
      final client = ScopedNetworkClient(
        transport,
        policy,
        NetworkLimits(maxRetries: 0),
      );
      addTearDown(client.close);
      for (final uri in [
        'http://static.example.org/art.png',
        'https://static.example.org:444/art.png',
        image.replace(userInfo: 'synthetic').toString(),
        'https://static.example.org/art.png?auth=value',
        'https://static.example.org/art.png#key',
        'https://static.example.org/index.php',
        'https://static.example.org/foo%2Fbar.jpg',
        'https://localhost/art.png',
        'https://host.internal/art.png',
        'https://127.0.0.1/art.png',
        'https://[::1]/art.png',
        'https://other.invalid/art.png',
      ].map(Uri.parse)) {
        expect(
          () => policy.artwork(https, uri),
          throwsA(NetworkFailure.refused),
        );
        await expectLater(
          client.send(NetworkRequest.anonymousArtwork(uri)).response,
          throwsA(NetworkFailure.refused),
        );
      }
      expect(transport.count, 0);
    },
  );
  test('poster redirects share one deadline and honour stricter limits', () {
    for (final maxHops in [0, 2]) {
      fakeAsync((time) {
        final transport = _SlowPosters();
        final client = ScopedNetworkClient(
          transport,
          policy,
          NetworkLimits(
            budget: const Duration(milliseconds: 50),
            maxRedirects: maxHops,
          ),
        );
        final call = client.send(
          NetworkRequest.anonymousArtwork(
            http.resolve('/start.jpg'),
            poster: PosterAccess(
              provider: http,
              active: () => true,
              publicReference: (_) => true,
              containsCredential: (_) => false,
            ),
          ),
        );
        Object? failure;
        call.response.then<void>(
          (_) => fail('unexpected success'),
          onError: (Object e) {
            failure = e;
          },
        );
        time.elapse(const Duration(milliseconds: 100));
        expect(
          failure,
          maxHops == 0 ? NetworkFailure.refused : NetworkFailure.timeout,
        );
        expect(transport.count, maxHops == 0 ? 1 : 2);
        expect(time.nonPeriodicTimerCount, 0);
        client.close();
      });
    }
  });
  test('interactive media candidate never grants ordinary HTTP access', () {
    final media = Uri.parse('http://cdn.example.org:8888/live/part.ts');
    bool candidate(Uri target) =>
        policy.isMediaCandidate(http, target, interactivePlayback: true);
    expect(policy.isMediaCandidate(http, media), isFalse);
    expect(candidate(media), isTrue);
    expect(policy.allows(media), isFalse);
    expect(policy.allowsForwarding(http, media), isFalse);
    expect(
      () => policy.redirect(http, media.toString()),
      throwsA(NetworkFailure.refused),
    );
    expect(() => policy.artwork(http, media), throwsA(NetworkFailure.refused));
    expect(
      OriginPolicy().isMediaCandidate(http, media, interactivePlayback: true),
      isFalse,
    );
    expect(
      policy.isMediaCandidate(https, media, interactivePlayback: true),
      isFalse,
    );
    for (final invalid in [
      http.resolve('/ticket'),
      media.replace(scheme: 'ftp'),
      media.replace(userInfo: 'user'),
      media.replace(fragment: 'fragment'),
      media.replace(query: 'ticket=x'),
      media.replace(port: 0),
      media.replace(host: 'router.local'),
      media.replace(path: '/a//b'),
      media.replace(path: '/'),
    ]) {
      expect(candidate(invalid), isFalse);
    }
  });

  test('poster hops retain the earlier encoded space grammar', () {
    final access = PosterAccess(
      provider: http,
      active: () => true,
      publicReference: (_) => true,
      containsCredential: (_) => false,
    );
    for (final path in ['/Film%20Art/a.png', '/%20old%20/%20card.jpg']) {
      final initial = http.resolve(path);
      expect(policy.allowsPoster(access, initial), isTrue);
      expect(policy.posterRedirect(access, http, path), initial);
    }
  });

  test('a trailing DNS dot never turns a provider into an external host', () {
    final provider = Uri.parse('http://source.example.org.:8181');
    final access = PosterAccess(
      provider: provider,
      active: () => true,
      publicReference: (_) => true,
      containsCredential: (_) => false,
    );
    final policy = OriginPolicy(consentedHttp: [provider]);
    expect(policy.allowsPoster(access, provider.resolve('/a.png')), isTrue);
    expect(
      policy.allowsPoster(access, Uri.parse('http://source.example.org/a.png')),
      isFalse,
    );
  });

  test('consent is specific to the exact HTTP origin', () {
    expect(OriginPolicy().allows(http), isFalse);
    expect(policy.allows(https), isTrue);
    expect(policy.allows(http.resolve('/guide')), isTrue);
    for (final text in [
      'http://provider.invalid',
      'http://provider.invalid:8081',
      'http://cdn.provider.invalid:8080',
      'file:///etc',
      'https://user:secret@provider.invalid',
      '/relative',
      'https://provider.invalid:65536',
    ]) {
      expect(policy.allows(Uri.parse(text)), isFalse);
    }
  });
  test(
    'redirect and native subrequest policy refuse downgrade or unrelated hosts',
    () {
      expect(policy.allowsForwarding(https, http), isFalse);
      expect(policy.allowsForwarding(http, https), isFalse);
      expect(policy.redirect(https, '/asset'), https.resolve('/asset'));
      for (final target in [
        '//other.invalid',
        'http://provider.invalid:8080',
        'https://provider.invalid:443@other.invalid',
        'https://[bad',
        '',
      ]) {
        expect(
          () => policy.redirect(https, target),
          throwsA(NetworkFailure.refused),
        );
      }
    },
  );
  test('rejects routing overrides and injection before dispatch', () {
    for (final headers in [
      {'HoSt': 'elsewhere.invalid'},
      {'X-Note': 'x\r\ny'},
      {'content-length': '3'},
    ]) {
      expect(
        () => NetworkRequest(http, headers: headers),
        throwsA(NetworkFailure.refused),
      );
    }
  });
  test('backoff doubles, caps, and stops at the shared deadline', () {
    fakeAsync((time) {
      final transport = _Unavailable();
      final client = ScopedNetworkClient(
        transport,
        policy,
        NetworkLimits(
          maxRetries: 6,
          initialDelay: const Duration(milliseconds: 10),
          delayCap: const Duration(milliseconds: 25),
          budget: const Duration(milliseconds: 60),
        ),
      );
      Object? failure;
      client
          .send(NetworkRequest(https))
          .response
          .then<void>(
            (_) => fail('unexpected success'),
            onError: (Object e) {
              failure = e;
            },
          );
      for (final step in [9, 1, 19, 1, 24, 1, 5].indexed) {
        time.elapse(Duration(milliseconds: step.$2));
        expect(transport.count, [1, 2, 2, 3, 3, 4, 4][step.$1]);
      }
      expect(failure, NetworkFailure.timeout);
      expect(time.nonPeriodicTimerCount, 0);
      client.close();
    });
  });
  test('cancelling during backoff prevents further attempts', () {
    fakeAsync((time) {
      final transport = _Unavailable();
      final client = ScopedNetworkClient(transport, policy, NetworkLimits());
      final call = client.send(NetworkRequest(https));
      Object? failure;
      call.response.then<void>(
        (_) => fail('unexpected success'),
        onError: (Object e) {
          failure = e;
        },
      );
      time.flushMicrotasks();
      call.cancel();
      time.elapse(const Duration(minutes: 10));
      expect(failure, NetworkFailure.cancelled);
      expect(transport.count, 1);
      expect(time.nonPeriodicTimerCount, 0);
      client.close();
    });
  });
}
