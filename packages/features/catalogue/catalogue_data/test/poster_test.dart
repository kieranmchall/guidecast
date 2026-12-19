import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_data/src/xtream.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

const _service = 'https://image.tmdb.org/t/p';
const _original = '$_service/original/Fixture.jpg';
const _small = '$_service/w500/Fixture.jpg';
const _limit = 512 * 1024;

NetworkResponse _reply(int status, [List<int> bytes = const []]) =>
    NetworkResponse(status, NetworkHeaders({}), Stream.value(bytes));

void main() {
  final login = ProviderCredentials(
    'https://provider.invalid',
    'example-user',
    'example-password',
  );
  late MemoryDatabase db;
  late CredentialVault vault;
  late XtreamCatalogue catalogue;
  late XtreamTitles titles;
  late FutureOr<NetworkResponse> Function(NetworkRequest) reply;
  final requests = <NetworkRequest>[];

  setUp(() async {
    requests.clear();
    db = MemoryDatabase();
    addTearDown(db.close);
    vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(login);
    final policy = OriginPolicy();
    reply = (_) => _reply(200, [1]);
    final client = ScopedNetworkClient(
      FakeNetworkTransport((request, _) {
        requests.add(request);
        return reply(request);
      }),
      policy,
      NetworkLimits(maxRetries: 0),
    );
    addTearDown(client.close);
    titles = XtreamTitles(db, client, vault, policy);
    addTearDown(titles.dispose);
    catalogue = XtreamCatalogue(db, client, vault, titles: titles);
  });

  Future<Listing> saved() async {
    db.beginSection(LibraryKind.movies)
      ..stage([ListingRow('1', 'Film', artwork: _original)])
      ..commit();
    await Future<void>.delayed(Duration.zero);
    return catalogue.read(Shelf.movies, 0, 1).items.single;
  }

  void expectAnonymous(List<String> targets) {
    expect(requests.map((r) => r.uri.toString()), targets);
    for (final request in requests) {
      expect(request.publicArtwork, isTrue);
      expect(request.method, NetworkMethod.get);
      expect(request.allowRedirects, isFalse);
      expect(request.headers, isEmpty);
      expect(request.body, isNull);
    }
  }

  test('only original poster keys on the exact service get a width', () async {
    const unchanged = [
      '$_service/w342/Fixture.jpg',
      '$_service/original/nested/Fixture.jpg',
      '$_service/original/Fixture.other.jpg',
      '$_service/originals/Fixture.jpg',
      'https://image.tmdb.org.example.org/t/p/original/Fixture.jpg',
      'https://cdn.example.org/t/p/original/Fixture.jpg',
    ];
    const blocked = [
      'http://image.tmdb.org/t/p/original/Fixture.jpg',
      'https://image.tmdb.org:9443/t/p/original/Fixture.jpg',
      'https://user@image.tmdb.org/t/p/original/Fixture.jpg',
      '$_service/%6Friginal/Fixture.jpg',
      '$_service/other/../original/Fixture.jpg',
      '$_original?token=private',
      '$_original#fragment',
    ];
    final mapper = XtreamMapper(Shelf.movies, false, login);
    final references = [_original, ...unchanged, ...blocked];
    db.beginSection(LibraryKind.movies)
      ..stage([
        for (final (i, ref) in references.indexed)
          mapper.parse(
            jsonEncode({'stream_id': i, 'name': 'Film $i', 'stream_icon': ref}),
          ),
      ])
      ..commit();
    await Future<void>.delayed(Duration.zero);
    final items = catalogue.read(Shelf.movies, 0, references.length).items;
    for (final (i, item) in items.indexed) {
      expect(await titles.poster(item), i <= unchanged.length ? [1] : isNull);
    }
    expectAnonymous([_small, ...unchanged]);
  });

  test(
    'both the stored and derived references must be free of echoes',
    () async {
      final item = await saved();
      for (final marker in ['original', 'Fixture', 'w500']) {
        await vault.replace(
          ProviderCredentials(login.server, marker, login.password),
        );
        expect(await titles.poster(item), isNull);
      }
      expect(requests, isEmpty);
    },
  );

  test(
    'a missing rendition can use a bounded original once and cache it',
    () async {
      final item = await saved();
      reply = (request) =>
          request.uri.toString() == _small ? _reply(404) : _reply(200, [2]);
      expect(await titles.poster(item), [2]);
      final shortcut = catalogue.resolvePoster(item.id, item.title)!;
      expect(await titles.poster(shortcut), [2]);
      expectAnonymous([_small, _original]);
    },
  );

  test(
    'missing rendition and oversized original keep the placeholder',
    () async {
      final item = await saved();
      reply = (request) => request.uri.toString() == _small
          ? _reply(410)
          : _reply(200, Uint8List(_limit + 1));
      expect(await titles.poster(item), isNull);
      expectAnonymous([_small, _original]);
    },
  );

  test(
    'refusal, redirect, interruption and size do not fetch the original',
    () async {
      final item = await saved();
      for (final status in [401, 403, 302, 503]) {
        reply = (_) => _reply(status);
        expect(await titles.poster(item), isNull);
      }
      reply = (_) => throw NetworkFailure.interrupted;
      expect(await titles.poster(item), isNull);
      reply = (_) => NetworkResponse(
        200,
        NetworkHeaders({}),
        Stream.fromIterable([
          Uint8List(_limit),
          [1],
        ]),
      );
      expect(await titles.poster(item), isNull);
      expectAnonymous(List.filled(6, _small));
    },
  );

  test(
    'a released thumbnail cannot start a fallback or publish bytes',
    () async {
      final item = await saved();
      final arrived = Completer<void>();
      final response = Completer<NetworkResponse>();
      final release = Completer<void>();
      reply = (_) {
        arrived.complete();
        return response.future;
      };
      final bytes = titles.poster(item, released: release.future);
      await arrived.future;
      release.complete();
      expect(await bytes, isNull);
      response.complete(_reply(404));
      await Future<void>.delayed(Duration.zero);
      expectAnonymous([_small]);
    },
  );

  test('valid title metadata still has its own response limit', () async {
    final item = await saved();
    reply = (_) => _reply(
      200,
      utf8.encode(
        jsonEncode({
          'info': {'plot': 'Fixture'},
          'padding': ' ' * _limit,
        }),
      ),
    );
    await expectLater(titles.refresh(item), throwsA(ImportFailure.malformed));
    expect(titles.cached(item), isNull);
    expect(requests.single.publicArtwork, isFalse);
  });
}
