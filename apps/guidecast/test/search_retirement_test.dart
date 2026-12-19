import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:guidecast/windows_search.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/search.dart';
import 'package:test/test.dart';

void main() {
  for (final mode in ['one-shot', 'comparison', 'Windows']) {
    final windows = mode == 'Windows';
    test('$mode reader drains before reset and writable close', () async {
      final root = Directory.systemTemp.createTempSync('search_retirement_');
      addTearDown(() => root.deleteSync(recursive: true));
      final path = '${root.path}/library.sqlite';
      final samples = <SearchSnapshotTiming>[];
      final db = openLocalDatabase(path, onSearchTiming: samples.add);
      addTearDown(db.close);
      final source = windows ? windowsSearch(db) : StoredSearch(db);
      addTearDown(source.retire);
      final query = SearchQuery('coast');
      final group = LibraryKey(LibraryKind.movies, 'a');
      void publish(String suffix) {
        db.beginSection(LibraryKind.movies)
          ..stage([
            GroupRow('a', 'Synthetic'),
            ListingRow('1', 'Coast $suffix', groups: ['a']),
            ListingRow('2', 'Other'),
          ])
          ..commit();
      }

      Future<void> exercise() async {
        publish('initial');
        db.setProtected(group, enabled: true);
        expect((await source.read(query).single).hits, isEmpty);
        db.unlockGroup(group);
        final hit = (await source.read(query).single).hits.single;
        expect(hit.title, 'Coast initial');
        db.relockGroups();
        expect(source.allows(hit), isFalse);
        expect((await source.read(query).single).hits, isEmpty);
        db.unlockGroup(group);
        publish('updated');
        expect(
          (await source.read(query).single).hits.single.title,
          'Coast updated',
        );

        // Let the serial queue dispatch one isolate request. The second
        // request and a cancelled subscription must never reach SQLite.
        final active = expectLater(
          source.read(query).single,
          throwsA(SearchFailure.closed),
        );
        await Future<void>.microtask(() {});
        final queued = expectLater(
          source.read(query).single,
          throwsA(SearchFailure.closed),
        );
        final cancelled = source
            .read(query)
            .listen((_) => fail('Cancelled page delivered'));
        final cancellation = cancelled.cancel();
        expect(samples, hasLength(4));
        final closing = source.retire();
        expect(source.retire(), same(closing));
        await closing;
        expect(samples, hasLength(5));
        await Future.wait([active, queued, cancellation]);
      }

      if (mode == 'comparison') {
        final scope = await compareCachedSearch(db, exercise);
        expect(scope.attempts, 5);
      } else {
        await exercise();
      }

      db.markResetPending();
      db.reset(keepPending: true);
      db.reset();
      publish('replacement');
      await expectLater(
        source.read(query).single,
        throwsA(SearchFailure.closed),
      );
      expect(samples, hasLength(5));
      db.close();
      expect(File('$path-wal').existsSync(), isFalse);
      expect(File('$path-shm').existsSync(), isFalse);
      final renamed = File(path).renameSync('${root.path}/reopened.sqlite');
      final reopened = openLocalDatabase(renamed.path);
      addTearDown(reopened.close);
      final fresh = windows ? windowsSearch(reopened) : StoredSearch(reopened);
      addTearDown(fresh.retire);
      expect(
        (await fresh.read(query).single).hits.single.title,
        'Coast replacement',
      );
      await fresh.retire();
    });
  }
}
