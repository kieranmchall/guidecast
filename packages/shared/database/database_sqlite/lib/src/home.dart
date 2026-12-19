part of '../database_sqlite.dart';

// Keep only the first import timestamp for a dormant ID, never the title.
// This runs in the same transaction as publication, not during staging.
const _rememberPublication = '''
  INSERT OR IGNORE INTO import_dates(kind,id,first_ms)
  SELECT ?,id,? FROM incoming_channels
''';

void _migrateDates(Database db) {
  if (!db
      .select('PRAGMA table_info(channels)')
      .any((r) => r['name'] == 'added_ms')) {
    db.execute('ALTER TABLE channels ADD COLUMN added_ms INTEGER');
  }
  db.execute('''CREATE TABLE IF NOT EXISTS import_dates(
    kind TEXT NOT NULL, id TEXT NOT NULL, first_ms INTEGER NOT NULL,
    PRIMARY KEY(kind,id))''');
  // Older snapshots have one publication timestamp per section. Use the
  // earliest evidence we have. Unknown times sort together at the epoch.
  db.execute('''INSERT OR IGNORE INTO import_dates
    SELECT c.kind,c.id,COALESCE(p.success_ms,0)
    FROM channels c LEFT JOIN published p ON p.kind=c.kind
    WHERE c.kind IN ('movies','series')''');
  final update = db.prepare('UPDATE channels SET added_ms=? WHERE rowid=?');
  try {
    var after = 0;
    while (true) {
      final page = db.select(
        '''
        SELECT c.rowid AS row_id,c.added,d.first_ms FROM channels c
        JOIN import_dates d USING(kind,id) WHERE c.rowid>?
        ORDER BY c.rowid LIMIT ?
      ''',
        [after, ChannelBatch.maximum],
      );
      if (page.isEmpty) break;
      for (final row in page) {
        after = row['row_id'] as int;
        update.execute([
          additionMillis(row['added'] as String?) ?? row['first_ms'],
          after,
        ]);
      }
    }
  } finally {
    update.close();
  }
  db.execute(
    'CREATE INDEX IF NOT EXISTS recent_titles ON channels(kind,added_ms DESC,title,id)',
  );
  db.execute('''CREATE INDEX IF NOT EXISTS unfinished_titles
    ON watch_progress(updated_us DESC,kind,listing,episode)
    WHERE position_us IS NOT NULL''');
  db.userVersion = 13;
}

List<ListingRow> _recent(Database db, LibraryKind kind, int limit, int offset) {
  if (kind == LibraryKind.live ||
      offset < 0 ||
      limit <= 0 ||
      limit > ChannelPage.maximum) {
    throw DatabaseFailure.invalid;
  }
  final rows = db.select(
    '''
    SELECT c.id,c.title FROM channels c
    WHERE c.kind=? AND ${_SqliteStore._allowed} AND ${_SqliteStore._visible}
    ORDER BY c.added_ms DESC,c.title,c.id LIMIT ? OFFSET ?
  ''',
    [kind.name, limit, offset],
  );
  return List.unmodifiable(
    rows.map((row) => ListingRow(row['id'] as String, row['title'] as String)),
  );
}

List<UnfinishedRow> _unfinished(
  Database db,
  int limit,
  int offset,
  bool Function(UnfinishedRow)? supported,
) {
  if (offset < 0 || limit <= 0 || limit > ChannelPage.maximum)
    throw DatabaseFailure.invalid;
  // Stream the ordered index until the supported shelf fills. A format
  // change must not crowd older playable checkpoints out of the result.
  const projection =
      '''
    SELECT c.kind,c.id,c.title,e.id AS episode_id,e.title AS episode_title,p.position_us,
      COALESCE(m.rating,s.rating,c.rating) AS rating,
      CASE WHEN c.kind='movies' THEN c.format ELSE e.format END AS format
    FROM watch_progress p JOIN channels c ON c.kind=p.kind AND c.id=p.listing
    LEFT JOIN movie_extras m ON c.kind='movies' AND m.id=c.id AND m.title=c.title
    LEFT JOIN series_cache s ON c.kind='series' AND s.id=c.id AND s.title=c.title
    LEFT JOIN episodes e ON e.series=s.id AND e.id=p.episode
    WHERE (c.kind='movies' OR e.id IS NOT NULL) AND ${_SqliteStore._playable}
  ''';
  UnfinishedRow candidate(Row row) => (
    listing: LibraryKey(
      LibraryKind.values.byName(row['kind'] as String),
      row['id'] as String,
    ),
    title: row['title'] as String,
    rating: row['rating'] as String?,
    format: row['format'] as String?,
    episodeId: row['episode_id'] as String?,
    episodeTitle: row['episode_title'] as String?,
    position: row['position_us'] == null
        ? null
        : Duration(microseconds: row['position_us'] as int),
  );
  final query = db.prepare('''$projection
    AND (p.position_us IS NOT NULL OR (p.kind='series' AND p.playback_completion=1))
    AND (p.position_us IS NOT NULL OR EXISTS (
      SELECT 1 FROM watch_progress u WHERE u.kind='series'
        AND u.listing=p.listing AND u.position_us IS NOT NULL))
    ORDER BY p.updated_us DESC,p.kind,p.listing,p.episode
  ''');
  PreparedStatement? siblings;
  bool hasUnfinished(String series) {
    final statement = siblings ??= db.prepare('''$projection
      AND p.kind='series' AND p.listing=? AND p.position_us IS NOT NULL''');
    final rows = statement.selectCursor([series]);
    while (rows.moveNext()) {
      if (supported == null || supported(candidate(rows.current))) return true;
    }
    return false;
  }

  final seen = <LibraryKey>{};
  final result = <UnfinishedRow>[];
  try {
    final cursor = query.selectCursor();
    while (result.length < limit && cursor.moveNext()) {
      final item = candidate(cursor.current);
      if (supported != null && !supported(item)) continue;
      if (item.episodeId != null && !seen.add(item.listing)) continue;
      // A completion can move the marker, but cannot keep a finished
      // series on the shelf or borrow another episode's resume point.
      if (item.position == null && !hasUnfinished(item.listing.id)) continue;
      // Count only eligible listings toward the offset.
      if (offset > 0) {
        offset--;
        continue;
      }
      result.add(item);
    }
    return List.unmodifiable(result);
  } finally {
    siblings?.close();
    query.close();
  }
}
