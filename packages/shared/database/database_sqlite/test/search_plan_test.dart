import 'dart:convert';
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

      for (final restricted in [false, true]) {
        final group = groupedSource(
          includeHidden: false,
          restricted: restricted,
        );
        for (final plan in [
          explain('SELECT COUNT(*) FROM $group', ['live', 'group']),
          explain(groupedPageSql(group), ['live', 'group', 5, 0]),
        ]) {
          expect(plan, contains('by_group (kind=? AND group_id=?)'));
          expect(plan, isNot(contains('SCAN selected')));
          expect(plan, isNot(contains('SCAN c')));
        }
      }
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
    'refresh packs complete folded titles into local index records',
    () async {
      final dir = Directory.systemTemp.createTempSync('guidecast_packing_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/library.sqlite';
      final db = openLocalDatabase(path);
      addTearDown(db.close);
      final inspect = sqlite3.open(path);
      addTearDown(inspect.close);
      final at = DateTime.utc(2027);
      final unicode = '站' * 20;
      final wide = '局' * 512;
      final long = '${'畫' * 512}Final';
      final fixtures = {
        's10000': [
          for (var i = 1; i <= 50; i++)
            'Programme ${i.toString().padLeft(6, '0')} new',
        ],
        unicode: [
          for (var i = 1; i <= 60; i++)
            'Été Œuvre 劇 ${i.toString().padLeft(2, '0')}',
        ],
        'mixed': ['Before', long, 'After'],
        'short': List.filled(129, 'X'),
        wide: List.filled(129, 'Wide'),
      };
      db.beginSection(LibraryKind.live)
        ..stage([
          for (final (i, channel) in fixtures.keys.indexed)
            ListingRow(i.toString(), 'Channel', guideId: channel),
        ])
        ..commit();
      db.beginGuide(GuideSource.provider)
        ..stage([
          GuideStation('s10000'),
          GuideInterval(
            's10000',
            at,
            at.add(const Duration(minutes: 1)),
            'Old',
          ),
        ])
        ..commit(at.subtract(const Duration(days: 1)));
      final load = db.beginGuide(GuideSource.provider);
      for (final MapEntry(key: channel, value: titles) in fixtures.entries) {
        load.stage([
          GuideStation(channel),
          for (final (index, title) in titles.indexed)
            GuideInterval(
              channel,
              at.add(Duration(minutes: index)),
              at.add(Duration(minutes: index + 1)),
              title,
            ),
        ]);
      }
      load.commit(at);
      final pageSize =
          inspect.select('PRAGMA page_size').single['page_size'] as int;
      final local = ((pageSize - 12) * 64 ~/ 255) - 23;
      for (final MapEntry(key: channel, value: titles) in fixtures.entries) {
        final blocks = inspect
            .select(
              'SELECT folded FROM guide_search WHERE channel=? ORDER BY block',
              [channel],
            )
            .map((row) => row['folded'] as String)
            .toList();
        expect(
          blocks.join('\n'),
          titles.map((title) => title.toLowerCase()).join('\n'),
        );
        if (channel == wide) {
          expect(blocks, hasLength(2));
          continue;
        }
        final keyBytes = utf8.encode('provider$channel').length;
        for (final block in blocks) {
          expect(block.split('\n').length, lessThanOrEqualTo(128));
          if (block != long.toLowerCase()) {
            expect(
              utf8.encode(block).length + keyBytes + 16,
              lessThanOrEqualTo(local),
            );
          }
        }
        if (channel == 'mixed' &&
            utf8.encode(long).length + keyBytes + 16 > local) {
          expect(blocks, contains(long.toLowerCase()));
        }
      }
      Future<List<String>> read(String term) async => (await db.search.read(
        term,
        offset: 0,
        limit: 7,
      )).programmes.map((hit) => hit.title).toList();
      expect(await read('old'), isEmpty);
      expect(await read('000050 new'), [fixtures['s10000']!.last]);
      expect(await read('œuvre 劇 60'), [fixtures[unicode]!.last]);
      expect(await read('畫final'), [long]);
      expect(await read('after'), ['After']);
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

  test(
    'group-first pages respect order, hidden groups, shared locks and reset',
    () {
      final dir = Directory.systemTemp.createTempSync('guidecast_group_page_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final db = openLocalDatabase('${dir.path}/library.sqlite');
      addTearDown(db.close);
      const kind = LibraryKind.movies;
      final main = LibraryKey(kind, 'a'), other = LibraryKey(kind, 'b');
      db.beginSection(kind)
        ..stage([
          GroupRow('a', 'A'),
          GroupRow('b', 'B'),
          ListingRow('99', 'Shared', groups: ['b', 'a']),
          ListingRow('1', 'First', groups: ['a']),
          ListingRow('42', 'Other', groups: ['b']),
          ListingRow('12', 'Last', groups: ['a']),
        ])
        ..commit();
      List<ListingRow> page({bool hidden = false, int offset = 0}) =>
          db.listings(
            LibraryPage(
              kind,
              group: 'a',
              limit: 2,
              offset: offset,
              includeHidden: hidden,
            ),
          );
      expect(db.visibleCount(kind, group: 'a'), 3);
      expect(page().map((row) => row.id), ['99', '1']);
      expect(page().first.groups, ['b', 'a']);
      expect(page(offset: 2).single.id, '12');
      db.setProtected(other, enabled: true);
      expect(db.visibleCount(kind, group: 'a'), 2);
      expect(page(offset: 1).single.id, '12');
      db.changeGroup(main, GroupChange.hide);
      expect(db.visibleCount(kind, group: 'a'), 0);
      expect(page(), isEmpty);
      expect(page(hidden: true).map((r) => r.id), ['1', '12']);
      db.unlockGroup(other);
      expect(page(hidden: true).first.id, '99');
      db.relockGroups();
      expect(page(hidden: true).first.id, '1');
      db.reset(keepPending: true);
      expect(page(hidden: true), isEmpty);
    },
  );
}
