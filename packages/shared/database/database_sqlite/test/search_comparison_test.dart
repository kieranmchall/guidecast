import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  late String path;
  late LocalDatabase db;
  late List<SearchSnapshotTiming> samples;
  final group = LibraryKey(LibraryKind.movies, 'a');
  Future<LibraryMatches> read([String query = 'coast']) =>
      db.search.read(query, offset: 0, limit: 7);
  void publish(String suffix) {
    final tx = db.beginSection(LibraryKind.movies);
    tx.stage([
      GroupRow('a', 'Synthetic'),
      ListingRow('1', 'Coast $suffix', groups: ['a']),
      ListingRow('2', 'Other'),
    ]);
    tx.commit();
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('comparison_');
    path = '${root.path}/library.sqlite';
    samples = [];
    db = openLocalDatabase(path, onSearchTiming: samples.add);
    publish('before');
    db.setProtected(group, enabled: true);
  });
  tearDown(() {
    db.close();
    root.deleteSync(recursive: true);
  });

  test('keeps grants request-local and discards in-flight relocks', () async {
    final other = openLocalDatabase(path);
    addTearDown(other.close);
    final timings = await compareCachedSearch(db, () async {
      expect((await read()).titles[LibraryKind.movies], isEmpty);
      db.unlockGroup(group);
      expect(
        (await read()).titles[LibraryKind.movies]!.single.title,
        'Coast before',
      );
      final separate = await other.search.read('coast', offset: 0, limit: 7);
      expect(separate.titles[LibraryKind.movies], isEmpty);
      final pending = read();
      db.relockGroups();
      await expectLater(pending, throwsA(DatabaseFailure.finished));
      expect((await read()).titles[LibraryKind.movies], isEmpty);
      db.unlockGroup(group);
      await expectLater(read('x' * 1025), throwsA(DatabaseFailure.invalid));
      db.relockGroups();
      expect((await read()).titles[LibraryKind.movies], isEmpty);
    });
    expect(timings.attempts, 6);
    expect(samples, hasLength(5));
    for (final sample in samples) {
      expect(sample.entered, sample.opened);
      expect(sample.ended, sample.closed);
      expect(sample.received, greaterThanOrEqualTo(sample.closed));
    }
  });

  test(
    'releases each read mark and observes a replacement on the same handle',
    () async {
      final monitor = sqlite3.open(path);
      addTearDown(monitor.close);
      db.unlockGroup(group);
      final before = await read();
      await compareCachedSearch(db, () async {
        expect((await read()).titles, before.titles);
        publish('after');
        final checkpoint = monitor
            .select('PRAGMA main.wal_checkpoint(PASSIVE)')
            .single;
        expect(checkpoint['log'], greaterThan(0));
        expect(checkpoint['checkpointed'], checkpoint['log']);
        expect(
          (await read()).titles[LibraryKind.movies]!.single.title,
          'Coast after',
        );
      });
      expect(
        (await read()).titles[LibraryKind.movies]!.single.title,
        'Coast after',
      );
    },
  );

  test(
    'rejects nested scopes, concurrent reads and untraced handles',
    () async {
      final other = openLocalDatabase(path);
      addTearDown(other.close);
      await expectLater(
        compareCachedSearch(other, () async {}),
        throwsA(DatabaseFailure.invalid),
      );
      await compareCachedSearch(db, () async {
        await expectLater(
          compareCachedSearch(db, () async {}),
          throwsA(DatabaseFailure.busy),
        );
        final pending = read();
        await expectLater(read(), throwsA(DatabaseFailure.busy));
        expect((await pending).titles[LibraryKind.movies], isEmpty);
      });
    },
  );

  test(
    'awaits failed scope shutdown before reset and file replacement',
    () async {
      db.unlockGroup(group);
      await expectLater(
        compareCachedSearch(db, () async {
          expect((await read()).titles[LibraryKind.movies], hasLength(1));
          throw DatabaseFailure.finished;
        }),
        throwsA(DatabaseFailure.finished),
      );
      db.reset(keepPending: true);
      await compareCachedSearch(db, () async {
        expect((await read()).visible, isFalse);
      });
      db.close();
      expect(File('$path-wal').existsSync(), isFalse);
      File(path).renameSync('${root.path}/retired.sqlite');
      db = openLocalDatabase(path, onSearchTiming: samples.add);
      await compareCachedSearch(db, () async {
        expect((await read()).visible, isFalse);
      });
    },
  );

  test('pending reset hides existing entries even with a grant', () async {
    db.unlockGroup(group);
    await compareCachedSearch(db, () async {
      expect((await read()).titles[LibraryKind.movies], hasLength(1));
      final page = read();
      db.markResetPending();
      await expectLater(page, throwsA(DatabaseFailure.finished));
      expect((await read()).visible, isFalse);
    });
    expect(db.resetPending, isTrue);
    expect((await read()).visible, isFalse);
  });

  test('early scope exit discards the outstanding page before reuse', () async {
    db.unlockGroup(group);
    late Future<void> discarded;
    await compareCachedSearch(db, () async {
      discarded = expectLater(read(), throwsA(DatabaseFailure.finished));
    });
    await discarded;
    expect(samples, isEmpty);
    await compareCachedSearch(db, () async {
      expect((await read()).titles[LibraryKind.movies], hasLength(1));
    });
  });

  test('close and reset invalidate a dispatched page', () async {
    db.unlockGroup(group);
    await compareCachedSearch(db, () async {
      final first = read();
      db.reset();
      await expectLater(first, throwsA(DatabaseFailure.finished));
      expect((await read()).visible, isFalse);
      publish('replacement');
      final last = read();
      db.close();
      await expectLater(last, throwsA(DatabaseFailure.closed));
    });
    // If the read-only worker closed last, SQLite can leave the committed
    // WAL in place. Reopen normally and verify the durable replacement
    // before checking for leaked handles on the final writable close.
    db = openLocalDatabase(path);
    expect(
      (await read()).titles[LibraryKind.movies]!.single.title,
      'Coast replacement',
    );
    db.close();
    expect(File('$path-wal').existsSync(), isFalse);
  });
}
