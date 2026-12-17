import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:guide_data/guide_data.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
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
