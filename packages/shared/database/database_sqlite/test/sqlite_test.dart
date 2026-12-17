import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late String path;
  setUp(() {
    final directory = Directory.systemTemp.createTempSync(
      'guidecast_catalogue_',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    path = '${directory.path}/library.sqlite';
  });

  LocalDatabase open() {
    final db = openLocalDatabase(path);
    addTearDown(db.close);
    return db;
  }

  group('file-backed SQLite', () => databaseContract(open));

  ChannelRecord row(int id) =>
      ChannelRecord(ChannelId(id), ChannelGroupId(1), 'Station $id');
  final first = ChannelPage(limit: 1);

  test(
    'only committed rows and personal data survive reopen, reset persists',
    () {
      final db = open();
      db.beginCatalogue()
        ..stage(ChannelBatch([row(1)]))
        ..commit();
      db.setFavourite(ChannelId(1), enabled: true);
      db.beginCatalogue().stage(ChannelBatch([row(2)]));
      db.close();
      final restored = open();
      expect(restored.channels(first).single.channel.id, ChannelId(1));
      expect(restored.channels(first).single.favourite, isTrue);
      restored.reset();
      restored.close();
      final cleared = open();
      expect(cleared.channels(first), isEmpty);
      cleared.beginCatalogue()
        ..stage(ChannelBatch([row(1)]))
        ..commit();
      expect(cleared.channels(first).single.favourite, isFalse);
    },
  );

  test(
    'v2 upgrades preserve live rows and favourites, including after reopening',
    () {
      final old = sqlite3.open(path);
      old.execute(
        'CREATE TABLE channels (id INTEGER PRIMARY KEY,group_id INTEGER NOT NULL,title TEXT NOT NULL)',
      );
      old.execute('CREATE TABLE favourites (id INTEGER PRIMARY KEY)');
      old.execute("INSERT INTO channels VALUES(9,3,'Live')");
      old.execute('INSERT INTO favourites VALUES(9)');
      old.userVersion = 2;
      old.close();
      final db = open();
      expect(LibraryKind.values.map(db.count), [1, null, null]);
      expect(db.listings(LibraryPage(LibraryKind.live)).single.groups, ['3']);
      db.beginSection(LibraryKind.movies).commit();
      db.close();
      final restored = open();
      expect(LibraryKind.values.map(restored.count), [1, 0, null]);
      expect(restored.channels(first).single.favourite, isTrue);
    },
  );

  test(
    'immediate reopen after cancelling the writer preserves the last snapshot',
    () async {
      const kind = LibraryKind.live;
      var db = open();
      db.beginSection(kind)
        ..stage([ListingRow('9', 'Saved')])
        ..commit();
      for (var attempt = 0; attempt < 10; attempt++) {
        final pending = db.beginLoad(kind);
        final work = pending.add([ListingRow('3', 'Unexpected')]);
        pending.rollback();
        await expectLater(work, throwsA(DatabaseFailure.finished));
        final staged = db.beginLoad(kind);
        await staged.add([ListingRow('4', 'Temporary')]);
        db.close();
        await expectLater(staged.finish(), throwsA(DatabaseFailure.finished));
        db = open();
        expect(db.listings(LibraryPage(kind)).single.title, 'Saved');
      }
    },
  );

  void prior({required int group}) {
    final fixture = sqlite3.open(path);
    fixture.execute(
      'CREATE TABLE channels (id INTEGER PRIMARY KEY, group_id INTEGER, title TEXT, favourite INTEGER)',
    );
    fixture.execute("INSERT INTO channels VALUES(9, ?, 'Local', 1)", [group]);
    fixture.userVersion = 1;
    fixture.close();
  }

  test('upgrade preserves typed IDs and splits out preferences', () {
    prior(group: 4);
    final db = open();
    final view = db.channels(first).single;
    expect(view.channel.group, ChannelGroupId(4));
    expect(view.channel.id, ChannelId(9));
    expect(view.channel.title, 'Local');
    expect(view.favourite, isTrue);
    db.beginCatalogue()
      ..stage(ChannelBatch([row(9)]))
      ..commit();
    db.close();
    expect(open().channels(first).single.favourite, isTrue);
  });

  test('failed migration rolls back DDL, rows and version, then can retry', () {
    prior(group: 0);
    expect(open, throwsA(DatabaseFailure.migration));
    final original = sqlite3.open(path);
    expect(original.userVersion, 1);
    expect(original.select('SELECT * FROM channels').single.values, [
      9,
      0,
      'Local',
      1,
    ]);
    expect(
      original
          .select("SELECT name FROM sqlite_master WHERE type='table'")
          .single['name'],
      'channels',
    );
    original.execute('UPDATE channels SET group_id = 1');
    original.close();
    expect(open().channels(first).single.favourite, isTrue);
  });

  test('do not migrate a provider address disguised as a title', () {
    prior(group: 1);
    final legacy = sqlite3.open(path);
    legacy.execute(
      "UPDATE channels SET title = 'https://synthetic.invalid/?token=test'",
    );
    legacy.close();
    expect(open, throwsA(DatabaseFailure.migration));
    final original = sqlite3.open(path);
    expect(original.userVersion, 1);
    original.close();
  });

  test('refuse a newer version without rewriting it', () {
    final fixture = sqlite3.open(path)..userVersion = 4;
    fixture.close();
    expect(open, throwsA(DatabaseFailure.migration));
    final original = sqlite3.open(path);
    expect(original.userVersion, 4);
    original.close();
  });

  test(
    'failure after deleting the prior snapshot rolls back without an event',
    () async {
      final db = open();
      db.beginCatalogue()
        ..stage(ChannelBatch([row(1)]))
        ..commit();
      final control = sqlite3.open(path);
      control.execute(
        "CREATE TRIGGER fail BEFORE INSERT ON channels BEGIN SELECT RAISE(ABORT, 'interrupted'); END",
      );
      control.close();
      final events = <DatabaseChange>[];
      final sub = db.changes.listen(events.add);
      addTearDown(sub.cancel);
      final refresh = db.beginCatalogue()..stage(ChannelBatch([row(2)]));
      expect(refresh.commit, throwsA(DatabaseFailure.storage));
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);
      expect(db.channels(first).single.channel.id, ChannelId(1));
      db.close();
      expect(open().channels(first).single.channel.id, ChannelId(1));
    },
  );

  test('page through a 20,000 channel import without exposing staged rows', () {
    final db = open();
    final tx = db.beginCatalogue();
    for (var i = 0; i < 20000; i += 500) {
      tx.stage(ChannelBatch(Iterable.generate(500, (j) => row(i + j + 1))));
      expect(db.channels(first), isEmpty);
    }
    tx.commit();
    ChannelId? cursor;
    for (var page = 1; page <= 100; page++) {
      final rows = db.channels(ChannelPage(after: cursor, limit: 200));
      expect(rows.length, 200);
      cursor = rows.last.channel.id;
      expect(cursor, ChannelId(page * 200));
    }
    expect(db.channels(ChannelPage(after: cursor, limit: 200)), isEmpty);
  });
}
