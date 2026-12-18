import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/search.dart';
import 'package:test/test.dart';

void main() {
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
