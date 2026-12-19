// Standalone AOT comparison on a fresh file. No host or external inputs.
import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:isolate';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_sqlite/src/guide_queries.dart';
import 'package:sqlite3/sqlite3.dart';

const _size = 100000;
const _cacheKiB = 16384;

enum _Trial { controls, search, cached }

Future<BatchLoad<LibraryRow>> _stage(LocalDatabase db, String suffix) async {
  final load = db.beginLoad(LibraryKind.movies);
  try {
    await load.add([for (var i = 0; i < 100; i++) GroupRow('g$i', 'Group $i')]);
    for (var first = 1; first <= _size; first += ChannelBatch.maximum) {
      await load.add([
        for (
          var id = first;
          id <= _size && id < first + ChannelBatch.maximum;
          id++
        )
          ListingRow(
            '$id',
            'Movie $id$suffix',
            groups: ['g${id % 100}'],
            format: 'mp4',
          ),
      ]);
    }
    return load;
  } catch (_) {
    load.rollback();
    rethrow;
  }
}

// A file reader without a Dart callback and a callback without a file.
// Neither control carries a session grant or a production database handle.
Future<List<int>> _control(String? path) => Isolate.run(() {
  final start = Timeline.now;
  final db = path == null
      ? sqlite3.openInMemory()
      : sqlite3.open(path, mode: OpenMode.readOnly);
  final marks = [start, Timeline.now];
  try {
    db.execute('PRAGMA query_only=ON');
    _transaction(db, marks, memory: path == null);
  } finally {
    db.close();
  }
  return marks..add(Timeline.now);
});

// Both file controls perform the same lookup in a fresh transaction.
// Keep query_only setup outside the BEGIN through END measurement.
void _transaction(Database db, List<int> marks, {bool memory = false}) {
  if (!memory) marks.add(Timeline.now);
  db.execute('BEGIN');
  if (memory) {
    db.createFunction(
      functionName: 'fold_title',
      deterministic: true,
      function: (args) => (args.single as String).toLowerCase(),
    );
  }
  marks.add(Timeline.now);
  final value = memory
      ? db.select("SELECT fold_title('Movie')").single.values.single
      : db
            .select(
              "SELECT id FROM channels WHERE kind='movies' AND id='$_size'",
            )
            .single
            .values
            .single;
  if (value != (memory ? 'movie' : '$_size'))
    throw StateError('Invalid control');
  marks.add(Timeline.now);
  db.execute('END');
  marks.add(Timeline.now);
}

// Match Database.select, including its single-statement check and close on
// failure. The caller marks the end of close and local result validation.
ResultSet _select(
  Database db,
  List<int> marks,
  String sql, [
  List<Object?> parameters = const [],
]) {
  final statement = db.prepare(sql, checkNoTail: true);
  try {
    marks.add(Timeline.now);
    final rows = statement.select(parameters);
    marks.add(Timeline.now);
    return rows;
  } finally {
    statement.close();
  }
}

// Both protected publications use the adapter's actual visibility and search
// statements, with the same four sections and page size as _search. Only
// timestamps leave the isolate. The granted group and query are synthetic.
void _searchTransaction(
  Database db,
  List<int> marks, {
  required bool granted,
  String? expected,
  bool abort = false,
}) {
  marks.add(Timeline.now);
  db.execute('BEGIN');
  try {
    if (granted) {
      db.execute('PRAGMA query_only=OFF');
      db.execute("INSERT INTO temp.session_unlocks VALUES('movies','g0')");
      db.execute('PRAGMA query_only=ON');
    }
    marks.add(Timeline.now);
    if (abort) throw DatabaseFailure.invalid;
    if (_select(
      db,
      marks,
      'SELECT 1 FROM channels c WHERE $allowedListing LIMIT 1',
    ).isEmpty) {
      throw StateError('Missing visible fixture');
    }
    marks.add(Timeline.now);
    const term = 'movie $_size';
    // Keep the original trial order explicit for the timing decoder.
    for (final section in const [
      SearchSection.channels,
      SearchSection.programmes,
      SearchSection.movies,
      SearchSection.series,
    ]) {
      final kind = section.family;
      final rows = kind == null
          ? _select(db, marks, programmeSearchSql, [term, 1, 0])
          : _select(db, marks, titleSearchSql, [kind.name, term, 1, 0]);
      if (kind == LibraryKind.movies && granted) {
        final row = rows.single;
        final title = row['title'];
        if (row['id'] != '$_size' ||
            (title != 'Movie $_size' && title != 'Movie $_size new') ||
            (expected != null && title != expected)) {
          throw StateError('Wrong search result');
        }
      } else if (rows.isNotEmpty) {
        throw StateError('Unexpected search result');
      }
      marks.add(Timeline.now);
    }
  } finally {
    // Roll back the temporary grant together with the read snapshot, even
    // on failure. The underlying file was opened read-only throughout.
    db.execute('ROLLBACK');
    if (db.select('SELECT 1 FROM temp.session_unlocks LIMIT 1').isNotEmpty) {
      throw StateError('Residual grant');
    }
    marks.add(Timeline.now);
  }
}

