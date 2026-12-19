import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/home.dart';
import 'package:library_domain/home.dart';

void main() {
  for (final sqlite in [false, true]) {
    test(
      'Home rechecks after relock without gaps or skipped pages, SQLite=$sqlite',
      () {
        final dir = Directory.systemTemp.createTempSync('home_rows_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final db = sqlite
            ? openLocalDatabase('${dir.path}/library.sqlite')
            : MemoryDatabase();
        addTearDown(db.close);
        final ids = List.generate(81, (i) => i + 1);
        // Deny two whole preview pages at each end and several individual
        // titles in the middle. Recently added runs in reverse favourite order.
        bool locked(int i) => i <= 12 || i > 69 || i % 9 == 0;
        for (final kind in LibraryKind.values) {
          db.beginSection(kind)
            ..stage([
              GroupRow('locked', 'Private'),
              for (final i in ids)
                ListingRow(
                  '$i',
                  'Synthetic $i',
                  format: 'mp4',
                  groups: locked(i) ? ['locked'] : [],
                  added:
                      '${DateTime.utc(2026, 1, i).millisecondsSinceEpoch ~/ 1000}',
                ),
            ])
            ..commit();
          for (final i in ids) {
            db.save(LibraryKey(kind, '$i'), enabled: true);
            if (kind == LibraryKind.movies) {
              db.progress
                  .begin(ProgressKey.movie('$i'))
                  .save(
                    WatchProgress.resume(
                      const Duration(minutes: 1),
                      DateTime.utc(2026, 1, i),
                    ),
                  );
            }
          }
          final group = LibraryKey(kind, 'locked');
          db.setProtected(group, enabled: true);
          db.unlockGroup(group);
        }
        // Mirror the host's per-item session gate. The database applies the
        // same listing access rule before LIMIT and OFFSET on all six shelves.
        var away = false;
        final feed = homeFeed(
          db,
          (item) =>
              !away &&
              db.canAccessListing(
                LibraryKey(
                  LibraryKind.values.byName(item.family.name),
                  item.id,
                ),
              ),
        );
        var page = feed.read();
        void traverse(Iterable<int> eligible) {
          for (final shelf in HomeShelf.values) {
            final newest =
                shelf == HomeShelf.unfinished ||
                shelf == HomeShelf.newSeries ||
                shelf == HomeShelf.newMovies;
            final expected = eligible.toList();
            final order = (newest ? expected.reversed : expected).toList();
            for (final i in order.asMap().keys) {
              page = feed.reveal(page, shelf, i, i);
              expect(
                page.rows[shelf]!.at(i)?.item.id,
                '${order[i]}',
                reason: '$shelf at $i',
              );
            }
            expect(page.rows[shelf]!.count, order.length);
            expect(page.rows[shelf]!.more, isFalse);
          }
        }

        traverse(ids);
        db.relockGroups();
        page = feed.read(page);
        traverse(ids.where((i) => !locked(i)));
        away = true;
        page = feed.read(page);
        expect(page.rows, isEmpty);
        away = false;
        page = feed.read(page);
        traverse(ids.where((i) => !locked(i)));
      },
    );
  }
}
