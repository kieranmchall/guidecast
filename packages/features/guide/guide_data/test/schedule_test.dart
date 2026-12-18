import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:guide_data/guide_data.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final class _DelayedVault implements CredentialVault {
  _DelayedVault(this.inner);
  final CredentialVault inner;
  final first = Completer<void>();
  int reads = 0;

  @override
  Future<T> read<T extends VaultSecret>(VaultKey<T> key) async {
    if (++reads == 1) {
      await first.future;
    }
    return inner.read(key);
  }

  @override
  Future<void> replace(VaultSecret candidate) => inner.replace(candidate);
  @override
  Future<void> delete(VaultKey<VaultSecret> key) => inner.delete(key);
  @override
  Future<void> clear() => inner.clear();
  @override
  void close() => inner.close();
}

void main() {
  test('the exact corrected search slot wins overlaps and keeps its synopsis when already loaded', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    final start = DateTime.utc(2027, 1, 1, 12);
    final before = start.subtract(const Duration(minutes: 30));
    final after = start.add(const Duration(minutes: 60));
    db.beginSection(LibraryKind.live)
      ..stage([ListingRow('1', 'Channel', guideId: 'a')])
      ..commit();
    db.beginGuide(GuideSource.provider)
      ..stage([
        GuideStation('a'),
        GuideInterval('a', before, after, 'Earlier'),
        GuideInterval(
          'a',
          start,
          after,
          'Target',
          description: 'Saved synopsis',
        ),
        GuideInterval('a', start, after, 'Conflicting'),
        GuideInterval(
          'a',
          start.add(const Duration(minutes: 20)),
          after,
          'Later',
        ),
      ])
      ..commit(start);
    db.saveGuideSettings('1', const GuideSettings(channel: 5));
    final result = (await db.search.read(
      'target',
      offset: 0,
      limit: 1,
    )).programmes.single;
    final target = result.start!;
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    final policy = OriginPolicy();
    final client = ScopedNetworkClient(
      FakeNetworkTransport((_, _) => fail('Local guide must stay offline')),
      policy,
      NetworkLimits(maxRetries: 0),
    );
    addTearDown(client.close);
    final source = LocalSchedule(
      db,
      ProviderGuide(db, client, vault),
      client,
      vault,
      policy,
      onlyChannel: '1',
      target: (title: result.title, start: target, slot: result.slot!),
    );
    final slots = source.readWindow(null, 0, 1, before, after).single.slots;
    final selected = slots.singleWhere((s) => s.contains(target));
    expect(selected.show?.title, 'Target');
    expect(selected.show?.description, 'Saved synopsis');
    expect(slots.singleWhere((s) => s.contains(start)).show?.title, 'Earlier');
    expect(
      slots
          .singleWhere(
            (s) => s.contains(target.add(const Duration(minutes: 20))),
          )
          .show
          ?.title,
      'Later',
    );
    db.saveGuideSettings('1', const GuideSettings(channel: 10));
    expect(source.readWindow(null, 0, 1, before, after), isEmpty);
  });

  test(
    'external logos are anonymous and neither origin can redirect',
    () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      const external = 'https://static.example.org';
      db.beginSection(LibraryKind.live)
        ..stage([
          ListingRow('1', 'Public', artwork: '$external/logo.webp'),
          ListingRow('2', 'External redirect', artwork: '$external/move.png'),
          ListingRow('3', 'Same-origin redirect', artwork: '/move.png'),
          ListingRow('4', 'Echo', artwork: '$external/synthetic-login.png'),
          ListingRow(
            '5',
            'Insecure',
            artwork: 'http://static.example.org/logo.png',
          ),
          ListingRow('6', 'Private', artwork: 'https://127.0.0.1/logo.png'),
        ])
        ..commit();
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials(
          'https://example.invalid',
          'synthetic-login',
          'synthetic-secret',
        ),
      );
      final seen = <NetworkRequest>[];
      final policy = OriginPolicy();
      final client = ScopedNetworkClient(
        FakeNetworkTransport((request, _) {
          seen.add(request);
          if (request.uri.path == '/move.png') {
            return NetworkResponse(
              302,
              NetworkHeaders({
                'location': ['/other.png'],
              }),
              const Stream.empty(),
            );
          }
          return NetworkResponse(200, NetworkHeaders({}), Stream.value([7]));
        }),
        policy,
        NetworkLimits(maxRetries: 0),
      );
      addTearDown(client.close);
      final source = LocalSchedule(
        db,
        ProviderGuide(db, client, vault),
        client,
        vault,
        policy,
      );
      addTearDown(source.cancelLogos);
      final start = DateTime.utc(2026);
      source.readWindow(null, 0, 6, start, start.add(const Duration(hours: 2)));
      expect(await source.logo('1'), [7]);
      for (final id in ['2', '3', '4', '5', '6']) {
        expect(await source.logo(id), isNull);
      }
      expect(seen.map((request) => request.uri.toString()), [
        '$external/logo.webp',
        '$external/move.png',
        'https://example.invalid/move.png',
      ]);
      expect(seen.map((request) => request.publicArtwork), [true, true, false]);
      for (final request in seen) {
        expect(request.allowRedirects, isFalse);
        expect(request.headers.isEmpty, isTrue);
        expect(request.body, isNull);
      }
    },
  );

  test('late vault read cannot cancel a newer logo on re-entry', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    db.beginSection(LibraryKind.live)
      ..stage([
        GroupRow('g', 'Stations'),
        GroupRow('x', 'Other'),
        ListingRow('1', 'News', groups: ['g'], artwork: '/news.png'),
        ListingRow('2', 'Elsewhere', groups: ['x']),
      ])
      ..commit();
    final vault = _DelayedVault(FakeVaultStore().open(VaultAccount.generate()));
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials(
        'https://example.invalid',
        'synthetic-login',
        'synthetic-secret',
      ),
    );
    final started = Completer<void>();
    final reply = Completer<NetworkResponse>();
    final transport = FakeNetworkTransport((request, _) {
      if (!started.isCompleted) started.complete();
      return reply.future;
    });
    final policy = OriginPolicy();
    final client = ScopedNetworkClient(
      transport,
      policy,
      NetworkLimits(maxRetries: 0),
    );
    addTearDown(client.close);
    final data = LocalSchedule(
      db,
      ProviderGuide(db, client, vault),
      client,
      vault,
      policy,
    );
    addTearDown(data.cancelLogos);
    final start = DateTime.utc(2026);
    void show(String group) {
      data.readWindow(group, 0, 1, start, start.add(const Duration(hours: 2)));
    }

    show('g');
    final stale = data.logo('1');
    show('x');
    show('g');
    final current = data.logo('1');
    expect(vault.reads, 1);
    vault.first.complete();
    await started.future;
    await Future<void>.delayed(Duration.zero);
    reply.complete(
      NetworkResponse(200, NetworkHeaders({}), Stream.value([4, 5])),
    );
    expect(await stale, isNull);
    expect(await current, [4, 5]);
    expect(vault.reads, 2);
    expect(await data.logo('1'), [4, 5]);
    expect(transport.requests, 1);
    db.setProtected(LibraryKey(LibraryKind.live, 'g'), enabled: true);
    expect(await data.logo('1'), isNull);
    expect(transport.requests, 1);
  });

  test(
    'burst scrolling keeps one vault read and drops obsolete windows',
    () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      db.beginSection(LibraryKind.live)
        ..stage([
          for (var i = 0; i < 100; i++)
            ListingRow('$i', 'Station $i', artwork: '/logo$i.png'),
        ])
        ..commit();
      final vault = _DelayedVault(
        FakeVaultStore().open(VaultAccount.generate()),
      );
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials(
          'https://example.invalid',
          'synthetic-login',
          'synthetic-secret',
        ),
      );
      final requested = <String>[];
      final policy = OriginPolicy();
      final client = ScopedNetworkClient(
        FakeNetworkTransport((request, _) {
          requested.add(request.uri.path);
          return NetworkResponse(200, NetworkHeaders({}), Stream.value([1]));
        }),
        policy,
        NetworkLimits(maxRetries: 0),
      );
      addTearDown(client.close);
      final source = LocalSchedule(
        db,
        ProviderGuide(db, client, vault),
        client,
        vault,
        policy,
      );
      addTearDown(source.cancelLogos);
      final start = DateTime.utc(2026);
      final results = <Future<List<int>?>>[];
      for (var offset = 0; offset < 100; offset += 4) {
        final rows = source.readWindow(
          null,
          offset,
          4,
          start,
          start.add(const Duration(hours: 2)),
        );
        for (final row in rows) {
          results.add(source.logo(row.id));
        }
        await Future<void>.delayed(Duration.zero);
      }
      expect(vault.reads, 1);
      expect(requested, isEmpty);
      expect(await Future.wait(results.take(96)), everyElement(isNull));
      vault.first.complete();
      expect(await Future.wait(results.skip(96)), everyElement(equals([1])));
      expect(vault.reads, 2);
      expect(
        requested,
        unorderedEquals([for (var i = 96; i < 100; i++) '/logo$i.png']),
      );
    },
  );

  test('only visible group rows, bounded same-origin logos, no tune or credentials', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    final store = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(store.close);
    await store.replace(
      ProviderCredentials(
        'https://example.invalid',
        'synthetic-login',
        'synthetic-secret',
      ),
    );
    final transport = FakeNetworkTransport((request, _) {
      expect(request.uri.host, 'example.invalid');
      expect(request.headers.isEmpty, isTrue);
      expect(request.uri.query, isEmpty);
      expect(request.uri.path, anyOf('/news.png', '/large.png'));
      return NetworkResponse(
        200,
        NetworkHeaders({}),
        Stream.value(
          request.uri.path == '/large.png' ? List.filled(300000, 1) : [1, 2, 3],
        ),
      );
    });
    final origins = OriginPolicy();
    final client = ScopedNetworkClient(
      transport,
      origins,
      NetworkLimits(maxRetries: 0),
    );
    addTearDown(client.close);
    db.beginSection(LibraryKind.live)
      ..stage([
        GroupRow('g', 'Stations'),
        GroupRow('x', 'Other'),
        ListingRow(
          '1',
          'News',
          groups: ['g'],
          artwork: '/news.png',
          guideId: 'news',
        ),
        ListingRow(
          '2',
          'Movies',
          guideId: 'movies',
          groups: ['g'],
          artwork: 'https://other.invalid/remote.png',
        ),
        ListingRow('3', 'Large', groups: ['g'], artwork: '/large.png'),
        ListingRow(
          '4',
          'Private',
          groups: ['g'],
          artwork: '/synthetic-login.png',
        ),
        ListingRow('5', 'Elsewhere', groups: ['x']),
      ])
      ..commit();
    final start = DateTime.utc(2026);
    final end = start.add(const Duration(hours: 2));
    db.beginGuide(GuideSource.provider)
      ..stage([
        GuideStation('news'),
        GuideInterval('news', start, end, 'Headlines'),
      ])
      ..commit(start);
    db.beginGuide(GuideSource.extra)
      ..stage([
        GuideStation('news'),
        GuideStation('movies'),
        GuideInterval('news', start, end, 'Other bulletin'),
        GuideInterval('movies', start, end, 'Extra film'),
      ])
      ..commit(start);
    final data = LocalSchedule(
      db,
      ProviderGuide(db, client, store),
      client,
      store,
      origins,
    );
    addTearDown(data.cancelLogos);
    final rows = data.readWindow('g', 0, 5, start, end);
    expect(rows, hasLength(4));
    expect(rows.first.slots.single.show?.title, 'Headlines');
    expect(rows[1].slots.single.show?.title, 'Extra film');
    expect(rows.last.slots.single.show, isNull);
    expect(transport.requests, 0);
    expect(await data.logo('1'), [1, 2, 3]);
    expect(await data.logo('1'), [1, 2, 3]);
    for (final id in ['2', '3', '4', '5']) {
      expect(await data.logo(id), isNull);
    }
    expect(transport.requests, 2);
    // When an import removes an icon, even a reused channel ID must
    // lose the previous image before an invalidation is processed.
    db.beginSection(LibraryKind.live)
      ..stage([
        GroupRow('g', 'Stations'),
        ListingRow('1', 'News', groups: ['g']),
      ])
      ..commit();
    data.readWindow('g', 0, 5, start, end);
    expect(await data.logo('1'), isNull);
    final group = LibraryKey(LibraryKind.live, 'g');
    db.setProtected(group, enabled: true);
    expect(await data.logo('1'), isNull);
    expect(data.readWindow('g', 0, 5, start, end), isEmpty);
    expect(transport.requests, 2);
    db.setProtected(group, enabled: false);
    db.changeGroup(group, GroupChange.hide);
    expect(data.readWindow('g', 0, 5, start, end), isEmpty);
  });
}