void _checkSearch(Database db, String suffix) {
  _searchTransaction(db, [], granted: false);
  _searchTransaction(db, [], granted: true, expected: 'Movie $_size$suffix');
  _searchTransaction(db, [], granted: false);
  try {
    _searchTransaction(db, [], granted: true, abort: true);
    throw StateError('Missing aborted read');
  } on DatabaseFailure catch (failure) {
    if (failure != DatabaseFailure.invalid) rethrow;
  }
  _searchTransaction(db, [], granted: false);
}

// Hold only a synthetic read-only handle between requests, never a snapshot.
// Check the old and new titles on that same handle outside the sample window.
Future<void> _persistent(
  String path,
  SendPort replies,
  _Trial trial,
) => Isolate.run(() async {
  final searches = trial != _Trial.controls;
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  final requests = ReceivePort();
  try {
    var cacheKiB = 0;
    if (searches) {
      if (trial == _Trial.cached) {
        db.execute('PRAGMA main.cache_size=-$_cacheKiB');
      }
      // Negative values are KiB. Positive values count pages.
      final size =
          db.select('PRAGMA main.cache_size').single.values.single as int;
      cacheKiB = size < 0
          ? -size
          : size *
                (db.select('PRAGMA main.page_size').single.values.single
                    as int) ~/
                1024;
      if (trial == _Trial.cached && cacheKiB != _cacheKiB) {
        throw StateError('Unexpected cache setting');
      }
      db.execute('PRAGMA temp_store=MEMORY');
      db.execute(
        'CREATE TEMP TABLE session_unlocks(kind TEXT,id TEXT,PRIMARY KEY(kind,id))',
      );
      db.createFunction(
        functionName: 'fold_title',
        deterministic: true,
        function: (args) => (args.single as String).toLowerCase(),
      );
    }
    db.execute('PRAGMA query_only=ON');
    void check(String suffix) {
      if (searches) return _checkSearch(db, suffix);
      final value = db
          .select(
            "SELECT title FROM channels WHERE kind='movies' AND id='$_size'",
          )
          .single
          .values
          .single;
      if (value != 'Movie $_size$suffix') throw StateError('Invalid snapshot');
    }

    check('');
    replies.send((requests.sendPort, cacheKiB));
    await for (final sample in requests) {
      if (sample == false) {
        check(' new');
        return;
      }
      final marks = <int>[];
      if (searches) {
        _searchTransaction(db, marks, granted: true);
      } else {
        _transaction(db, marks);
      }
      replies.send(marks);
    }
  } finally {
    requests.close();
    db.close();
  }
});

Future<String> _search(LocalDatabase db) async {
  final page = await db.search.read('movie $_size', offset: 0, limit: 1);
  final result = page.titles[LibraryKind.movies]!.single;
  if (!page.visible || result.id != '$_size')
    throw StateError('Missing fixture');
  return result.title;
}

