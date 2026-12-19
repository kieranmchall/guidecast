import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late LocalDatabase db;
  late String path;
  final group = LibraryKey(LibraryKind.movies, 'locked');
  void publish(String suffix) {
    db.beginSection(LibraryKind.movies)
      ..stage([
        GroupRow('locked', 'Synthetic'),
        ListingRow('1', 'Coast $suffix', groups: ['locked']),
        ListingRow('2', 'Other'),
      ])
      ..commit();
  }

  setUp(() {
    final dir = Directory.systemTemp.createTempSync('session_search_');
    addTearDown(() => dir.deleteSync(recursive: true));
    path = '${dir.path}/library.sqlite';
    db = openLocalDatabase(path);
    addTearDown(db.close);
    publish('initial');
    db.setProtected(group, enabled: true);
  });

  test('untraced worker rolls back grants and releases read marks after each request', () async {
    final monitor = sqlite3.open(path);
    addTearDown(monitor.close);
    final session = openSearchSession(db);
    addTearDown(session.close);
    Future<LibraryMatches> read([String text = 'coast']) =>
        session.index.read(text, offset: 0, limit: 7);
    db.unlockGroup(group);
    final cold = read();
    db.relockGroups();
    await expectLater(cold, throwsA(DatabaseFailure.finished));
    expect((await read()).titles[LibraryKind.movies], isEmpty);
    db.unlockGroup(group);
    expect(
      (await read()).titles[LibraryKind.movies]!.single.title,
      'Coast initial',
    );
    final other = openLocalDatabase(path);
    addTearDown(other.close);
    final isolated = await other.search.read('coast', offset: 0, limit: 7);
    expect(isolated.titles[LibraryKind.movies], isEmpty);
    final stale = read();
    publish('updated');
    await expectLater(stale, throwsA(DatabaseFailure.finished));
    expect(
      (await read()).titles[LibraryKind.movies]!.single.title,
      'Coast updated',
    );
    await expectLater(read('x' * 1025), throwsA(DatabaseFailure.invalid));
    db.relockGroups();
    expect((await read()).titles[LibraryKind.movies], isEmpty);
    final checkpoint = monitor.select('PRAGMA wal_checkpoint(PASSIVE)').single;
    expect(checkpoint['log'], greaterThan(0));
    expect(checkpoint['checkpointed'], checkpoint['log']);
    db.unlockGroup(group);
    final pending = read();
    db.markResetPending();
    await expectLater(pending, throwsA(DatabaseFailure.finished));
    expect((await read()).visible, isFalse);
  });

  test(
    'one owner through startup, pending read, shutdown and file replacement',
    () async {
      final first = db.search.read('coast', offset: 0, limit: 1);
      expect(() => openSearchSession(db), throwsA(DatabaseFailure.busy));
      await first;
      final session = openSearchSession(db);
      addTearDown(session.close);
      Future<LibraryMatches> read() =>
          session.index.read('coast', offset: 0, limit: 1);
      expect(() => openSearchSession(db), throwsA(DatabaseFailure.busy));
      expect(db.close, throwsA(DatabaseFailure.busy));
      expect(db.reset, throwsA(DatabaseFailure.busy));
      await expectLater(
        db.search.read('coast', offset: 0, limit: 1),
        throwsA(DatabaseFailure.busy),
      );
      final pending = expectLater(read(), throwsA(DatabaseFailure.closed));
      final overlapping = expectLater(read(), throwsA(DatabaseFailure.busy));
      final closing = session.close();
      expect(session.close(), same(closing));
      expect(() => openSearchSession(db), throwsA(DatabaseFailure.busy));
      await Future.wait([pending, overlapping, closing]);
      final next = openSearchSession(db);
      await expectLater(read(), throwsA(DatabaseFailure.closed));
      expect(
        () => session.index.listing(group),
        throwsA(DatabaseFailure.closed),
      );
      await next.close();
      db.reset();
      db.close();
      expect(File('$path-wal').existsSync(), isFalse);
      expect(File('$path-shm').existsSync(), isFalse);
      File(path).renameSync('$path.old');
      final replacement = openLocalDatabase(path);
      addTearDown(replacement.close);
      final fresh = openSearchSession(replacement);
      addTearDown(fresh.close);
      expect(
        (await fresh.index.read('coast', offset: 0, limit: 1)).visible,
        isFalse,
      );
    },
  );

  test(
    'retirement revokes programme lookup through every later session',
    () async {
      final start = DateTime.utc(2027);
      final end = start.add(const Duration(hours: 1));
      db.beginSection(LibraryKind.live)
        ..stage([ListingRow('live', 'Channel', guideId: 'station')])
        ..commit();
      db.beginGuide(GuideSource.provider)
        ..stage([
          GuideStation('station'),
          GuideInterval('station', start, end, 'News'),
        ])
        ..commit(start);
      bool lookup(LibrarySearchIndex index) =>
          index.contains('live', 'News', start, (
            source: GuideSource.provider.name,
            station: 'station',
            from: start,
            until: end,
          ));
      final session = openSearchSession(db);
      addTearDown(session.close);
      expect(lookup(session.index), isTrue);
      void revoked() {
        expect(() => lookup(session.index), throwsA(DatabaseFailure.closed));
        expect(lookup(db.search), isTrue);
      }

      final closing = session.close();
      revoked();
      await closing;
      revoked();
      final replacement = openSearchSession(db);
      addTearDown(replacement.close);
      expect(lookup(replacement.index), isTrue);
      revoked();
    },
  );

  test(
    'worker exit during a query releases its handle and allows a clean retry',
    () async {
      final monitor = sqlite3.open(path);
      addTearDown(monitor.close);
      final session = openSearchSession(db);
      addTearDown(session.close);
      Future<LibraryMatches> read() =>
          session.index.read('coast', offset: 0, limit: 7);
      db.unlockGroup(group);
      expect((await read()).titles[LibraryKind.movies], hasLength(1));
      monitor.execute('ALTER TABLE channels RENAME TO offline_fixture');
      await expectLater(read(), throwsA(DatabaseFailure.storage));
      monitor.execute('ALTER TABLE offline_fixture RENAME TO channels');
      db.relockGroups();
      expect((await read()).titles[LibraryKind.movies], isEmpty);
    },
  );

  if (!Platform.isWindows) {
    test(
      'failed lazy open neither creates a file nor strands a worker',
      () async {
        final session = openSearchSession(db);
        addTearDown(session.close);
        // POSIX permits moving a directory while its writable handle is open.
        final dir = File(path).parent;
        final moved = dir.renameSync('${dir.path}_moved');
        try {
          await expectLater(
            session.index.read('coast', offset: 0, limit: 7),
            throwsA(DatabaseFailure.storage),
          );
          expect(dir.existsSync(), isFalse);
        } finally {
          moved.renameSync(dir.path);
        }
        final page = await session.index.read('coast', offset: 0, limit: 7);
        expect(page.visible, isTrue);
      },
    );
  }
}
