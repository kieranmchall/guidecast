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
const _smaller = '$_service/w342/Fixture.jpg';
const _limit = 512 * 1024;

NetworkResponse _reply(int status, [List<int> bytes = const []]) =>
    NetworkResponse(status, NetworkHeaders({}), Stream.value(bytes));

NetworkResponse _redirect(String location) => NetworkResponse(
  302,
  NetworkHeaders({
    'location': [location],
    'set-cookie': ['synthetic=marker'],
  }),
  Stream.value([99]),
);

final class _UnexpectedClient implements NetworkClient {
  @override
  NetworkCall send(NetworkRequest request) =>
      throw StateError('private-marker');
  @override
  void close() {}
}

void main() {
  final login = ProviderCredentials(
    'https://provider.invalid',
    'example-user',
    'example-password',
  );
  late MemoryDatabase db;
  late FakeVaultStore store;
  late CredentialVault vault;
  late XtreamCatalogue catalogue;
  late XtreamTitles titles;
  late FutureOr<NetworkResponse> Function(NetworkRequest) reply;
  final requests = <NetworkRequest>[];

  setUp(() async {
    requests.clear();
    db = MemoryDatabase();
    addTearDown(db.close);
    store = FakeVaultStore();
    vault = store.open(VaultAccount.generate());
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

  test(
    'posters keep one spelling and reject ambiguous or sensitive paths',
    () async {
      final mapper = XtreamMapper(Shelf.series, false, login);
      const invalid = [
        '/bad%2.jpgv',
        '/bad%GG.jpgv',
        '/bad%202%2fmore.jpgv',
        '/bad%5Cname.jpgv',
        '/%2520.jpgv',
        '/a%09b.jpgv',
        '/a%00b.jpgv',
        '/a%0Db.jpgv',
        '/a%3fb.jpgv',
        '/a%23b.jpgv',
        '/../x.jpgv',
        '/safe/%2E%2e/a.jpgv',
        '/movie/label%20one.jpgv',
        '/series/a.jpgv',
        '/live/abc.jpgv',
        '/play/b.jpgv',
        '/folder/key%20signature%20data.jpgv',
        '/abc%20api%20key.jpgv',
        '/invalid/thing.jpgv?x',
        '/a.jpgv#x',
        'https://user@images.invalid/ok.jpgv',
        'https://bad%20host.invalid/a.jpgv',
        '/not allowed.jpgv',
        '/unsupported.svg',
        '!invalid',
        '!private',
      ];
      for (final (i, raw) in invalid.indexed) {
        expect(ListingRow.publicPoster(raw), isFalse, reason: "Case $i");
        final row = mapper.parse(
          jsonEncode({'series_id': i, 'name': 'Show', 'cover': raw}),
        ) as ListingRow;
        expect(row.artwork, isNull);
        expect(row.artworkRejection, isNotNull);
      }
      // Only the mapper knows the active login.
      final echoed = mapper.parse(
        jsonEncode({
          'series_id': 42,
          'name': 'Show',
          'cover': '/example-user/card.jpgv',
        }),
      ) as ListingRow;
      expect(echoed.artwork, isNull);
      expect(echoed.artworkRejection, ArtworkRejection.private);
      const original = '$_service/original/Scene%20one.jpgv';
      const small = '$_service/w500/Scene%20one.jpgv';
      expect(ListingRow.publicArtwork(original), isFalse);
      db.beginSection(LibraryKind.series)
        ..stage([
          mapper.parse(
            jsonEncode({'series_id': 1, 'name': 'Show', 'cover': original}),
          ),
        ])
        ..commit();
      await Future<void>.delayed(Duration.zero);
      final item = catalogue.read(Shelf.series, 0, 1).items.single;
      reply = (request) =>
          request.uri.toString() == small ? _reply(404) : _reply(200, [42]);
      expect(
        (await titles.loadPoster(item))?.stage,
        PosterStage.originalAfterMissing,
      );
      expectAnonymous([small, original]);
    },
  );

  test(
    'redirect checks decoded credentials before sending any traffic',
    () async {
      final mapper = XtreamMapper(Shelf.movies, false, login);
      db.beginSection(LibraryKind.movies)
        ..stage([
          mapper.parse(
            jsonEncode({
              'stream_id': 1,
              'name': 'Movie',
              'stream_icon': '/a.jpgv',
            }),
          ),
        ])
        ..commit();
      await Future<void>.delayed(Duration.zero);
      await vault.replace(
        ProviderCredentials(login.server, 'two words', login.password),
      );
      final item = catalogue.read(Shelf.movies, 0, 1).items.single;
      reply = (_) => _redirect('/one/two%20words.jpgv');
      expect(
        (await titles.loadPoster(item))?.failure,
        PosterCause.privateReference,
      );
      expectAnonymous(['https://provider.invalid/a.jpgv']);
    },
  );

  test(
    'a thumbnail follows relative and cross-host HTTPS hops only once',
    () async {
      final item = await saved();
      const last = 'https://static.example.org/card.jpg';
      reply = (request) => switch (request.uri.path) {
        '/t/p/w500/Fixture.jpg' => _redirect('new/Fixture.jpg'),
        '/t/p/w500/new/Fixture.jpg' => _redirect(last),
        '/card.jpg' => _reply(200, [42]),
        _ => throw NetworkFailure.invalidResponse,
      };
      final result = await titles.loadPoster(item);
      expect(result!.stage, PosterStage.thumbnail);
      expect(result.bytes, [42]);
      expect(await titles.poster(item), [42]);
      expectAnonymous([_small, '$_service/w500/new/Fixture.jpg', last]);
    },
  );

  test(
    'a blocked thumbnail never reaches its target or tries the original',
    () async {
      final item = await saved();
      for (final (location, code) in [
        ('/image.jpg?token=private-marker', 'AR222'),
        ('/image.jpg#private-marker', 'AR222'),
        ('/movie/card.jpg', 'AR222'),
        ('/live/test.jpg', 'AR222'),
        ('/signed/signed.jpg', 'AR222'),
        ('/auth-key.png', 'AR222'),
        ('/example-user/card.jpg', 'AR220'),
        ('/example-password.jpg', 'AR220'),
        ('/path%2Fitem.png', 'AR222'),
        ('../new/Fixture.jpg', 'AR222'),
        ('/safe/../card.jpgv', 'AR222'),
        ('/%2e%2e/card.jpgv', 'AR222'),
        ('/art/abc%2520def.jpgv', 'AR222'),
        ('/art/signed%20key.jpgv', 'AR222'),
        ('/art/api%20key.jpgv', 'AR222'),
        ('/art/%0acard.jpgv', 'AR222'),
        ('/art/bad%20file.jpgv#x', 'AR222'),
        ('/%61.jpg', 'AR222'),
        ('/path//item.png', 'AR222'),
        ('/bad.php', 'AR222'),
        ('https://@static.example.org/card.jpg', 'AR222'),
        ('https://user@static.example.org/card.jpg', 'AR222'),
        ('https://static.example.org:/card.jpg', 'AR222'),
        ('https://static.example.org:444/card.jpg', 'AR235'),
        ('https://127.0.0.1/card.jpg', 'AR234'),
        ('https://0x7f.0.0.1/card.jpg', 'AR233'),
        ('https://[::1]/card.jpg', 'AR234'),
        ('https://host.local/card.jpg', 'AR222'),
        ('https://localhost/card.jpg', 'AR222'),
        ('https://bad\\host.org/card.jpg', 'AR222'),
        ('http://static.example.org/card.jpg', 'AR227'),
        ('./Fixture.jpg', 'AR225'),
        ('a.jpg,b.jpg', 'AR228'),
        ('', 'AR222'),
      ]) {
        requests.clear();
        reply = (_) => _redirect(location);
        final result = await titles.loadPoster(item);
        expect(result!.failure!.code(result.stage), code);
        expect(result.toString(), isNot(contains('private-marker')));
        expect(result.localAddress, isNull);
        expectAnonymous([_small]);
      }
      for (final headers in [
        {
          'Location': ['/a.png', '/b.png'],
        },
        {
          'Location': ['/a.png'],
          'location': ['/b.png'],
        },
      ]) {
        requests.clear();
        reply = (_) =>
            NetworkResponse(308, NetworkHeaders(headers), const Stream.empty());
        final result = await titles.loadPoster(item);
        expect(result!.failure!.code(result.stage), 'AR228');
        expectAnonymous([_small]);
      }
    },
  );

  test(
    'refuse a cycle or third redirect before dispatch and keep stage',
    () async {
      final item = await saved();
      for (final (location, code) in [
        (_small, 'AR225'),
        ('/next.png', 'AR226'),
      ]) {
        requests.clear();
        reply = (request) => switch (request.uri.path) {
          '/t/p/w500/Fixture.jpg' => _redirect('/moved.png'),
          '/moved.png' when location != _small => _redirect('/another.png'),
          _ => _redirect(location),
        };
        final result = await titles.loadPoster(item);
        expect(result!.failure!.code(result.stage), code);
        expectAnonymous([
          _small,
          'https://image.tmdb.org/moved.png',
          if (location != _small) 'https://image.tmdb.org/another.png',
        ]);
      }
    },
  );

  test('a redirect cannot escape a release or size limit', () async {
    final item = await saved();
    reply = (request) => request.uri.path == '/moved.jpg'
        ? _reply(200, Uint8List(_limit + 1))
        : _redirect('/moved.jpg');
    final large = await titles.loadPoster(item);
    expect(large!.failure!.code(large.stage), 'AR202');
    expectAnonymous([
      _small,
      'https://image.tmdb.org/moved.jpg',
      _smaller,
      'https://image.tmdb.org/moved.jpg',
    ]);
    requests.clear();
    final arrived = Completer<void>();
    final gate = Completer<void>();
    final released = Completer<void>();
    reply = (_) async {
      arrived.complete();
      await gate.future;
      return _redirect('/late.jpg');
    };
    final load = titles.loadPoster(await saved(), released: released.future);
    await arrived.future;
    released.complete();
    expect(await load, isNull);
    gate.complete();
    await Future<void>.delayed(Duration.zero);
    expectAnonymous([_small]);
  });

  test(
    'anonymous literals survive mapping and storage only as static posters',
    () async {
      const ipv6 = 'http://[2606:4700:4700::1111]/one.jpg';
      const ipv4 = 'https://93.184.216.34/two.png';
      expect(ListingRow.publicArtwork(ipv6), isFalse);
      final mapper = XtreamMapper(Shelf.movies, false, login);
      const refs = [
        ipv6,
        ipv4,
        '$ipv6?token=marker',
        'http://[:::]/a.jpg',
        'https://[2606:4700:4700::1111]/example-password.jpg',
      ];
      db.beginSection(LibraryKind.movies)
        ..stage([
          for (final (i, ref) in refs.indexed)
            mapper.parse(
              jsonEncode({
                'stream_id': i,
                'name': 'Film $i',
                'stream_icon': ref,
              }),
            ),
        ])
        ..commit();
      await Future<void>.delayed(Duration.zero);
      final items = catalogue.read(Shelf.movies, 0, refs.length).items;
      for (final (i, item) in items.indexed) {
        expect(await titles.poster(item), i < 2 ? [1] : isNull);
      }
      expectAnonymous([ipv6, ipv4]);
    },
  );

  test('only recognised large TMDB posters get a width', () async {
    const unchanged = [
      '$_service/w342/Fixture.jpg',
      '$_service/w500/Fixture.jpg',
      '$_service/w7800/Fixture.jpg',
      '$_service/w780/nested/Fixture.jpg',
      'https://image.tmdb.org.example.org/t/p/w780/Fixture.jpg',
      '$_service/original/nested/Fixture.jpg',
      '$_service/original/Fixture.other.jpg',
      '$_service/originals/Fixture.jpg',
      'https://image.tmdb.org.example.org/t/p/original/Fixture.jpg',
      'https://cdn.example.org/t/p/original/Fixture.jpg',
      'http://image.tmdb.org/t/p/original/Fixture.jpg',
    ];
    const blocked = [
      'http://image.tmdb.org:8080/t/p/original/Fixture.jpg',
      'https://image.tmdb.org:9443/t/p/original/Fixture.jpg',
      'https://user@image.tmdb.org/t/p/original/Fixture.jpg',
      '$_service/%6Friginal/Fixture.jpg',
      '$_service/other/../original/Fixture.jpg',
      '$_original?token=private',
      '$_original#fragment',
    ];
    final mapper = XtreamMapper(Shelf.movies, false, login);
    const large = [
      _original,
      '$_service/w780/Fixture.jpg',
      '$_service/w1280/Fixture.jpg',
      '$_service/w600_and_h900_bestv2/Fixture.jpg',
    ];
    final references = [...large, ...unchanged, ...blocked];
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
      expect(
        await titles.poster(item),
        i < large.length + unchanged.length ? [1] : isNull,
      );
    }
    expectAnonymous([...List.filled(large.length, _small), ...unchanged]);
  });

  test(
    'both the stored and derived references must be free of echoes',
    () async {
      final item = await saved();
      for (final marker in ['original', 'Fixture', 'w500']) {
        await vault.replace(
          ProviderCredentials(login.server, marker, login.password),
        );
        final result = await titles.loadPoster(item);
        expect(result!.failure, PosterCause.privateReference);
        expect(
          result.failure!.code(result.stage),
          marker == 'w500' ? 'AR220' : 'AR120',
        );
      }
      expect(requests, isEmpty);
    },
  );

  test('missing, stale and rejected references never dispatch', () async {
    const badPort = '9999999999999999999999999999999999999999';
    const paths = [
      (null, null),
      ('http://static.example.org:81/img.jpg', 'AR131'),
      ('https://static.example.org:9443/img.jpg', 'AR131'),
      ('https://static.example.org:$badPort/img.jpg', 'AR119'),
      ('https://0177.0.0.1/img.jpg', 'AR129'),
      ('https://[::1]/img.jpg', 'AR130'),
      ('https://127.0.0.1/img.jpg', 'AR130'),
    ];
    final stale = await saved();
    db.beginSection(LibraryKind.movies)
      ..stage([
        for (final (i, row) in paths.indexed)
          ListingRow('${i + 1}', 'Film', artwork: row.$1),
      ])
      ..commit();
    await Future<void>.delayed(Duration.zero);
    expect(await titles.loadPoster(stale), isNull);
    final items = catalogue.read(Shelf.movies, 0, paths.length).items;
    for (final (i, item) in items.indexed) {
      final result = await titles.loadPoster(item);
      if (paths[i].$2 == null) {
        expect(result, isNull);
      } else {
        expect(result!.bytes, isNull);
        expect(result.failure!.code(result.stage), paths[i].$2);
      }
    }
    expect(requests, isEmpty);
  });

  test(
    'local refusal action preserves checked spelling and masks opaque parts',
    () async {
      const host = 'https://static.example.org:9443';
      const cases = [
        ('$host/art/Film%20One.png', 'AR131', '$host/art/Film%20One.png'),
        (
          'https://[::1]:443/poster.jpg',
          'AR130',
          'https://[::1]:443/poster.jpg',
        ),
        (
          'https://provider.invalid:9443/cover.png',
          'AR132',
          'https://provider.invalid:9443/cover.png',
        ),
        ('$host/r4nd0m/private-marker.jpg', 'AR131', '$host/…/….jpg'),
        ('https://sessionid.example.org:9443/img.jpg', 'AR131', null),
        ('https://pwd-synthetic.example.org:9443/img.jpg', 'AR131', null),
        ('https://cdn.sid-123456.example.org:9443/img.jpg', 'AR131', null),
        ('https://OTP-123456.example.org:9443/img.jpg', 'AR131', null),
        ('https://user-synthetic.example.org:9443/img.jpg', 'AR131', null),
        ('$host/example-password.jpg', 'AR138', null),
        ('$host/poster.jpg?token=fixture', 'AR137', null),
      ];
      final mapper = XtreamMapper(Shelf.movies, false, login);
      db.beginSection(LibraryKind.movies)
        ..stage([
          for (final (i, entry) in cases.indexed)
            mapper.parse(
              jsonEncode({
                'stream_id': i,
                'name': 'Film One',
                'stream_icon': entry.$1,
              }),
            ),
        ])
        ..commit();
      await Future<void>.delayed(Duration.zero);
      final items = catalogue.read(Shelf.movies, 0, cases.length).items;
      for (final (i, item) in items.indexed) {
        final result = (await titles.loadPoster(item))!;
        expect(
          result.failure!.code(result.stage),
          cases[i].$2,
          reason: 'case $i',
        );
        expect(
          result.localAddress == null,
          cases[i].$3 == null,
          reason: 'case $i',
        );
        expect(result.localAddress?.reveal(), cases[i].$3);
        expect('$result ${result.localAddress}', isNot(contains('://')));
        expect(
          '$result ${result.localAddress}',
          isNot(contains('private-marker')),
        );
      }
      expect(requests, isEmpty);
    },
  );

  for (final replacement in [
    'https://static.example.org:9443/art/new.png',
    null,
  ]) {
    test(
      'same-title artwork ${replacement == null ? "removal" : "replacement"} immediately blocks old reveal',
      () async {
        void publish(String? artwork) {
          db.beginSection(LibraryKind.series)
            ..stage([ListingRow('1', 'Show', artwork: artwork)])
            ..commit();
        }

        publish('https://static.example.org:9443/art/old.png');
        await Future<void>.delayed(Duration.zero);
        final item = catalogue.read(Shelf.series, 0, 1).items.single;
        final action = (await titles.loadPoster(item))!.localAddress!;
        expect(action.reveal(), isNotNull);
        final revoked = action.revoked.first;
        publish(replacement);
        // No event loop turn. Both file names would mask to the same text.
        expect(action.reveal() == null, isTrue);
        await revoked;
        expect(action.reveal(), isNull);
        expect(requests, isEmpty);
      },
    );
  }

  test(
    'relock and removal revoke retained actions without a request',
    () async {
      final group = LibraryKey(LibraryKind.movies, 'g');
      db.beginSection(LibraryKind.movies)
        ..stage([
          GroupRow('g', 'Highlights'),
          ListingRow(
            '1',
            'Film',
            groups: ['g'],
            artwork: 'https://127.0.0.1:443/poster.jpg',
          ),
        ])
        ..commit();
      db.setProtected(group, enabled: true);
      db.unlockGroup(group);
      await Future<void>.delayed(Duration.zero);
      final item = catalogue.read(Shelf.movies, 0, 1).items.single;
      final first = (await titles.loadPoster(item))!.localAddress!;
      final revoked = first.revoked.first;
      db.relockGroups();
      expect(first.reveal(), isNull);
      await revoked;
      db.unlockGroup(group);
      await Future<void>.delayed(Duration.zero);
      expect(first.reveal(), isNull);
      final second = (await titles.loadPoster(item))!.localAddress!;
      expect(second.reveal(), isNotNull);
      final removed = second.revoked.first;
      db.beginSection(LibraryKind.movies).commit();
      await removed;
      expect(second.reveal(), isNull);
      expect(requests, isEmpty);
    },
  );

  test('only a policy refusal without detail keeps AR104', () async {
    db.beginSection(LibraryKind.series)
      ..stage([ListingRow('1', 'Show', artwork: '/art.png')])
      ..commit();
    await Future<void>.delayed(Duration.zero);
    final item = catalogue.read(Shelf.series, 0, 1).items.single;
    for (final (error, code) in [
      (NetworkFailure.refused, 'AR104'),
      (const FormatException('private-marker'), 'AR111'),
      (NetworkFailure.offline, 'AR106'),
      (NetworkFailure.tls, 'AR109'),
    ]) {
      reply = (_) => throw error;
      final result = await titles.loadPoster(item);
      expect(result!.failure!.code(result.stage), code);
      expect(result.toString(), isNot(contains('private-marker')));
    }
    reply = (_) => NetworkResponse(
      307,
      NetworkHeaders({
        'location': ['/private-marker.jpg?unsafe'],
      }),
      const Stream.empty(),
    );
    final redirect = await titles.loadPoster(item);
    expect(redirect!.failure!.code(redirect.stage), 'AR122');
    expect(requests, hasLength(5));
    expect(
      requests.every((r) => r.uri.path == '/art.png' && !r.allowRedirects),
      isTrue,
    );
  });

  test(
    'a missing rendition can use a bounded original once and cache it',
    () async {
      final item = await saved();
      reply = (request) =>
          request.uri.toString() == _small ? _reply(404) : _reply(200, [2]);
      expect(await titles.poster(item), [2]);
      final shortcut = catalogue.resolvePoster(item.id, item.title)!;
      final hit = await titles.loadPoster(shortcut);
      expect(hit!.stage, PosterStage.originalAfterMissing);
      expect(hit.bytes, [2]);
      expect(hit.failure, isNull);
      expectAnonymous([_small, _original]);
    },
  );

  test(
    'missing rendition and oversized original keep the placeholder',
    () async {
      final item = await saved();
      reply = (request) => request.uri.toString() == _original
          ? _reply(200, Uint8List(_limit + 1))
          : _reply(410);
      final large = await titles.loadPoster(item);
      expect(large!.failure, PosterCause.oversized);
      expect(large.failure!.code(large.stage), 'AR302');
      reply = (_) => _reply(404);
      expect((await titles.loadPoster(item))!.failure, PosterCause.oversized);
      final absent = await titles.loadPoster(await saved());
      expect(absent!.failure, PosterCause.missing);
      expect(absent.failure!.code(absent.stage), 'AR301');
      expectAnonymous([_small, _original, _smaller, _small, _original]);
    },
  );

  test(
    'refusal, redirect, interruption and size do not fetch the original',
    () async {
      final item = await saved();
      Future<void> terminal(String code) async {
        final result = await titles.loadPoster(item);
        expect(result!.stage, PosterStage.thumbnail);
        expect(result.failure!.code(result.stage), code);
        expect(result.bytes, isNull);
      }

      for (final (status, code) in [
        (401, 'AR203'),
        (403, 'AR203'),
        (302, 'AR228'),
        (503, 'AR210'),
        (200, 'AR218'),
      ]) {
        reply = (_) =>
            _reply(status, status == 200 ? [] : utf8.encode('private-marker'));
        await terminal(code);
      }
      for (final (cause, code) in [
        (NetworkFailure.refused, 'AR204'),
        (NetworkRefusal.nonPublicAddress, 'AR223'),
        (NetworkRefusal.noAddress, 'AR224'),
        (NetworkFailure.offline, 'AR206'),
        (NetworkFailure.timeout, 'AR207'),
        (NetworkFailure.interrupted, 'AR208'),
        (NetworkFailure.tls, 'AR209'),
        (NetworkFailure.invalidResponse, 'AR211'),
      ]) {
        reply = (_) => throw cause;
        await terminal(code);
      }
      reply = (_) => NetworkResponse(
        200,
        NetworkHeaders({}),
        Stream.fromIterable([
          Uint8List(_limit),
          [1],
        ]),
      );
      await terminal('AR202');
      expectAnonymous([...List.filled(14, _small), _smaller]);
    },
  );

  test(
    'size recovery remembers the working width after byte eviction',
    () async {
      db.beginSection(LibraryKind.series)
        ..stage([
          ListingRow('1', 'Show', artwork: _small),
          ListingRow('2', 'Other', artwork: '/other.jpg'),
          for (var i = 3; i <= 50; i++)
            ListingRow('$i', 'Card $i', artwork: '/card$i.jpg'),
        ])
        ..commit();
      await Future<void>.delayed(Duration.zero);
      final items = catalogue.read(Shelf.series, 0, 50).items;
      reply = (request) => switch (request.uri.path) {
        '/t/p/w500/Fixture.jpg' ||
        '/other.jpg' => _reply(200, Uint8List(_limit + 1)),
        '/t/p/w342/Fixture.jpg' => _reply(200, [42]),
        _ => _reply(200, [1]),
      };
      final first = await titles.loadPoster(items.first);
      expect(first!.stage, PosterStage.thumbnail);
      expect(first.bytes, [42]);
      final large = await titles.loadPoster(items[1]);
      expect(large!.failure!.code(large.stage), 'AR102');
      expectAnonymous([_small, _smaller, 'https://provider.invalid/other.jpg']);
      for (final item in items.skip(2)) {
        expect(await titles.poster(item), [1]);
      }
      requests.clear();
      for (final item in items.take(2)) {
        final shortcut = catalogue.resolvePoster(item.id, item.title)!;
        final result = await titles.loadPoster(shortcut);
        if (item == items.first) {
          expect(result!.bytes, [42]);
        } else {
          expect(result!.failure, PosterCause.oversized);
        }
      }
      expectAnonymous([_smaller]);
    },
  );

  test(
    'a smaller rendition rechecks credentials and never retries backoff',
    () async {
      final item = await saved();
      for (final status in [429, 509, 404, 410, 503]) {
        requests.clear();
        reply = (_) => NetworkResponse(
          status,
          NetworkHeaders({
            if (status != 429 && status != 509) 'Retry-After': ['30'],
          }),
          const Stream.empty(),
        );
        final result = await titles.loadPoster(item);
        expect(result!.failure!.code(result.stage), 'AR243');
        expectAnonymous([_small]);
      }
      requests.clear();
      await vault.replace(
        ProviderCredentials(login.server, 'w342', login.password),
      );
      reply = (_) => _reply(200, Uint8List(_limit + 1));
      final result = await titles.loadPoster(item);
      expect(result!.failure!.code(result.stage), 'AR220');
      expectAnonymous([_small]);
    },
  );

  test(
    'default retries and remounts respect a terminal smaller rendition',
    () async {
      final policy = OriginPolicy();
      final client = ScopedNetworkClient(
        FakeNetworkTransport((request, _) {
          requests.add(request);
          return reply(request);
        }),
        policy,
        NetworkLimits(),
      );
      addTearDown(client.close);
      final reader = XtreamTitles(
        db,
        client,
        vault,
        policy,
        checkPoster: (poster) async => poster.displayFailure,
      );
      addTearDown(reader.dispose);
      final repo = XtreamCatalogue(db, client, vault, titles: reader);
      NetworkResponse delayed(int status) => NetworkResponse(
        status,
        NetworkHeaders({
          'Retry-After': ['30'],
          if (status == 302) 'Location': ['/ignored.jpg'],
        }),
        const Stream.empty(),
      );
      for (final (response, code) in [
        (_reply(401), 'AR203'),
        (_reply(403), 'AR203'),
        (_reply(429), 'AR243'),
        (_reply(509), 'AR243'),
        (delayed(503), 'AR243'),
        (delayed(302), 'AR243'),
        (_reply(200, [1, 2, 3]), 'AR205'),
        (_reply(200), 'AR218'),
        (_redirect('/example-password.jpg'), 'AR220'),
      ]) {
        requests.clear();
        await saved();
        reply = (request) => request.uri.toString() == _small
            ? _reply(200, Uint8List(_limit + 1))
            : response;
        final item = repo.read(Shelf.movies, 0, 1).items.single;
        final first = await reader.loadPoster(item);
        expect(first!.failure!.code(first.stage), code);
        final shortcut = repo.resolvePoster(item.id, item.title)!;
        final remount = await reader.loadPoster(shortcut);
        expect(remount!.failure!.code(remount.stage), code);
        expectAnonymous([_small, _smaller]);
      }

      // This guard is scoped to posters. Ordinary safe reads still retry.
      requests.clear();
      reply = (_) => requests.length == 1 ? _reply(429) : _reply(200, [1]);
      final ordinary = await client
          .send(NetworkRequest(Uri.parse(login.server)))
          .response;
      expect(ordinary.status, 200);
      await ordinary.bytes.drain<void>();
      expect(requests, hasLength(2));
    },
  );

  test(
    'a released descriptor check cannot request or retain a fallback',
    () async {
      final checking = Completer<void>();
      final resume = Completer<PosterCause?>();
      final release = Completer<void>();
      final policy = OriginPolicy();
      final client = ScopedNetworkClient(
        FakeNetworkTransport((request, _) {
          requests.add(request);
          return _reply(200, [1]);
        }),
        policy,
        NetworkLimits(),
      );
      addTearDown(client.close);
      final reader = XtreamTitles(
        db,
        client,
        vault,
        policy,
        checkPoster: (_) async {
          if (checking.isCompleted) return null;
          checking.complete();
          return resume.future;
        },
      );
      addTearDown(reader.dispose);
      await saved();
      final item = XtreamCatalogue(
        db,
        client,
        vault,
        titles: reader,
      ).read(Shelf.movies, 0, 1).items.single;
      final load = reader.loadPoster(item, released: release.future);
      await checking.future;
      release.complete();
      expect(await load, isNull);
      resume.complete(PosterCause.dimensionLimit);
      await Future<void>.delayed(Duration.zero);
      expect(await reader.poster(item), [1]);
      expectAnonymous([_small, _small]);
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
      final bytes = titles.loadPoster(item, released: release.future);
      await arrived.future;
      release.complete();
      expect(await bytes, isNull);
      response.complete(_reply(404));
      await Future<void>.delayed(Duration.zero);
      expectAnonymous([_small]);
    },
  );

  test(
    'empty replies retain the requested stage and are never cached',
    () async {
      final item = await saved();
      reply = (_) => _reply(200);
      final empty = await titles.loadPoster(item);
      expect(empty!.failure, PosterCause.empty);
      expect(empty.failure!.code(empty.stage), 'AR218');
      expect(empty.bytes, isNull);
      reply = (request) => request.uri.toString() == _small
          ? _reply(404)
          : NetworkResponse(200, NetworkHeaders({}), const Stream.empty());
      final fallback = await titles.loadPoster(item);
      expect(fallback!.failure, PosterCause.empty);
      expect(fallback.failure!.code(fallback.stage), 'AR318');
      expect(fallback.bytes, isNull);
      reply = (_) => _reply(200, [1]);
      expect(await titles.poster(item), [1]);
      expectAnonymous([_small, _small, _original, _small]);
    },
  );

  test('vault failures preserve the cause without sending a request', () async {
    final item = await saved();
    for (final (failure, cause, code) in [
      (VaultFailure.inaccessible, PosterCause.vaultInaccessible, 'AR112'),
      (VaultFailure.missing, PosterCause.vaultMissing, 'AR113'),
      (VaultFailure.denied, PosterCause.vaultDenied, 'AR114'),
      (VaultFailure.invalid, PosterCause.vaultInvalid, 'AR115'),
      (VaultFailure.failed, PosterCause.vaultFailed, 'AR116'),
      (VaultFailure.cleanupRequired, PosterCause.vaultCleanupRequired, 'AR117'),
    ]) {
      store.failure = failure;
      final result = await titles.loadPoster(item);
      expect(result!.stage, PosterStage.original);
      expect(result.failure, cause);
      expect(result.failure!.code(result.stage), code);
      expect(result.bytes, isNull);
      for (final marker in [
        login.username,
        login.password,
        login.server,
        _original,
      ]) {
        expect(result.toString(), isNot(contains(marker)));
      }
    }
    store.failure = VaultFailure.closed;
    expect(await titles.loadPoster(item), isNull);
    expect(requests, isEmpty);
  });

  test('redacted unknown failures keep the known stage', () async {
    final item = await saved();
    final client = _UnexpectedClient();
    final unexpected = XtreamTitles(db, client, vault, OriginPolicy());
    addTearDown(unexpected.dispose);
    final projection = XtreamCatalogue(
      db,
      client,
      vault,
      titles: unexpected,
    ).read(Shelf.movies, 0, 1).items.single;
    final failure = await unexpected.loadPoster(projection);
    expect(failure!.failure!.code(failure.stage), 'AR299');
    expect(failure.toString(), isNot(contains('private-marker')));
    // A storage reset suppresses even diagnostic results from the old page.
    db.reset();
    expect(await titles.loadPoster(item), isNull);
    expect(requests, isEmpty);
    final codes = {
      for (final stage in PosterStage.values)
        for (final cause in PosterCause.values) cause.code(stage),
    };
    expect(
      codes,
      hasLength(PosterStage.values.length * PosterCause.values.length),
    );
    expect(codes, containsAll(['AR199', 'AR299', 'AR399']));
  });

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