Future<String> _comparison(_Trial trial) async {
  final searches = trial != _Trial.controls;
  final root = Directory.systemTemp.createTempSync('close_control_');
  final path = '${root.path}/library.sqlite';
  final report = StringBuffer();
  try {
    final times = <SearchSnapshotTiming>[];
    final db = openLocalDatabase(path, onSearchTiming: times.add);
    try {
      await (await _stage(db, '')).finish(success: DateTime.utc(2027));
      final group = LibraryKey(LibraryKind.movies, 'g0');
      if (searches) {
        db.setProtected(group, enabled: true);
        db.unlockGroup(group);
      }
      if (await _search(db) != 'Movie $_size') throw StateError('Missing seed');
      final replacement = await _stage(db, ' new');
      times.clear();
      var published = 0, stale = 0;
      final standard = <List<int>>[],
          file = <List<int>>[],
          memory = <List<int>>[],
          persistent = <List<int>>[];
      Future<void> read() async {
        try {
          final title = await _search(db);
          if (title != 'Movie $_size' && title != 'Movie $_size new') {
            throw StateError('Unexpected title');
          }
        } on DatabaseFailure catch (failure) {
          if (failure != DatabaseFailure.finished || ++stale > 1) rethrow;
        }
        final t = times.single;
        times.clear();
        standard.add([
          t.entered,
          t.opened,
          t.ready,
          t.queried,
          t.ended,
          t.closed,
        ]);
      }

      // Independent cadences so a slow close cannot pause both controls.
      // Each role finishes its last in-flight read before cleanup.
      Future<void> sample(Future<void> Function() run) async {
        for (var i = 0; i < 512 && published == 0; i++) {
          await run();
          if (published == 0)
            await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }

      final replies = ReceivePort();
      late final int origin, cacheKiB;
      Future<void> compare() async {
        final messages = StreamIterator(replies);
        if (!await messages.moveNext()) throw StateError('Reader not ready');
        final ready = messages.current as (SendPort, int);
        final requests = ready.$1;
        cacheKiB = ready.$2;
        try {
          origin = Timeline.now;
          await Future.wait([
            replacement.finish(success: DateTime.utc(2027, 1, 2)).whenComplete(
              () {
                published = Timeline.now;
              },
            ),
            sample(read),
            if (!searches) sample(() async => file.add(await _control(path))),
            if (!searches) sample(() async => memory.add(await _control(null))),
            sample(() async {
              requests.send(true);
              if (!await messages.moveNext())
                throw StateError('Missing sample');
              persistent.add(messages.current as List<int>);
            }),
          ]);
        } finally {
          requests.send(false);
          await messages.cancel();
        }
      }

      // Closing replies also unblocks the caller on an early isolate failure.
      await Future.wait([
        _persistent(path, replies.sendPort, trial).whenComplete(replies.close),
        compare(),
      ]);
      if (db.count(LibraryKind.movies) != _size ||
          await _search(db) != 'Movie $_size new') {
        throw StateError('Replacement missing');
      }
      if (searches) {
        // The real search must discard a read already dispatched on relock.
        final pending = db.search.read('movie $_size', offset: 0, limit: 1);
        db.relockGroups();
        try {
          await pending;
          throw StateError('Stale page returned');
        } on DatabaseFailure catch (failure) {
          if (failure != DatabaseFailure.finished) rethrow;
        }
        final page = await db.search.read('movie $_size', offset: 0, limit: 1);
        if (page.titles[LibraryKind.movies]!.isNotEmpty) {
          throw StateError('Relock failed');
        }
      }
      report.writeln(
        '$_size ${published - origin} ${Timeline.now - origin} $stale'
        '${searches ? ' $cacheKiB' : ''}',
      );
      final readers = searches
          ? [standard, persistent]
          : [standard, file, memory, persistent];
      for (final (role, rows) in readers.indexed) {
        report.writeln('$role ${rows.length}');
        for (final marks in rows) {
          report.writeln(marks.map((t) => t - origin).join(' '));
        }
      }
    } finally {
      db.close();
    }
  } finally {
    root.deleteSync(recursive: true);
  }
  return report.toString();
}

Future<void> main() async {
  for (final trial in _Trial.values) {
    stdout.write(await _comparison(trial));
  }
}
