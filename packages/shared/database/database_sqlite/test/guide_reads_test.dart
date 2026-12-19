import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_sqlite/src/guide_storage.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  test(
    'guide reads and writes retain SQLite lock causes without SQL details',
    () {
      for (final code in [
        SqlError.SQLITE_BUSY,
        SqlError.SQLITE_LOCKED,
        SqlExtendedError.SQLITE_BUSY_SNAPSHOT,
        SqlError.SQLITE_FULL,
      ]) {
        Never failQuery() => throw SqliteException(
          extendedResultCode: code,
          message: 'marker',
          causingStatement: 'private query',
        );
        final full = code == SqlError.SQLITE_FULL;
        expect(
          () => guideRead(failQuery),
          throwsA(full ? DatabaseFailure.storage : DatabaseFailure.busy),
        );
        expect(
          () => guideWrite(failQuery),
          throwsA(full ? GuideWriteFailure.full : DatabaseFailure.busy),
        );
      }
    },
  );

  test('busy guide publication survives the writer isolate and preserves the previous snapshot', () async {
    final dir = Directory.systemTemp.createTempSync('guidecast_busy_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/guide.sqlite';
    final db = openLocalDatabase(path);
    addTearDown(db.close);
    final at = DateTime.utc(2027);
    final end = at.add(const Duration(hours: 1));
    const source = GuideSource.provider;
    db.beginSection(LibraryKind.live)
      ..stage([ListingRow('1', 'One', guideId: 's')])
      ..commit();
    Future<void> publish(String title, DateTime time) async {
      final load = db.beginGuideLoad(source);
      await load.add([GuideStation('s'), GuideInterval('s', at, end, title)]);
      await load.finish(success: time);
    }

    await publish('First', at);
    final locker = sqlite3.open(path);
    addTearDown(locker.close);
    locker.execute('BEGIN IMMEDIATE');
    await expectLater(publish('Next', end), throwsA(DatabaseFailure.busy));
    final window = GuideWindow(source, 's', at, end);
    expect(db.programmes(window).single.title, 'First');
    expect(db.guideSuccess(source), at);
    locker.execute('ROLLBACK');
    await publish('Next', end);
    expect(db.programmes(window).single.title, 'Next');
    expect(db.guideSuccess(source), end);
  });

  test(
    'prepared guide reads always apply current grants and publications',
    () async {
      final dir = Directory.systemTemp.createTempSync('guidecast_visible_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/guide.sqlite';
      final db = openLocalDatabase(path);
      addTearDown(db.close);
      final at = DateTime.utc(2027);
      final end = at.add(const Duration(hours: 1));
      const feed = GuideSource.provider;
      final range = GuideWindow(feed, 's', at, end);
      final live = LibraryKey(LibraryKind.live, '1');
      final group = LibraryKey(LibraryKind.live, 'locked');
      db.beginSection(LibraryKind.live)
        ..stage([
          GroupRow('locked', 'Group'),
          ListingRow('1', 'Channel', guideId: 's', groups: ['locked']),
          ListingRow('2', 'Other', guideId: 't'),
        ])
        ..commit();
      Future<void> publish(String title) async {
        final load = db.beginGuideLoad(feed);
        await load.add([GuideStation('s'), GuideInterval('s', at, end, title)]);
        await load.finish(success: at);
      }

      await publish('First');
      void hidden() {
        expect(db.canAccessListing(live), isFalse);
        expect(db.guideSettings('1'), isNull);
        expect(db.guideIdFor('1'), isNull);
        expect(db.hasStation(feed, 's'), isFalse);
        expect(db.programmes(range), isEmpty);
      }

      void visible(String title) {
        expect(db.canAccessListing(live), isTrue);
        expect(db.guideSettings('1'), isNotNull);
        expect(db.guideIdFor('1'), 's');
        expect(db.hasStation(feed, 's'), isTrue);
        expect(db.programmes(range).single.title, title);
      }

      expect(() => db.guideSettings(''), throwsA(DatabaseFailure.invalid));
      expect(
        () => db.guideSettings('not an id'),
        throwsA(DatabaseFailure.invalid),
      );
      visible('First');
      expect(db.guideSettings('missing'), isNull);
      expect(db.guideIdFor('2'), 't');
      expect(db.hasStation(feed, 't'), isFalse);
      db.saveGuideSettings(
        '1',
        const GuideSettings(
          manual: (source: feed, id: 's'),
          channel: 10,
          provider: 20,
          extra: -30,
        ),
      );
      expect(db.guideSettings('1')!.manual, (source: feed, id: 's'));
      expect(db.guideSettings('1')!.channel, 10);
      expect(db.guideSettings('2')!.channel, 0);
      expect(db.guideSettings('2')!.provider, 20);
      expect(db.guideSettings('2')!.extra, -30);

      db.setProtected(group, enabled: true);
      hidden();
      db.unlockGroup(group);
      visible('First');
      // A background writer publishes on a separate connection with the
      // same success timestamp. No notification or version cache is needed.
      await publish('Replacement');
      visible('Replacement');
      db.relockGroups();
      hidden();
      db.unlockGroup(group);
      visible('Replacement');
      db.markResetPending();
      hidden();
      db.reset();
      hidden();
      db.close();
      expect(() => db.guideSettings('1'), throwsA(DatabaseFailure.closed));
      expect(() => db.programmes(range), throwsA(DatabaseFailure.closed));
      final fresh = openLocalDatabase(path);
      addTearDown(fresh.close);
      expect(fresh.guideSettings('1'), isNull);
      expect(fresh.programmes(range), isEmpty);
    },
  );
}
