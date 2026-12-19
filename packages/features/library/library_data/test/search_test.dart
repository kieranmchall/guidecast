import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/search.dart';
import 'package:test/test.dart';

void main() {
  test('retirement seals buffered pages and late subscriptions', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    void publish() {
      db.beginSection(LibraryKind.movies)
        ..stage([ListingRow('1', 'Movie')])
        ..commit();
    }

    publish();
    final source = StoredSearch(db);
    final query = SearchQuery('movie');
    final deferred = source.read(query);
    final buffered =
        source
            .read(query)
            .listen(
              (_) => fail('Retired page delivered'),
              onError: expectAsync1(
                (Object error) => expect(error, SearchFailure.closed),
              ),
            )
          ..pause();
    addTearDown(buffered.cancel);
    // The second read cannot finish until the paused page has been queued.
    final hit = (await source.read(query).single).hits.single;
    final changes = source.changes.listen(
      (_) => fail('Retired source refreshed'),
    );
    addTearDown(changes.cancel);

    final drained = source.retire();
    expect(source.retire(), same(drained));
    expect(source.resolve(hit), isNull);
    expect(source.allows(hit), isFalse);
    await drained;
    db.reset();
    publish();
    buffered.resume();
    await expectLater(deferred.single, throwsA(SearchFailure.closed));
    await expectLater(source.read(query).single, throwsA(SearchFailure.closed));
    expect(source.allows(hit), isFalse);
    expect((await StoredSearch(db).read(query).single).hits.single, hit);
  });

  test(
    'rechecking after database closure preserves the storage cause',
    () async {
      final db = MemoryDatabase();
      db.beginSection(LibraryKind.movies)
        ..stage([ListingRow('1', 'Movie')])
        ..commit();
      final source = StoredSearch(db);
      final hit = (await source.read(SearchQuery('movie')).single).hits.single;
      db.close();
      expect(() => source.allows(hit), throwsA(SearchFailure.closed));
      expect(() => source.resolve(hit), throwsA(SearchFailure.closed));
      await expectLater(
        source.read(SearchQuery('movie')).single,
        throwsA(SearchFailure.closed),
      );
    },
  );

  test(
    'a stale slot cannot authorize a replacement feed, title or membership',
    () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      final search = StoredSearch(db);
      const live = LibraryKind.live;
      final now = DateTime.utc(2027);
      db.beginSection(live)
        ..stage([
          GroupRow('a', 'Visible'),
          GroupRow('b', 'Restricted'),
          ListingRow('1', 'Station', groups: ['a', 'b'], guideId: 'station'),
        ])
        ..commit();
      void publish(GuideSource source, String title) {
        db.beginGuide(source)
          ..stage([
            GuideStation('station'),
            GuideInterval(
              'station',
              now,
              now.add(const Duration(hours: 1)),
              title,
            ),
            GuideInterval(
              'station',
              now,
              now.add(const Duration(hours: 1)),
              'Conflicting title',
            ),
          ])
          ..commit(now);
      }

      for (final feed in GuideSource.values) {
        publish(feed, 'Shared title');
      }
      Future<SearchHit> lookup() async =>
          (await search.read(SearchQuery('title')).single).hits.single;
      final first = await lookup();
      expect(search.allows(first), isTrue);
      db.saveGuideSettings(
        '1',
        const GuideSettings(manual: (source: GuideSource.extra, id: 'station')),
      );
      expect(search.allows(first), isFalse);
      final next = await lookup();
      expect(next.title, first.title);
      expect(search.allows(next), isTrue);
      publish(GuideSource.extra, 'New title');
      expect(search.allows(next), isFalse);
      final current = await lookup();
      final key = LibraryKey(live, 'b');
      db.setProtected(key, enabled: true);
      expect(search.allows(current), isFalse);
      db.unlockGroup(key);
      expect(search.allows(current), isTrue);
      db.relockGroups();
      expect(search.allows(current), isFalse);
      expect((await search.read(SearchQuery('title')).single).visible, isFalse);
    },
  );

  test('case folding, hidden groups, mixed locks, bounded per-type results and guide privacy', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    final source = StoredSearch(db);
    final now = DateTime.utc(2026);
    db.beginGuide(GuideSource.provider)
      ..stage([
        for (var i = 0; i < 10; i++) ...[
          GuideStation('$i'),
          GuideInterval(
            '$i',
            now,
            now.add(const Duration(hours: 1)),
            'Night programme',
          ),
        ],
      ])
      ..commit(now);
    expect((await source.read(SearchQuery('')).single).visible, isFalse);
    for (final kind in LibraryKind.values) {
      db.beginSection(kind)
        ..stage([
          GroupRow('open', 'Open'),
          GroupRow('secret', 'Locked'),
          ListingRow('secret', 'Night protected', groups: ['open', 'secret']),
          for (var i = 0; i < 10; i++)
            ListingRow('$i', 'Night $i', groups: ['open'], guideId: '$i'),
        ])
        ..commit();
      db.setProtected(LibraryKey(kind, 'secret'), enabled: true);
      db.changeGroup(LibraryKey(kind, 'open'), GroupChange.hide);
    }
    expect((await source.read(SearchQuery('')).single).visible, isTrue);
    final first = await source.read(SearchQuery(' NiGHT ')).single;
    expect(first.more, isTrue);
    expect(first.hits.length, 4 * SearchQuery.limit);
    expect(first.hits.every((h) => h.id != 'secret'), isTrue);
    final next = await source
        .read(SearchQuery('Night', offset: SearchQuery.limit))
        .single;
    expect(next.more, isFalse);
    expect(next.hits, hasLength(16));

    expect((await source.read(SearchQuery('missing')).single).hits, isEmpty);
    db.markResetPending();
    expect((await source.read(SearchQuery('night')).single).visible, isFalse);
  });
}
