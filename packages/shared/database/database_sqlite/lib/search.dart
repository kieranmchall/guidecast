part of 'database_sqlite.dart';

final class _SqlSearch implements LibrarySearchIndex {
  _SqlSearch(this.store);
  final _SqliteStore store;

  @override
  Future<LibraryMatches> read(
    String query, {
    required int offset,
    required int limit,
  }) async {
    store._check();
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
      final result = await _snapshot(store._path, grants, query, offset, limit);
      store._check();
      if (stale) throw DatabaseFailure.finished;
      return result;
    } finally {
      unawaited(changes.cancel());
    }
  }

  @override
  ListingRow? listing(LibraryKey key) {
    store._check();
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
Future<LibraryMatches> _snapshot(
  String path,
  List<(String, String)> grants,
  String query,
  int offset,
  int limit,
) => Isolate.run(
  () => _storage(() {
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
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
      final visible = db
          .select(
            'SELECT 1 FROM channels c WHERE ${_SqliteStore._allowed} LIMIT 1',
          )
          .isNotEmpty;
      if (!visible || query.isEmpty)
        return (
          visible: visible,
          titles: const <LibraryKind, List<LibraryMatch>>{},
          programmes: const <LibraryMatch>[],
        );
      LibraryPage page(LibraryKind kind) =>
          LibraryPage(kind, limit: limit, offset: offset);
      return (
        visible: true,
        titles: {
          for (final kind in LibraryKind.values)
            kind: _titles(db, page(kind), query),
        },
        programmes: _titles(
          db,
          page(LibraryKind.live),
          query,
          programmes: true,
        ),
      );
    } finally {
      db.close();
    }
  }),
);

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
    // Choose by title, never by query. A Unicode letter can fold to ASCII.
    // Avoid crossing into Dart for plain ASCII rows of the UTF-8 catalogue.
    String fold(String column) =>
        'CASE WHEN length(CAST($column AS BLOB))=length($column) THEN lower($column) ELSE fold_title($column) END';
    if (!programmes) {
      final rows = db.select(
        '''
          SELECT c.id,c.title FROM channels c
          WHERE c.kind=? AND instr(${fold('c.title')},?)>0 AND ${_SqliteStore._allowed}
          ORDER BY c.position LIMIT ? OFFSET ?
        ''',
        [page.kind.name, term, page.limit, page.offset],
      );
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
    // Resolve the same unique station as the guide. A vanished manual
    // station cannot fall back to automatic mapping. Never mix two feeds.
    final rows = db.select(
      '''
        WITH stations AS (
          SELECT s.source,s.channel FROM guide_stations s
          WHERE s.occurrences=1 AND ${_SqliteStore._visibleStation}
        )
        SELECT c.id,c.title AS channel,p.title,p.start,p.stop,p.source,p.channel AS station,
          COALESCE(m.minutes,0)+COALESCE(o.minutes,0) AS correction
        FROM channels c
        LEFT JOIN guide_mapping m ON m.live=c.id
        JOIN stations a ON a.channel=COALESCE(m.station,c.guide_id)
        JOIN guide_entries p ON p.channel=a.channel AND p.source=a.source
        LEFT JOIN guide_offsets o ON o.source=a.source
        WHERE c.kind='live' AND ${_SqliteStore._allowed} AND instr(${fold('p.title')},?)>0
        AND (a.source=m.source OR (
          m.source IS NULL AND NOT EXISTS (
            SELECT 1 FROM channels x WHERE x.kind='live' AND x.guide_id=c.guide_id AND x.id<>c.id
          ) AND (a.source='provider' OR NOT EXISTS (
            SELECT 1 FROM stations b WHERE b.source='provider' AND b.channel=a.channel
          ))
        ))
        AND NOT EXISTS (
          SELECT 1 FROM guide_entries d WHERE d.source=p.source AND d.channel=p.channel
            AND d.start=p.start AND d.rowid<p.rowid
        )
        ORDER BY c.position,p.start,p.rowid LIMIT ? OFFSET ?
      ''',
      [term, page.limit, page.offset],
    );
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
