import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_sqlite/src/guide_queries.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  test(
    'reopening an existing database adds bounded programme lookup plans',
    () async {
      final dir = Directory.systemTemp.createTempSync('guidecast_plan_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/plan.sqlite';
      final db = openLocalDatabase(path);
      final at = DateTime.utc(2027);
      db.beginSection(LibraryKind.live)
        ..stage([ListingRow('1', 'One', guideId: 'a')])
        ..commit();
      db.beginGuide(GuideSource.provider)
        ..stage([
          GuideStation('a'),
          GuideInterval('a', at, at.add(const Duration(hours: 1)), 'First'),
        ])
        ..commit(at);
      db.close();
      // Start with a previously installed v13 file. Keep the published guide.
      sqlite3.open(path)
        ..userVersion = 13
        ..execute('DROP TABLE guide_search')
        ..execute('DROP INDEX mapped_stations')
        ..execute('DROP INDEX station_sources')
        ..close();
      final reopened = openLocalDatabase(path);
      expect(reopened.guideSuccess(GuideSource.provider), at);
      expect(
        (await reopened.search.read(
          'first',
          offset: 0,
          limit: 7,
        )).programmes.single.id,
        '1',
      );
      reopened.close();

      final reader = sqlite3.open(path, mode: OpenMode.readOnly);
      addTearDown(reader.close);
      reader.execute(
        'CREATE TEMP TABLE session_unlocks(kind TEXT,id TEXT,PRIMARY KEY(kind,id))',
      );
      reader.createFunction(
        functionName: 'fold_title',
        deterministic: true,
        function: (args) => (args.single as String).toLowerCase(),
      );
      reader.execute('PRAGMA query_only=ON');
      String explain(String statement, List<Object> arguments) => reader
          .select('EXPLAIN QUERY PLAN $statement', arguments)
          .map((r) => r['detail'])
          .join('\n');

      final search = explain(programmeSearchSql, ['first', 7, 0]);
      final guide = explain(guideWindowSql, ['provider', 'a', 1, 0, 100]);
      final titles = explain(titleSearchSql, ['movies', 'film', 7, 0]);
      for (final plan in [search, guide]) {
        // A full interval scan nested inside the live channel scan can
        // otherwise visit 20 billion rows before returning the first hit.
        expect(
          plan,
          contains('SEARCH p USING INDEX by_interval (source=? AND channel=?'),
        );
        expect(plan, contains('mapped_stations (source=? AND station=?)'));
        expect(plan, isNot(contains('SCAN p ')));
      }
      expect(search, contains('SEARCH z USING PRIMARY KEY (channel=?)'));
      expect(search, contains('station_sources (channel=?)'));
      expect(
        search,
        contains('by_interval (source=? AND channel=? AND start=?)'),
      );
      expect(titles, contains('SEARCH c USING INDEX'));
      expect(titles, isNot(contains('USE TEMP B-TREE')));
    },
  );

  test(
    'index preserves exact slots, visibility, rollback and removal',
    () async {
      final dir = Directory.systemTemp.createTempSync('guidecast_blocks_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/library.sqlite';
      final db = openLocalDatabase(path);
      addTearDown(db.close);
      final inspect = sqlite3.open(path);
      addTearDown(inspect.close);
      final at = DateTime.utc(2027);
      final key = LibraryKey(LibraryKind.live, 'group');
      db.beginSection(LibraryKind.live)
        ..stage([
          GroupRow('group', 'Group'),
          ListingRow('1', 'One', groups: ['group'], guideId: 'a'),
          ListingRow('2', 'Two', guideId: 'b'),
        ])
        ..commit();

      GuideInterval entry(int i, String title, {String channel = 'a'}) =>
          GuideInterval(
            channel,
            at.add(Duration(minutes: i)),
            at.add(Duration(minutes: i + 1)),
            title,
          );

      Future<List<String>> read(String text, {int offset = 0}) async =>
          (await db.search.read(
            text,
            offset: offset,
            limit: 2,
          )).programmes.map((p) => p.title).toList();
      final load = db.beginGuide(GuideSource.provider);
      load.stage([GuideStation('a')]);
      for (var page = 0; page < 3; page++) {
        load.stage([
          for (var i = page * 100; i < (page + 1) * 100; i++)
            entry(i, 'Résumé $i'),
        ]);
      }
      load
        ..stage([entry(299, 'Shadow')])
        ..commit(at);
      expect(await read('résumé', offset: 298), ['Résumé 298', 'Résumé 299']);
      expect(await read('299'), ['Résumé 299']);
      expect(await read('shadow'), isEmpty);
      // A block can match across titles. Only individual slots can be hits.
      expect(await read('0\nrésumé 1'), isEmpty);
      db.setProtected(key, enabled: true);
      expect(await read('résumé'), isEmpty);
      db.unlockGroup(key);
      expect(await read('résumé 299'), ['Résumé 299']);

      inspect.execute(
        '''CREATE TRIGGER reject_index BEFORE INSERT ON guide_search
      BEGIN SELECT RAISE(ABORT,'synthetic failure'); END''',
      );
      final refresh = db.beginGuide(GuideSource.provider)
        ..stage([GuideStation('a'), entry(0, 'New')]);
      expect(() => refresh.commit(at), throwsA(DatabaseFailure.storage));
      expect(await read('résumé 299'), ['Résumé 299']);
      expect(await read('new'), isEmpty);
      inspect.execute('DROP TRIGGER reject_index');
      db.beginGuide(GuideSource.provider)
        ..stage([GuideStation('a'), entry(0, 'New')])
        ..commit(at);
      expect(await read('new'), ['New']);
      expect(await read('résumé'), isEmpty);
      db.beginGuide(GuideSource.extra)
        ..stage([GuideStation('b'), entry(0, 'Extra', channel: 'b')])
        ..commit(at);
      expect(await read('extra'), ['Extra']);
      db.removeExtraGuide();
      expect(
        inspect.select('SELECT folded FROM guide_search').single['folded'],
        'new',
      );
      db.reset();
      expect(inspect.select('SELECT 1 FROM guide_search'), isEmpty);
    },
  );
}
