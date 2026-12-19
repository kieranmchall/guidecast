import 'dart:async';
import 'dart:convert';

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

void main() {
  final login = ProviderCredentials(
    'https://example.invalid',
    'synthetic-user',
    'synthetic-password',
  );
  test(
    'off-page posters require the current family, title and all grants',
    () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(login);
      final policy = OriginPolicy();
      NetworkRequest? sent;
      final transport = FakeNetworkTransport((request, _) async {
        sent = request;
        return NetworkResponse(200, NetworkHeaders({}), Stream.value([7]));
      });
      final client = ScopedNetworkClient(transport, policy, NetworkLimits());
      addTearDown(client.close);
      final titles = XtreamTitles(db, client, vault, policy);
      addTearDown(titles.dispose);
      final repo = XtreamCatalogue(db, client, vault, titles: titles);
      db.beginSection(LibraryKind.series)
        ..stage([
          GroupRow('a', 'Visible'),
          GroupRow('b', 'Protected'),
          ListingRow(
            '1',
            'Show',
            groups: ['a', 'b'],
            artwork: 'https://static.example.org/art.png',
          ),
        ])
        ..commit();
      final group = LibraryKey(LibraryKind.series, 'b');
      Listing? lookup(Shelf shelf, String title) =>
          repo.resolvePoster((shelf: shelf, providerId: '1'), title);
      expect(lookup(Shelf.movies, 'Show'), isNull);
      expect(lookup(Shelf.live, 'Show'), isNull);
      expect(lookup(Shelf.series, 'Other'), isNull);
      final projection = lookup(Shelf.series, 'Show')!;
      expect(projection.groups, ['a', 'b']);
      db.setProtected(group, enabled: true);
      expect(lookup(Shelf.series, 'Show'), isNull);
      expect(await titles.poster(projection), isNull);
      expect(transport.requests, 0);
      db.unlockGroup(group);
      // Deliver both revocation and unlock to the independent title cache.
      await Future<void>.delayed(Duration.zero);
      final shortcut = lookup(Shelf.series, 'Show')!;
      expect(titles.visible(shortcut), isTrue);
      final bytes = await titles.poster(shortcut);
      expect(transport.requests, 1);
      expect(bytes, [7]);
      final grid = repo.read(Shelf.series, 0, 1).items.single;
      expect(await titles.poster(grid), [7]);
      expect(transport.requests, 1);
      expect(sent!.publicArtwork, isTrue);
      expect(sent!.allowRedirects, isFalse);
      expect(sent!.headers.isNotEmpty, isFalse);
    },
  );
  test(
    'a burst larger than the poster cache keeps every requested card',
    () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(login);
      for (final kind in [LibraryKind.movies, LibraryKind.series]) {
        db.beginSection(kind)
          ..stage([
            for (var i = 1; i <= 48; i++)
              ListingRow('$i', 'Card $i', artwork: '/poster/$i.png'),
          ])
          ..commit();
      }
      final gate = Completer<void>();
      final transport = FakeNetworkTransport((request, _) async {
        await gate.future;
        final id = int.parse(request.uri.pathSegments.last.split('.').first);
        return NetworkResponse(200, NetworkHeaders({}), Stream.value([id]));
      });
      final policy = OriginPolicy();
      final client = ScopedNetworkClient(transport, policy, NetworkLimits());
      addTearDown(client.close);
      final titles = XtreamTitles(db, client, vault, policy);
      addTearDown(titles.dispose);
      final repo = XtreamCatalogue(db, client, vault, titles: titles);
      final items = [
        for (final shelf in [Shelf.movies, Shelf.series])
          ...repo.read(shelf, 0, 48).items,
      ];
      final posters = [for (final item in items) titles.poster(item)];
      final duplicate = titles.poster(items.first);
      await Future<void>.delayed(Duration.zero);
      final beforeRelease = transport.requests;
      gate.complete();
      final actual = await Future.wait(posters);
      expect(actual.whereType<List<int>>(), hasLength(96));
      for (var i = 0; i < actual.length; i++) {
        expect(actual[i], [i % 48 + 1]);
      }
      expect(await duplicate, [1]);
      expect(beforeRelease, inInclusiveRange(1, 8));
      expect(transport.requests, items.length);
      expect(transport.aborts, 0);
    },
  );
  test(
    'released and locked cards cannot consume slots or publish late art',
    () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(login);
      db.beginSection(LibraryKind.movies)
        ..stage([
          GroupRow('g', 'Group'),
          for (var i = 1; i <= 12; i++)
            ListingRow(
              '$i',
              'Card $i',
              groups: ['g'],
              artwork: '/poster/$i.png',
            ),
        ])
        ..commit();
      final arrivals = <int>[];
      final gates = <Completer<void>>[];
      final transport = FakeNetworkTransport((request, _) async {
        final id = int.parse(request.uri.pathSegments.last.split('.').first);
        arrivals.add(id);
        final gate = Completer<void>();
        gates.add(gate);
        await gate.future;
        return NetworkResponse(200, NetworkHeaders({}), Stream.value([id]));
      });
      final policy = OriginPolicy();
      final client = ScopedNetworkClient(transport, policy, NetworkLimits());
      addTearDown(client.close);
      final titles = XtreamTitles(db, client, vault, policy);
      addTearDown(titles.dispose);
      final repo = XtreamCatalogue(db, client, vault, titles: titles);
      final items = repo.read(Shelf.movies, 0, 12).items;
      final releases = [for (final _ in items) Completer<void>()];
      final posters = [
        for (final (i, item) in items.indexed)
          titles.poster(item, released: releases[i].future),
      ];
      final shared = titles.poster(items.first);
      await Future<void>.delayed(Duration.zero);
      expect(arrivals, [1, 2, 3, 4, 5, 6, 7, 8]);
      releases[0].complete();
      releases[8].complete();
      releases[1].complete();
      await Future<void>.delayed(Duration.zero);
      expect(arrivals, [1, 2, 3, 4, 5, 6, 7, 8, 10]);
      expect(transport.aborts, 1);
      gates[0].complete();
      expect(await shared, [1]);
      expect(await posters.first, isNull);
      expect(await titles.poster(items.first), [1]);
      final cached = titles.poster(items.first);
      db.setProtected(LibraryKey(LibraryKind.movies, 'g'), enabled: true);
      expect(await cached, isNull);
      await Future<void>.delayed(Duration.zero);
      for (final gate in gates) {
        if (!gate.isCompleted) gate.complete();
      }
      expect(await Future.wait(posters), everyElement(isNull));
      expect(arrivals, isNot(contains(12)));
    },
  );
  test('independent artwork checks discard oversized, unsafe redirects and late responses', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(login);
    const kind = LibraryKind.movies;
    const art = 'https://static.example.org/';
    db.beginSection(kind)
      ..stage([
        GroupRow('g', 'Group'),
        GroupRow('public', 'Public'),
        for (var i = 1; i <= 140; i++)
          ListingRow(
            '$i',
            'Card $i',
            groups: ['g', 'public'],
            artwork: '$art$i.png',
          ),
      ])
      ..commit();
    final arrived = Completer<void>(), blocked = Completer<void>();
    var unsafe = 0;
    final transport = FakeNetworkTransport((request, _) async {
      if (!request.publicArtwork ||
          request.headers.isNotEmpty ||
          request.body != null ||
          request.allowRedirects ||
          request.uri.host != 'static.example.org')
        unsafe++;
      switch (request.uri.path) {
        case '/1.png':
          arrived.complete();
          await blocked.future;
        case '/2.png':
          return NetworkResponse(
            302,
            NetworkHeaders({
              'location': ['/live/redirect.png'],
            }),
            const Stream.empty(),
          );
        case '/3.png':
          return NetworkResponse(
            200,
            NetworkHeaders({}),
            Stream.value(List.filled(512 * 1024 + 1, 0)),
          );
      }
      return NetworkResponse(200, NetworkHeaders({}), Stream.value([12]));
    });
    final policy = OriginPolicy();
    final client = ScopedNetworkClient(
      transport,
      policy,
      NetworkLimits(maxRetries: 0),
    );
    addTearDown(client.close);
    final titles = XtreamTitles(db, client, vault, policy);
    addTearDown(titles.dispose);
    final repo = XtreamCatalogue(db, client, vault, titles: titles);
    final items = repo.read(Shelf.movies, 0, 10).items;
    for (int offset = 10; offset < 140; offset += 10) {
      repo.read(Shelf.movies, offset, 10);
    }
    final delayed = titles.poster(items[0]);
    await arrived.future;
    expect(await titles.poster(items[1]), isNull);
    expect(await titles.poster(items[2]), isNull);
    expect(await titles.poster(items[3]), [12]);
    expect(await titles.poster(items[3]), [12]);
    final lock = LibraryKey(kind, 'g');
    final cached = titles.poster(items[3]);
    db.setProtected(lock, enabled: true);
    expect(await cached, isNull);
    await Future<void>.delayed(Duration.zero);
    expect(await titles.poster(items[3]), isNull);
    db.unlockGroup(lock);
    blocked.complete();
    expect(await delayed, isNull);
    expect(transport.requests, 4);
    // Preserve identity while replacing one path and removing another.
    db.beginSection(kind)
      ..stage([
        ListingRow(
          '4',
          'Card 4',
          artwork: 'https://static.example.org/replacement.png',
        ),
        ListingRow('5', 'Card 5'),
      ])
      ..commit();
    await Future<void>.delayed(Duration.zero);
    final fresh = repo.read(Shelf.movies, 0, 10).items;
    expect(await titles.poster(items[3]), isNull);
    expect(await titles.poster(items[4]), isNull);
    expect(await titles.poster(fresh.first), [12]);
    expect(await titles.poster(fresh.last), isNull);
    expect(transport.requests, 5);
    expect(unsafe, 0);
  });
  test('movie detail and artwork stay bounded, private and independent of playback', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(login);
    db.beginSection(LibraryKind.movies)
      ..stage([
        GroupRow('a', 'Films'),
        ListingRow(
          '1',
          'Same',
          groups: ['a'],
          artwork: '/poster.png',
          format: 'mkv',
        ),
        ListingRow('2', 'Same', artwork: 'https://other.invalid/poster.png'),
        ListingRow('3', 'Redirect', artwork: '/other.png'),
        GroupRow('b', 'Restricted'),
        ListingRow('4', 'Restricted film', groups: ['b']),
      ])
      ..commit();
    db.setProtected(LibraryKey(LibraryKind.movies, 'b'), enabled: true);
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    var calls = 0, images = 0, unexpected = 0;
    final transport = FakeNetworkTransport((request, attempt) {
      final uri = request.uri;
      if (uri.path == '/other.png')
        return NetworkResponse(
          302,
          NetworkHeaders({
            'location': ['/movie/blocked?token=fixture'],
          }),
          const Stream.empty(),
        );
      if (uri.origin == 'https://example.invalid' &&
          uri.path == '/poster.png' &&
          !uri.hasQuery) {
        images++;
        return NetworkResponse(200, NetworkHeaders({}), Stream.value(png));
      }
      if (uri.path != '/player_api.php' ||
          uri.queryParameters['action'] != 'get_vod_info' ||
          uri.queryParameters['vod_id'] != '1')
        unexpected++;
      calls++;
      if (calls == 3)
        return NetworkResponse(
          200,
          NetworkHeaders({}),
          Stream.value(
            utf8.encode(
              '{"movie_data":{"stream_id":4},"info":{"plot":"Wrong film"}}',
            ),
          ),
        );
      if (calls > 3) throw NetworkFailure.offline;
      final body = calls == 1
          ? '{"movie_data":{"stream_id":"001"},"info":{"plot":"Something","rating":"8","duration_secs":5400}}'
          : '{"info":{"plot":"synthetic-password","year":"2024"}}';
      return NetworkResponse(
        200,
        NetworkHeaders({}),
        Stream.value(utf8.encode(body)),
      );
    });
    final policy = OriginPolicy();
    final network = ScopedNetworkClient(
      transport,
      policy,
      NetworkLimits(maxRetries: 0),
    );
    addTearDown(network.close);
    final movies = XtreamTitles(db, network, vault, policy);
    addTearDown(movies.dispose);
    final items = XtreamCatalogue(
      db,
      network,
      vault,
      titles: movies,
    ).read(Shelf.movies, 0, 10).items;
    expect(items.first.format, 'mkv');
    expect(await movies.poster(items.first), png);
    expect(await movies.poster(items.first), png);
    expect(await movies.poster(items[1]), isNull);
    expect(await movies.poster(items.last), isNull);
    expect(transport.requests, 2);
    expect(images, 1);
    expect(calls, 0);
    expect((await movies.refresh(items.first)).duration, '90 min');
    expect((await movies.refresh(items.first)).summary, 'Something');
    expect(movies.cached(items[1]), isNull);
    await expectLater(
      movies.refresh(items.first),
      throwsA(ImportFailure.malformed),
    );
    expect(movies.cached(items.first)?.summary, 'Something');
    await expectLater(
      movies.refresh(items.first),
      throwsA(ImportFailure.unreachable),
    );
    expect(movies.cached(items.first)?.year, '2024');
    db.setProtected(LibraryKey(LibraryKind.movies, 'a'), enabled: true);
    expect(movies.cached(items.first), isNull);
    expect(await movies.poster(items.first), isNull);
    await expectLater(
      movies.refresh(items.first),
      throwsA(ImportFailure.blocked),
    );
    expect(calls, 4);
    expect(unexpected, 0);
  });
  test('series accept keyed, grouped, nested and flat episodes and keep last good metadata', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(login);
    db.beginSection(LibraryKind.series)
      ..stage([
        GroupRow('a', 'Group'),
        ListingRow('8', 'Show', groups: ['a']),
      ])
      ..commit();
    final first = {
      'id': '021',
      'episode_num': 1,
      'title': 'Same',
      'container_extension': 'mkv',
      'info': {'plot': 'First'},
    };
    final other = {'id': 22, 'title': 'Same', 'plot': 'synthetic-password'};
    Object? episodes = [];
    Map<String, Object?>? envelope;
    final started = Completer<void>();
    final release = Completer<void>();
    final transport = FakeNetworkTransport((request, _) async {
      if (!started.isCompleted) started.complete();
      await release.future;
      if (request.uri.queryParameters['action'] != 'get_series_info' ||
          request.uri.queryParameters['series_id'] != '8')
        fail('Unexpected request');
      return NetworkResponse(
        200,
        NetworkHeaders({}),
        Stream.value(
          utf8.encode(jsonEncode(envelope ?? {'episodes': episodes})),
        ),
      );
    });
    final policy = OriginPolicy();
    final client = ScopedNetworkClient(
      transport,
      policy,
      NetworkLimits(maxRetries: 0),
    );
    addTearDown(client.close);
    final repo = XtreamTitles(db, client, vault, policy);
    addTearDown(repo.dispose);
    final item = XtreamCatalogue(
      db,
      client,
      vault,
      titles: repo,
    ).read(Shelf.series, 0, 10).items.single;
    final original = repo.refresh(item);
    await started.future;
    // A reopened dialog asks to refresh before its predecessor completes.
    final reopened = repo.refresh(item);
    release.complete();
    for (final result in await Future.wait([original, reopened])) {
      expect(result.seasons, isEmpty);
    }
    expect(transport.requests, 1);
    expect(repo.cached(item)?.seasons, isEmpty);
    for (final shape in [
      {
        '2': [other, first],
      },
      [
        {
          'season_number': 2,
          'episodes': [other, first],
        },
      ],
      [
        [
          {...other, 'season': 2},
          {...first, 'season': 2},
        ],
      ],
      [
        {...other, 'season': 2},
        {...first, 'season': '2'},
      ],
    ]) {
      episodes = shape;
      final season = (await repo.refresh(item)).seasons!.single;
      expect(season.number, 2);
      expect(season.episodes.map((e) => e.id.providerId), ['21', '22']);
      expect(season.episodes.first.format, 'mkv');
      expect(season.episodes.first.id.series, item.id);
      expect(season.episodes.last.summary, isNull);
    }
    for (final bad in [
      null,
      <Object?>[],
      [first, first],
      [
        {'season': 1},
      ],
      [
        {...first, 'series_id': 9},
      ],
      [
        {
          'series_id': 9,
          'season_number': 2,
          'episodes': [first],
        },
      ],
      [
        {
          ...first,
          'info': {'series_id': 9, 'plot': 'Wrong show'},
        },
      ],
      {
        '2': [null],
      },
    ]) {
      episodes = bad;
      await expectLater(
        repo.refresh(item),
        throwsA(
          bad is List && bad.isEmpty
              ? ImportFailure.unexpectedEmpty
              : ImportFailure.malformed,
        ),
      );
      expect(
        repo.cached(item)?.seasons?.single.episodes.first.summary,
        'First',
      );
    }
    envelope = {
      'episodes': [
        {...first, 'season': 2},
        {...other, 'season': 2},
      ],
      'errors': [],
      'status': 'In production',
      'message': 'Access denied',
    };
    expect((await repo.refresh(item)).seasons!.single.episodes.length, 2);
    for (final (body, failure) in <(Map<String, Object?>, ImportFailure)>[
      (
        {
          'info': {'plot': 'Unused'},
        },
        ImportFailure.malformed,
      ),
      ({'episodes': null}, ImportFailure.malformed),
      ({'episodes': 'unavailable'}, ImportFailure.malformed),
      ({'episodes': []}, ImportFailure.unexpectedEmpty),
      ({'episodes': {}}, ImportFailure.unexpectedEmpty),
      ({'error': 'unavailable'}, ImportFailure.unreachable),
      ({'status': 403, 'episodes': []}, ImportFailure.denied),
      (
        {
          'status': '  Forbidden ',
          'episodes': [first],
        },
        ImportFailure.denied,
      ),
      (
        {
          'auth': ' False ',
          'episodes': [other],
        },
        ImportFailure.denied,
      ),
      (
        {
          'success': 'false',
          'episodes': [first],
        },
        ImportFailure.unreachable,
      ),
      ({'code': 500, 'episodes': []}, ImportFailure.unreachable),
      (
        {
          'errors': ['fixture'],
          'episodes': {},
        },
        ImportFailure.unreachable,
      ),
      ({'status': 'Unknown'}, ImportFailure.malformed),
      ({'error': true, 'episodes': []}, ImportFailure.unreachable),
      ({'success': false, 'episodes': {}}, ImportFailure.unreachable),
      (
        {
          'user_info': {'auth': '0'},
          'episodes': [],
          'error': true,
        },
        ImportFailure.denied,
      ),
      (
        {
          'error': {'code': 403},
          'episodes': {},
        },
        ImportFailure.denied,
      ),
      (
        {
          'auth': false,
          'episodes': [other],
        },
        ImportFailure.denied,
      ),
    ]) {
      final before = transport.requests;
      envelope = body;
      await expectLater(repo.refresh(item), throwsA(failure));
      expect(transport.requests, before + 1);
      final saved = repo.cached(item)!.seasons!.single.episodes;
      expect(saved.map((e) => e.id.providerId), ['21', '22']);
      expect(saved.first.summary, 'First');
    }
    db.setProtected(LibraryKey(LibraryKind.series, 'a'), enabled: true);
    expect(repo.cached(item), isNull);
    await expectLater(repo.refresh(item), throwsA(ImportFailure.blocked));
  });

  final live = XtreamMapper(Shelf.live, false, login);
  test('map only safe metadata and normalise multiple group IDs', () {
    final item = live.parse(
      '{"name":" News ","stream_id":"0012","category_id":0,"category_ids":[1,"0",1],"added":123,"genre":"Documentary","rating_5based":4,"stream_icon":"/news.png"}',
    ) as ListingRow;
    expect(
      [
        item.id,
        item.title,
        item.added,
        item.summary,
        item.rating,
        item.artwork,
      ],
      ['12', 'News', '123', 'Documentary', '4', '/news.png'],
    );
    expect(item.groups, ['0', '1']);
    final series = XtreamMapper(Shelf.series, false, login);
    expect(
      series.parse('{"title":"Missing name","stream_id":4,"series_id":7}').id,
      '7',
    );
    final group = XtreamMapper(Shelf.movies, true, login);
    expect(group.parse('{"category_id":0}').title, 'Group 0');
  });
  test('metadata-only changes never become addition dates', () {
    for (final shelf in [Shelf.movies, Shelf.series]) {
      final mapper = XtreamMapper(shelf, false, login);
      final item = mapper.parse(
        '{"name":"Returning","series_id":1,"stream_id":1,"last_modified":"2027-01-01"}',
      ) as ListingRow;
      expect(item.added, isNull);
    }
  });
  test('normalise spaced separators only in display titles', () {
    final item = live.parse(
      '{"stream_id":5,"name":"News // Local   //  HD","plot":"A // B"}',
    ) as ListingRow;
    expect(item.title, 'News / Local / HD');
    expect(item.summary, isNull);
    expect(
      live.parse('{"stream_id":6,"name":"","title":"A // B"}').title,
      'A / B',
    );
  });

  test('keep identities without displaying unusable provider labels', () {
    final movies = XtreamMapper(Shelf.movies, false, login);
    for (final name in [
      '',
      '   ',
      'x' * 1025,
      'News // https://example.invalid/private',
      'News // token=private',
    ]) {
      final item = movies.parse(jsonEncode({'stream_id': '007', 'name': name}));
      expect(item.id, '7');
      expect(item.title, 'Listing 7');
    }
    expect(
      movies.parse('{"stream_id":1,"name":"bad://link","title":"Film"}').title,
      'Film',
    );
  });

  test(
    'a login substring cannot poison a whole section or leak in a title',
    () {
      final item = live.parse(
        '{"stream_id":7,"name":"A synthetic-user station"}',
      );
      expect(item.title, 'Listing 7');
    },
  );
  test(
    'redact echoed credentials even when short, padded or part of filenames',
    () {
      for (final secret in ['xyz', '  sample-pass  ', ' x ']) {
        final mapper = XtreamMapper(
          Shelf.movies,
          false,
          ProviderCredentials('https://example.invalid', 'abc', secret),
        );
        final item = mapper.parse(
          jsonEncode({
            'stream_id': 8,
            'name': 'Private abc $secret',
            'plot': secret,
            'stream_icon': 'https://cdn.invalid/img/${secret.trim()}.jpg',
          }),
        ) as ListingRow;
        expect(item.title, 'Listing 8');
        expect(item.artwork, isNull);
        expect(item.summary, isNull);
        expect(
          mapper.parse(jsonEncode({'stream_id': 8, 'name': secret})).title,
          'Listing 8',
        );
        expect(mapper.parse('{"stream_id":8,"name":"Extra"}').title, 'Extra');
      }
    },
  );

  test('redact encoded login echoes before normalising spaced titles', () {
    const user = 'test+user+';
    const password = 'synthetic &+é';
    final mapper = XtreamMapper(
      Shelf.live,
      false,
      ProviderCredentials('https://example.invalid', user, password),
    );
    for (final echo in [
      Uri.encodeQueryComponent(user),
      '${Uri.encodeComponent(user)}%FF',
      Uri.encodeComponent(password),
      Uri.encodeQueryComponent(password),
      Uri.encodeQueryComponent(password).toLowerCase(),
    ]) {
      final item = mapper.parse(
        jsonEncode({
          'stream_id': 7,
          'name': '100% News // $echo',
          'plot': 'Summary $echo',
        }),
      ) as ListingRow;
      expect(item.title, 'Listing 7');
      expect(item.summary, isNull);
    }
    expect(
      mapper.parse('{"stream_id":7,"name":"100% // C++"}').title,
      '100% / C++',
    );
  });

  test('never save secret-bearing art or optional metadata', () {
    for (final image in [
      'https://user@images.invalid/a.png',
      'https://images.invalid/a.jpg?token=secret',
      'https://images.invalid/synthetic-password/a.jpg',
      '/live/me/secret/a.png',
      '/path%3Ftoken/f.jpg',
      '/../unsafe.png',
      '/img.jpg#fragment',
      '/signature/testtoken/poster.png',
      '/SIG/opaque/p.jpg',
      '/image/access_token-opaque/image.png',
      '/API_KEY/abcd/image.jpg',
      '/img/auth_token.png',
    ]) {
      final item = live.parse(
        jsonEncode({
          'stream_id': 1,
          'name': 'News',
          'plot': 'synthetic-user',
          'stream_icon': image,
        }),
      ) as ListingRow;
      expect(item.artwork, isNull);
      expect(item.summary, isNull);
    }
  });
  test(
    'framing handles arbitrary splits, escapes, nested objects and Unicode',
    () {
      final value = jsonEncode([
        {
          'stream_id': '9',
          'name': 'Title } " 🎬',
          'extra': [
            {'data': '\\'},
          ],
        },
        {'stream_id': 5, 'name': 'Other'},
      ]);
      for (var i = 0; i <= value.length; i++) {
        final decoder = ArrayDecoder(live);
        final rows = [
          ...decoder.accept(value.substring(0, i)),
          ...decoder.accept(value.substring(i)),
        ];
        expect(decoder.complete, isTrue);
        expect(rows.map((r) => r.title), ['Title } " 🎬', 'Other']);
      }
    },
  );
  test(
    'reject broken framing and invalid identity instead of skipping rows',
    () {
      const row = '{"stream_id":1,"name":"Test"}';
      for (final invalid in [
        'null',
        '{}',
        '[] []',
        '[1]',
        '[$row,]',
        '[,$row]',
        '[$row$row]',
        '[{"name":"Missing"}]',
        '[{"stream_id":3}]',
        '[{"stream_id":3,"name":[]}]',
        '[{"stream_id":3,"name":" //unsafe.invalid/path "}]',
        '[{"name":"Name","stream_id":-1}]',
        '[{"name":"https://unsafe.invalid","stream_id":3}]',
      ]) {
        expect(
          () => ArrayDecoder(live).accept(invalid),
          throwsA(ImportFailure.malformed),
        );
      }
      expect((ArrayDecoder(live)..accept('[$row')).complete, isFalse);
    },
  );

  group('transaction lifecycle', () {
    late MemoryDatabase db;
    late CredentialVault vault;
    setUp(() async {
      db = MemoryDatabase();
      addTearDown(db.close);
      vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(login);
    });
    XtreamCatalogue setup(
      Stream<List<int>> Function() bytes, {
      int status = 200,
    }) {
      final client = ScopedNetworkClient(
        FakeNetworkTransport(
          (_, attempt) => NetworkResponse(
            status,
            NetworkHeaders({}),
            attempt == 1 ? Stream.value(utf8.encode('[]')) : bytes(),
          ),
        ),
        OriginPolicy(),
        NetworkLimits(maxRetries: 0),
      );
      addTearDown(client.close);
      return XtreamCatalogue(db, client, vault);
    }

    test(
      'empty category response cannot wipe a saved provider group',
      () async {
        const kind = LibraryKind.live;
        final before = DateTime.utc(2026);
        db.beginSection(kind)
          ..stage([
            GroupRow('3', 'Old'),
            ListingRow('1', 'Local', groups: ['3']),
          ])
          ..commit(success: before);
        final repo = setup(
          () =>
              Stream.value(utf8.encode('[{"stream_id":2,"name":"Different"}]')),
        );
        final stages = <CatalogueStage>[];
        await expectLater(
          repo.importSection(Shelf.live, onStage: stages.add).drain<void>(),
          throwsA(ImportFailure.unexpectedEmpty),
        );
        expect(stages, [
          CatalogueStage.groups,
          CatalogueStage.listings,
          CatalogueStage.publication,
        ]);
        expect(db.groups(LibraryPage(kind)).single.id, '3');
        expect(db.listings(LibraryPage(kind)).single.id, '1');
        expect(db.lastSuccess(kind), before);
      },
    );
    test('busy storage fails before any catalogue request stage', () async {
      final write = db.beginLoad(LibraryKind.live);
      addTearDown(write.rollback);
      final stages = <CatalogueStage>[];
      final repo = setup(() => const Stream.empty());
      await expectLater(
        repo.importSection(Shelf.series, onStage: stages.add).drain<void>(),
        throwsA(ImportFailure.storage),
      );
      expect(stages, isEmpty);
    });
    test(
      'all secure read failures are local and never make provider requests',
      () async {
        final store = FakeVaultStore();
        final reader = store.open(VaultAccount.generate());
        addTearDown(reader.close);
        await reader.replace(login);
        final transport = FakeNetworkTransport(
          (_, _) => throw StateError('Unexpected request'),
        );
        final client = ScopedNetworkClient(
          transport,
          OriginPolicy(),
          NetworkLimits(maxRetries: 0),
        );
        addTearDown(client.close);
        const codes = {
          VaultFailure.missing: 'LI301',
          VaultFailure.inaccessible: 'LI302',
          VaultFailure.denied: 'LI303',
          VaultFailure.invalid: 'LI304',
          VaultFailure.failed: 'LI305',
          VaultFailure.cleanupRequired: 'LI306',
          VaultFailure.closed: 'LI307',
        };
        expect(codes.keys, unorderedEquals(VaultFailure.values));
        for (final entry in codes.entries) {
          store.failure = entry.key;
          for (final detailed in [false, true]) {
            final repo = XtreamCatalogue(
              db,
              client,
              reader,
              detailedImportErrors: detailed,
            );
            await expectLater(
              repo.importSection(Shelf.live).drain<void>(),
              throwsA(
                detailed
                    ? isA<ImportIssue>()
                          .having((e) => e.code, 'code', entry.value)
                          .having(
                            (e) => e.failure,
                            'family',
                            ImportFailure.storage,
                          )
                          .having((e) => e.step, 'step', ImportStep.login)
                    : ImportFailure.storage,
              ),
            );
          }
        }
        expect(transport.requests, 0);
        expect(db.count(LibraryKind.live), isNull);
      },
    );

    test(
      'typed request and publication failures keep the prior snapshot',
      () async {
        final saved = DateTime.utc(2027);
        db.beginSection(LibraryKind.live)
          ..stage([ListingRow('a', 'Earlier')])
          ..commit(success: saved);
        for (final (error, code) in <(Object?, String)>[
          (NetworkFailure.offline, 'LI421'),
          (NetworkFailure.timeout, 'LI422'),
          (NetworkFailure.tls, 'LI424'),
          (NetworkFailure.refused, 'LI425'),
          (NetworkRefusal.nonPublicAddress, 'LI448'),
          (NetworkFailure.invalidResponse, 'LI426'),
          (403, 'LI412'),
          (503, 'LI413'),
          (null, 'LI615'),
        ]) {
          final client = ScopedNetworkClient(
            FakeNetworkTransport((_, _) {
              if (error != null && error is! int) throw error;
              return NetworkResponse(
                error as int? ?? 200,
                NetworkHeaders({}),
                Stream.value(
                  utf8.encode(error == null ? '[]' : 'private-marker'),
                ),
              );
            }),
            OriginPolicy(),
            NetworkLimits(maxRetries: 0),
          );
          addTearDown(client.close);
          final repo = XtreamCatalogue(
            db,
            client,
            vault,
            detailedImportErrors: true,
          );
          await expectLater(
            repo.importSection(Shelf.live).drain<void>(),
            throwsA(isA<ImportIssue>().having((e) => e.code, 'code', code)),
          );
          expect(db.lastSuccess(LibraryKind.live), saved);
          expect(
            db.listings(LibraryPage(LibraryKind.live)).single.title,
            'Earlier',
          );
        }
        expect(libraryOpenIssue(StateError('private-marker')).code, 'LI299');
        expect(libraryOpenIssue(DatabaseFailure.migration).code, 'LI233');
      },
    );

    test('empty arrays publish once with zero rows', () async {
      final repo = setup(() => Stream.value(utf8.encode('[]')));
      expect(await repo.importSection(Shelf.live).toList(), isEmpty);
      expect(db.count(LibraryKind.live), 0);
    });
    test(
      'large array crosses chunks, then a later duplicate invalidates all rows',
      () async {
        final rows = List.generate(
          3600,
          (i) => {'stream_id': i + 1, 'name': 'Community station $i'},
        );
        final repo = setup(
          () => Stream.value(utf8.encode(jsonEncode([...rows, rows.first]))),
        );
        final progress = <int>[];
        await expectLater(
          repo.importSection(Shelf.live).forEach(progress.add),
          throwsA(ImportFailure.malformed),
        );
        expect(progress.first, 500);
        expect(db.count(LibraryKind.live), isNull);
        db.beginSection(LibraryKind.live).rollback();
      },
    );
    test(
      'cancellation after staged progress preserves prior publication',
      () async {
        db.beginSection(LibraryKind.live)
          ..stage([ListingRow('2', 'Original')])
          ..commit();
        final repo = setup(
          () => Stream.value(utf8.encode('[{"name":"New","stream_id":3}]')),
        );
        await expectLater(
          repo.importSection(Shelf.live).forEach((_) => repo.cancel()),
          throwsA(ImportFailure.cancelled),
        );
        expect(
          db.listings(LibraryPage(LibraryKind.live)).single.title,
          'Original',
        );
        db.beginSection(LibraryKind.live).rollback();
      },
    );
    test(
      'interruption is distinct from malformed data and access denial',
      () async {
        for (final code in [200, 401, 503]) {
          final repo = setup(
            () => Stream.error(NetworkFailure.interrupted),
            status: code,
          );
          await expectLater(
            repo.importSection(Shelf.movies).drain<void>(),
            throwsA(
              code == 401 ? ImportFailure.denied : ImportFailure.unreachable,
            ),
          );
          expect(db.count(LibraryKind.movies), isNull);
        }
      },
    );
  });
}
