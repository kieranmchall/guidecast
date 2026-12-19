part of 'database_sqlite.dart';

/// Monotonic VM timestamps in microseconds for one completed snapshot,
/// including snapshots discarded by the caller after a publication or relock.
/// Never include the request, grants, result, path or SQLite diagnostics.
typedef SearchSnapshotTiming = ({
  int start,
  int sent,
  int entered,
  int opened,
  int ready,
  int queried,
  int ended,
  int closed,
  int received,
});

final class _SqlSearch implements LibrarySearchIndex {
  _SqlSearch(this.store, [this._session]);
  final _SessionReader? _session;
  final _SqliteStore store;
  _ComparisonReader? _comparison;

  @override
  Future<LibraryMatches> read(
    String query, {
    required int offset,
    required int limit,
    Map<SearchSection, int>? offsets,
  }) async {
    store._check();
    _session?.check();
    if (store._sessionReader != _session) throw DatabaseFailure.busy;
    final observe = store._onSearchTiming;
    final start = observe == null ? 0 : Timeline.now;
    // Read-only work stays off the UI isolate. Grants live in an in-memory
    // temp table for this one read, never in the file or in another session.
    final grants = _storage(
      () => [
        for (final row in store._db.select(
          'SELECT kind,id FROM session_unlocks',
        ))
          (row['kind'] as String, row['id'] as String),
      ],
    );
    var stale = false;
    final changes = store.changes.listen((event) {
      if (event != DatabaseChange.progress &&
          event != DatabaseChange.favourites)
        stale = true;
    });
    try {
      final request = (
        path: store._path,
        grants: grants,
        query: query,
        limit: limit,
        offsets:
            offsets ??
            {for (final section in SearchSection.values) section: offset},
      );
      final result = await store.readers.begin().run(() async {
        if (observe == null) {
          if (_session case final session?)
            return (await session.read(request)).$1;
          return _snapshot(request);
        }
        final sent = Timeline.now;
        final (matches, marks) =
            await (_session?.read(request) ??
                _comparison?.read(request) ??
                _timedSnapshot(request));
        observe((
          start: start,
          sent: sent,
          entered: marks[0],
          opened: marks[1],
          ready: marks[2],
          queried: marks[3],
          ended: marks[4],
          closed: marks[5],
          received: Timeline.now,
        ));
        return matches;
      });
      store._check();
      _session?.check();
      if (stale) throw DatabaseFailure.finished;
      return result;
    } finally {
      unawaited(changes.cancel());
    }
  }

  @override
  ListingRow? listing(LibraryKey key) {
    store._check();
    _session?.check();
    return _storage(() {
      final rows = store._db.select(
        '''
        SELECT c.*,m.group_id FROM channels c LEFT JOIN memberships m
        ON c.kind=m.kind AND c.id=m.id WHERE c.kind=? AND c.id=?
        AND ${_SqliteStore._allowed} ORDER BY m.position
      ''',
        [key.kind.name, key.id],
      );
      if (rows.isEmpty) return null;
      final row = rows.first;
      return ListingRow(
        key.id,
        row['title'] as String,
        groups: [
          for (final r in rows)
            if (r['group_id'] case final String id) id,
        ],
        artwork: _reference(row),
        artworkRejection: _rejection(row),
        summary: row['summary'] as String?,
        rating: row['rating'] as String?,
        year: row['year'] as String?,
        added: row['added'] as String?,
        format: row['format'] as String?,
        guideId: row['guide_id'] as String?,
      );
    });
  }

  @override
  bool contains(String live, String title, DateTime start, LibrarySlot slot) {
    _session?.check();
    if (!matchesSearchStation(store, live, start, slot)) return false;
    return _storage(
      () => store._db
          .select(
            '''
       SELECT 1 FROM (
         SELECT stop,title FROM guide_entries WHERE source=? AND channel=? AND start=?
         ORDER BY rowid LIMIT 1
       ) WHERE stop=? AND title=?
    ''',
            [
              slot.source,
              slot.station,
              slot.from.microsecondsSinceEpoch,
              slot.until.microsecondsSinceEpoch,
              title,
            ],
          )
          .isNotEmpty,
    );
  }
}

// A top-level entry point prevents the store and live SQLite handles from
// being captured with the immutable search request.
typedef _SearchRequest = ({
  String path,
  List<(String, String)> grants,
  String query,
  int limit,
  Map<SearchSection, int> offsets,
});

Future<LibraryMatches> _snapshot(_SearchRequest request) =>
    Isolate.run(() => _readSnapshot(request));

// Only this opt-in path reads the shared monotonic clock or transfers markers.
// The observer and the caller's SQLite handles stay on the calling isolate.
Future<(LibraryMatches, List<int>)> _timedSnapshot(_SearchRequest request) =>
    Isolate.run(() {
      final marks = [Timeline.now];
      final matches = _readSnapshot(request, marks);
      marks.add(Timeline.now);
      return (matches, marks);
    });

