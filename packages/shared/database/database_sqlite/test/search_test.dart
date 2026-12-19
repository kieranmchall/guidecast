import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  test(
    'timed snapshots match untraced reads and measure a discarded relock',
    () async {
      final dir = Directory.systemTemp.createTempSync('guidecast_probe_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/probe.sqlite';
      final times = <SearchSnapshotTiming>[];
      final db = openLocalDatabase(path, onSearchTiming: times.add);
      addTearDown(db.close);
      final tx = db.beginSection(LibraryKind.movies);
      tx.stage([
        GroupRow('a', 'Synthetic'),
        ListingRow('1', 'Private fixture', groups: ['a']),
      ]);
      tx.commit();
      final group = LibraryKey(LibraryKind.movies, 'a');
      db.setProtected(group, enabled: true);
      db.unlockGroup(group);
      final other = openLocalDatabase(path);
      addTearDown(other.close);
      Future<LibraryMatches> read(LocalDatabase target) =>
          target.search.read('fixture', offset: 0, limit: 7);
      expect((await read(other)).visible, isFalse);
      other.unlockGroup(group);
      final expected = await read(other);
      expect(times, isEmpty);
      final actual = await read(db);
      expect(actual.titles, expected.titles);
      expect(actual.titles[LibraryKind.movies]!.single.id, '1');
      final pending = read(db);
      db.relockGroups();
      await expectLater(pending, throwsA(DatabaseFailure.finished));
      expect((await read(db)).visible, isFalse);
      expect(times, hasLength(3));
      var last = 0;
      for (final t in times) {
        for (final mark in [
          t.start,
          t.sent,
          t.entered,
          t.opened,
          t.ready,
          t.queried,
          t.ended,
          t.closed,
          t.received,
        ]) {
          expect(mark, greaterThanOrEqualTo(last));
          last = mark;
        }
        expect(t.received, greaterThan(t.start));
        expect(t.toString(), isNot(contains('fixture')));
      }
    },
  );
  test(
    'failed reads close their snapshot without a completion sample',
    () async {
      final dir = Directory.systemTemp.createTempSync('guidecast_read_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/probe.sqlite';
      final samples = <SearchSnapshotTiming>[];
      final db = openLocalDatabase(path, onSearchTiming: samples.add);
      addTearDown(db.close);
      final monitor = sqlite3.open(path);
      addTearDown(monitor.close);
      void publish(String title) {
        final tx = db.beginSection(LibraryKind.movies);
        tx.stage([ListingRow('1', title)]);
        tx.commit();
      }

      publish('Before');
      // The adapter rejects an oversized query after checking visibility
      // inside the read transaction. The normal END path cannot run here.
      await expectLater(
        db.search.read('x' * 1025, offset: 0, limit: 7),
        throwsA(DatabaseFailure.invalid),
      );
      expect(samples, isEmpty);
      publish('After');
      final status = monitor
          .select('PRAGMA main.wal_checkpoint(PASSIVE)')
          .single;
      expect(status['log'], greaterThan(0));
      expect(status['checkpointed'], status['log']);
      final page = await db.search.read('after', offset: 0, limit: 7);
      expect(page.titles[LibraryKind.movies]!.single.title, 'After');
      expect(samples, hasLength(1));
    },
  );

  test('large reads stay asynchronous, isolate session grants and reject pending relocks', () async {
    final dir = Directory.systemTemp.createTempSync('guidecast_search_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/library.sqlite';
    final db = openLocalDatabase(path);
    addTearDown(db.close);
    final tx = db.beginSection(LibraryKind.movies);
    tx.stage([GroupRow('a', 'Saved')]);
    for (var start = 0; start < 12000; start += 100) {
      tx.stage([
        for (var id = start; id < start + 100; id++)
          ListingRow('$id', 'Movie $id', groups: ['a']),
      ]);
    }
    tx.commit();
    final group = LibraryKey(LibraryKind.movies, 'a');
    db.setProtected(group, enabled: true);
    db.unlockGroup(group);
    final other = openLocalDatabase(path);
    addTearDown(other.close);
    Future<LibraryMatches> read(LocalDatabase database, String text) =>
        database.search.read(text, offset: 0, limit: 7);
    expect((await read(other, 'movie')).visible, isFalse);
    expect((await read(db, 'movie')).titles[LibraryKind.movies], hasLength(7));
    expect(
      (await read(db, 'movie 11999')).titles[LibraryKind.movies]!.single.id,
      '11999',
    );
    final pending = read(db, 'movie 11999');
    db.relockGroups();
    await expectLater(pending, throwsA(DatabaseFailure.finished));
    expect((await read(db, 'movie')).visible, isFalse);
  });
}
