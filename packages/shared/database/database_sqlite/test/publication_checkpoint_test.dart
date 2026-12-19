import 'dart:async';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_sqlite/src/publication_checkpoint.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

enum _Reader { retired, pinned, expired }

void main() {
  test('a small commit never asks readers to drain', () async {
    final dir = Directory.systemTemp.createTempSync('guidecast_small_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final timings = <PublicationTiming>[];
    final db = openLocalDatabase(
      '${dir.path}/small.sqlite',
      onPublicationTiming: timings.add,
    );
    addTearDown(db.close);
    final pending = (db as SnapshotOwner).readers.begin();
    final load = db.beginLoad(LibraryKind.movies);
    await load.add([ListingRow('1', 'Small')]);
    await load.finish();
    expect(pending.invalidated, isFalse);
    final guide = db.beginGuideLoad(GuideSource.provider);
    final at = DateTime.utc(2027);
    await guide.add([
      GuideStation('s'),
      GuideInterval('s', at, at.add(const Duration(hours: 1)), 'First'),
    ]);
    await guide.finish(success: DateTime.utc(2027));
    expect(timings, hasLength(2));
    for (final timing in timings) {
      expect(timing.committing, lessThanOrEqualTo(timing.committed));
      expect(timing.committed, lessThanOrEqualTo(timing.closing));
      expect(timing.closing, lessThanOrEqualTo(timing.closed));
      expect(timing.drain, isNull);
      expect(timing.passive, isNull);
    }
    expect(timings.first.closed, lessThanOrEqualTo(timings.last.committing));
    await pending.run(() async {});
  });
  test(
    'a failed read releases both writers without waiting for later reads',
    () async {
      final readers = SnapshotReaders();
      final previous = readers.begin();
      final catalogue = Completer<void>();
      final guide = Completer<void>();
      var released = 0;
      readers.drain(catalogue.future, () => released++);
      readers.drain(guide.future, () => released++);
      final later = readers.begin();
      await expectLater(
        previous.run<int>(() async => throw DatabaseFailure.storage),
        throwsA(DatabaseFailure.storage),
      );
      expect(released, 2);
      catalogue.complete();
      guide.complete();
      expect(await later.run(() async => 1), 1);
    },
  );

  test('an expired writer detaches without reviving an old result', () async {
    final readers = SnapshotReaders();
    final previous = readers.begin();
    readers.drain(Future.value(), () => fail('Expired writer'));
    await Future<void>.delayed(Duration.zero);
    await expectLater(
      previous.run(() async => 1),
      throwsA(DatabaseFailure.finished),
    );
  });

  test(
    'retired snapshots reject before either writer finishes maintenance',
    () async {
      final readers = SnapshotReaders();
      final old = readers.begin();
      final catalogue = Completer<void>();
      final guide = Completer<void>();
      var released = 0;
      readers.drain(catalogue.future, () => released++);
      readers.drain(guide.future, () => released++);
      final later = readers.begin();
      var rejected = false;
      final result = expectLater(
        old.run(() async => 1),
        throwsA(DatabaseFailure.finished),
      ).then((_) => rejected = true);
      await Future<void>.delayed(Duration.zero);
      final rejectedBeforeClose = rejected;
      catalogue.complete();
      guide.complete();
      await result;
      expect(released, 2);
      expect(rejectedBeforeClose, isTrue);
      expect(await later.run(() async => 2), 2);
    },
  );

  test(
    'a large guide publishes before maintenance and checkpoints on expiry',
    () async {
      final dir = Directory.systemTemp.createTempSync('guidecast_guide_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/guide.sqlite';
      final timings = <PublicationTiming>[];
      final db = openLocalDatabase(path, onPublicationTiming: timings.add);
      addTearDown(db.close);
      final monitor = sqlite3.open(path);
      addTearDown(monitor.close);
      expect(sqlite3.version.versionNumber, greaterThanOrEqualTo(3054000));
      final source = GuideSource.provider;
      final load = db.beginGuideLoad(source);
      final at = DateTime.utc(2027);
      await load.add([GuideStation('s')]);
      final description = 'a' * 1024;
      for (var start = 0; start < 5000; start += 100) {
        await load.add([
          for (var id = start; id < start + 100; id++)
            GuideInterval(
              's',
              at.add(Duration(minutes: id)),
              at.add(Duration(minutes: id + 1)),
              'Guide $id',
              description: description,
            ),
        ]);
      }
      // No SQLite read mark is pinned. A normal automatic checkpoint would
      // already have copied every frame before the change arrived.
      final pending = (db as SnapshotOwner).readers.begin();
      final events = <DatabaseChange>[];
      final published = Completer<void>();
      final changes = db.changes.listen((event) {
        events.add(event);
        if (!published.isCompleted) published.complete();
      });
      addTearDown(changes.cancel);
      final publication = load.finish(success: at);
      await published.future;
      expect(pending.invalidated, isTrue);
      expect(timings, isEmpty);
      expect(db.guideSuccess(source), at);
      expect(() => db.beginGuideLoad(source), throwsA(DatabaseFailure.busy));
      expect(db.reset, throwsA(DatabaseFailure.busy));
      final before = monitor.select('PRAGMA wal_checkpoint(NOOP)').single;
      expect(before['log'], greaterThanOrEqualTo(1000));
      expect(before['checkpointed'], lessThan(before['log'] as int));
      // Expire the permit but leave the WAL free for the mandatory attempt.
      await publication;
      expect(timings.single.passive, isNotNull);
      expect(events, [DatabaseChange.guide]);
      final after = monitor.select('PRAGMA wal_checkpoint(NOOP)').single;
      expect(after['checkpointed'], after['log']);
      await expectLater(
        pending.run(() async => 1),
        throwsA(DatabaseFailure.finished),
      );
    },
  );

  for (final mode in _Reader.values) {
    test('large WAL publication with an older reader in $mode', () async {
      final dir = Directory.systemTemp.createTempSync('guidecast_wal_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/library.sqlite';
      final timings = <PublicationTiming>[];
      final db = openLocalDatabase(path, onPublicationTiming: timings.add);
      addTearDown(db.close);
      final monitor = sqlite3.open(path);
      addTearDown(monitor.close);
      final reader = sqlite3.open(path, mode: OpenMode.readOnly);
      addTearDown(reader.close);
      final payload = 'a' * 1024;
      Future<void> publish(String title) async {
        final tx = db.beginLoad(LibraryKind.movies);
        for (var start = 0; start < 5000; start += 100) {
          await tx.add([
            for (var id = start; id < start + 100; id++)
              ListingRow('$id', '$title $id', summary: payload),
          ]);
        }
        await tx.finish();
      }

      await publish('Before');
      expect(timings.single.passive, isNotNull);
      reader.execute('BEGIN');
      String first() =>
          reader
                  .select(
                    'SELECT title FROM channels ORDER BY position LIMIT 1',
                  )
                  .single['title']
              as String;
      expect(first(), 'Before 0');
      final events = <DatabaseChange>[];
      final changes = db.changes.listen(events.add);
      addTearDown(changes.cancel);
      // Hold an actual read transaction across the worker's commit. The
      // same per-store registry as search controls its lifetime. No timing
      // assumption about when the commit runs or how long a scan takes.
      final registry = (db as SnapshotOwner).readers;
      final previous = registry.begin();
      final release = Completer<void>();
      final rejected = expectLater(
        previous.run(() async {
          await release.future;
          final title = first();
          if (mode == _Reader.retired) reader.execute('ROLLBACK');
          return title;
        }),
        throwsA(DatabaseFailure.finished),
      );
      var finished = false;
      final publication = publish('After').whenComplete(() => finished = true);
      while (!previous.invalidated && !finished) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      if (mode == _Reader.expired) {
        // The worker must finish even if a snapshot never sends its reply.
        await publication;
        release.complete();
      } else {
        release.complete();
        expect(events, [DatabaseChange.catalogue]);
        expect(
          () => db.beginLoad(LibraryKind.movies),
          throwsA(DatabaseFailure.busy),
        );
        await publication;
      }
      expect(previous.invalidated, isTrue);
      expect(timings, hasLength(2));
      final timing = timings.last;
      final (from, until) = timing.drain!;
      expect(timing.committed, lessThanOrEqualTo(from));
      expect(from, lessThanOrEqualTo(until));
      expect(until, lessThanOrEqualTo(timing.closing));
      final (start, end) = timing.passive!;
      expect(until, lessThanOrEqualTo(start));
      expect(start, lessThanOrEqualTo(end));
      expect(end, lessThanOrEqualTo(timing.closing));
      await rejected;
      await Future<void>.delayed(Duration.zero);
      expect(events, [DatabaseChange.catalogue]);
      final frames = monitor.select('PRAGMA wal_checkpoint(NOOP)').single;
      expect(frames['log'], greaterThanOrEqualTo(1000));
      if (mode != _Reader.retired) {
        expect(frames['checkpointed'], lessThan(frames['log'] as int));
        expect(first(), 'Before 0');
        reader.execute('ROLLBACK');
        // The next writer must account for the outstanding log, even
        // when its own change is well below the automatic threshold.
        final small = db.beginLoad(LibraryKind.live);
        await small.add([ListingRow('1', 'Live')]);
        await small.finish();
        expect(timings.last.passive, isNotNull);
        final next = monitor.select('PRAGMA wal_checkpoint(NOOP)').single;
        expect(next['checkpointed'], next['log']);
      } else {
        expect(frames['checkpointed'], frames['log']);
      }
      expect(first(), 'After 0');
      final matches = await db.search.read('After 4999', offset: 0, limit: 1);
      expect(matches.titles[LibraryKind.movies]!.single.id, '4999');
    });
  }
}