LibraryMatches _readSnapshot(_SearchRequest request, [List<int>? marks]) {
  return _storage(() {
    final (:path, :grants, :query, :limit, :offsets) = request;
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      marks?.add(Timeline.now);
      db.execute('PRAGMA temp_store=MEMORY');
      db.execute(
        'CREATE TEMP TABLE session_unlocks(kind TEXT,id TEXT,PRIMARY KEY(kind,id))',
      );
      for (final (kind, id) in grants) {
        db.execute('INSERT INTO session_unlocks VALUES(?,?)', [kind, id]);
      }
      db.execute('PRAGMA query_only=ON');
      db.execute('BEGIN');
      db.createFunction(
        functionName: 'fold_title',
        deterministic: true,
        function: (args) => (args.single as String).toLowerCase(),
      );
      marks?.add(Timeline.now);
      final result = _querySnapshot(db, query, offsets, limit);
      marks?.add(Timeline.now);
      // Release the read mark before handle and callback teardown. A result
      // cannot escape until both operations have completed on this isolate.
      db.execute('END');
      marks?.add(Timeline.now);
      return result;
    } finally {
      db.close();
    }
  });
}

LibraryMatches _querySnapshot(
  Database db,
  String query,
  Map<SearchSection, int> offsets,
  int limit,
) {
  final visible = db
      .select('SELECT 1 FROM channels c WHERE ${_SqliteStore._allowed} LIMIT 1')
      .isNotEmpty;
  if (!visible || query.isEmpty)
    return (
      visible: visible,
      titles: const <LibraryKind, List<LibraryMatch>>{},
      programmes: const <LibraryMatch>[],
    );
  LibraryPage page(SearchSection section) => LibraryPage(
    section.family ?? LibraryKind.live,
    limit: limit,
    offset: offsets[section]!,
  );
  return (
    visible: true,
    titles: {
      for (final section in offsets.keys)
        if (section.family case final family?)
          family: _titles(db, page(section), query),
    },
    programmes: offsets.containsKey(SearchSection.programmes)
        ? _titles(db, page(SearchSection.programmes), query, programmes: true)
        : const <LibraryMatch>[],
  );
}

DateTime _instant(Object? value) =>
    DateTime.fromMicrosecondsSinceEpoch(value as int, isUtc: true);

List<LibraryMatch> _titles(
  Database db,
  LibraryPage page,
  String query, {
  bool programmes = false,
}) {
  if (page.group != null ||
      query.length > 1024 ||
      (programmes && page.kind != LibraryKind.live))
    throw DatabaseFailure.invalid;
  return _storage(() {
    final term = query.toLowerCase();
    if (!programmes) {
      final rows = db.select(titleSearchSql, [
        page.kind.name,
        term,
        page.limit,
        page.offset,
      ]);
      return List<LibraryMatch>.unmodifiable(
        rows.map(
          (row) => (
            id: row['id'] as String,
            title: row['title'] as String,
            channel: null,
            start: null,
            slot: null,
          ),
        ),
      );
    }
    final rows = db.select(programmeSearchSql, [term, page.limit, page.offset]);
    return List<LibraryMatch>.unmodifiable(
      rows.map(
        (row) => (
          id: row['id'] as String,
          title: row['title'] as String,
          channel: row['channel'] as String,
          slot: (
            source: row['source'] as String,
            station: row['station'] as String,
            from: _instant(row['start']),
            until: _instant(row['stop']),
          ),
          start: _instant(row['start'])
              .add(Duration(minutes: row['correction'] as int)),
        ),
      ),
    );
  });
}

/// Keep a bounded substring filter per station in the same transaction as
/// the schedule. A station can span any number of blocks. A match only
/// admits candidates, including possible matches across a separator.
/// The original title, access and slot predicates still decide every hit.
void _indexProgrammes(Database db, String source) {
  // WITHOUT ROWID uses SQLite index pages. On a default 4096-byte page
  // a payload above 1002 bytes needs an overflow read for every station.
  // Allow 16 bytes for the record header, serial types and block number.
  final page = db.select('PRAGMA page_size').single['page_size'] as int;
  final local = (page - 12) * 64 ~/ 255 - 23;
  final overhead = 16 + utf8.encode(source).length;
  db.execute('DELETE FROM guide_search WHERE source=?', [source]);
  final rows = db.prepare('''
    SELECT channel,title FROM guide_entries WHERE source=?
    ORDER BY channel,start,stop
  ''');
  final insert = db.prepare('INSERT INTO guide_search VALUES(?,?,?,?)');
  try {
    final titles = <String>[];
    String? channel;
    var block = 0, used = 0, budget = 0;
    void flush() {
      if (titles.isEmpty) return;
      insert.execute([source, channel, block++, titles.join('\n')]);
      titles.clear();
      used = 0;
    }

    final cursor = rows.selectCursor([source]);
    while (cursor.moveNext()) {
      final row = cursor.current;
      if (channel != row['channel']) {
        flush();
        channel = row['channel'] as String;
        final key = overhead + utf8.encode(channel).length;
        // Very wide keys would otherwise be copied once per short title.
        // Prefer bounded overflow to amplifying a large station identifier.
        budget = key > local ~/ 2 ? page : local - key;
      }
      final folded = (row['title'] as String).toLowerCase();
      final bytes = utf8.encode(folded).length;
      // Count the newline too. Keep even an oversized title whole so an
      // exact substring can never be split across two candidate blocks.
      if (titles.length == 128 ||
          (titles.isNotEmpty && used + 1 + bytes > budget)) {
        flush();
      }
      used += titles.isEmpty ? bytes : bytes + 1;
      titles.add(folded);
    }
    flush();
  } finally {
    rows.close();
    insert.close();
  }
}
