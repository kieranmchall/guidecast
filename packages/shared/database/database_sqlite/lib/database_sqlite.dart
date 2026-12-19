import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:developer' show Timeline;
import 'dart:isolate';

import 'package:database_core/database_core.dart';
import 'package:sqlite3/sqlite3.dart';

import 'src/guide_queries.dart';
import 'src/guide_storage.dart';
import 'src/publication_checkpoint.dart';

part 'src/home.dart';
part 'channel_switching.dart';

part 'src/load.dart';
part 'search.dart';
part 'search_comparison.dart';
part 'search_session.dart';

/// The host supplies one file in application-private storage.
/// Only the synthetic benchmark opts into per-snapshot timing.
LocalDatabase openLocalDatabase(
  String path, {
  void Function(SearchSnapshotTiming)? onSearchTiming,
  void Function(PublicationTiming)? onPublicationTiming,
}) {
  if (path.trim().isEmpty || path == ':memory:' || path.contains('\u0000')) {
    throw DatabaseFailure.invalid;
  }
  return _connect(path, writer: false, onSearchTiming: onSearchTiming)
    .._onPublicationTiming = onPublicationTiming;
}

_SqliteStore _connect(
  String path, {
  required bool writer,
  bool guide = false,
  void Function(SearchSnapshotTiming)? onSearchTiming,
}) {
  final db = (guide ? guideWrite : _storage)(
    () => sqlite3.open(
      path,
      mode: writer ? OpenMode.readWrite : OpenMode.readWriteCreate,
    ),
  );
  try {
    // A cancelled writer can still be closing its WAL handle when the
    // session immediately reopens. Allow that transient lock to drain.
    db.execute('PRAGMA busy_timeout = 1000');
    db.execute('PRAGMA secure_delete = ON');
    db.execute(
      guide ? 'PRAGMA temp_store = FILE' : 'PRAGMA temp_store = MEMORY',
    );
    if (!writer) {
      _migrate(db);
      db.createFunction(
        functionName: 'fold_title',
        deterministic: true,
        function: (args) => (args.single as String).toLowerCase(),
      );
      db.execute(
        'CREATE TEMP TABLE session_unlocks(kind TEXT,id TEXT,PRIMARY KEY(kind,id))',
      );
      // Readers keep browsing the last publication during a large write.
      db.execute('PRAGMA journal_mode = WAL');
    }
    for (final entry in _schemas.entries) {
      db.execute(
        'CREATE TEMP TABLE incoming_${entry.key} (${entry.value.columns}, UNIQUE(${entry.value.key}))',
      );
    }
    return _SqliteStore(db, path, onSearchTiming);
  } catch (error) {
    db.close();
    if (guide && error is SqliteException)
      throw guideStorageError(error.resultCode, writing: true);
    throw writer ? DatabaseFailure.storage : DatabaseFailure.migration;
  }
}

const _columns = '''
  id INTEGER PRIMARY KEY CHECK (id > 0),
  group_id INTEGER NOT NULL CHECK (group_id > 0),
  title TEXT NOT NULL
''';

const _schemas = {
  'channels': (
    columns: 'id TEXT NOT NULL, title TEXT NOT NULL, artwork TEXT, summary TEXT, rating TEXT, year TEXT, added TEXT, format TEXT, guide_id TEXT, numeric_id INTEGER, added_ms INTEGER',
    key: 'id',
    placeholders: '?,?,?,?,?,?,?,?,?,?,?',
  ),
  'provider_groups': (
    columns: 'id TEXT NOT NULL, title TEXT NOT NULL',
    key: 'id',
    placeholders: '?,?',
  ),
  'memberships': (
    columns: 'id TEXT NOT NULL, group_id TEXT NOT NULL',
    key: 'id,group_id',
    placeholders: '?,?',
  ),
};

void _upgradeLibrary(Database db) {
  db.execute('ALTER TABLE channels RENAME TO legacy_live');
  for (final entry in _schemas.entries) {
    db.execute(
      'CREATE TABLE ${entry.key} (kind TEXT NOT NULL, position INTEGER NOT NULL, ${entry.value.columns}, PRIMARY KEY(kind,position), UNIQUE(kind,${entry.value.key}))',
    );
  }
  db.execute('CREATE INDEX numeric_channels ON channels(kind,numeric_id)');
  db.execute('CREATE INDEX membership_order ON memberships(kind,id,position)');
  db.execute('CREATE INDEX by_group ON memberships(kind,group_id,id)');
  db.execute(
    'CREATE TABLE published (kind TEXT PRIMARY KEY,total INTEGER NOT NULL)',
  );
  db.execute(
    '''INSERT INTO channels(kind,position,id,title,numeric_id)
    SELECT 'live',ROW_NUMBER() OVER (ORDER BY id),id,title,id FROM legacy_live''',
  );
  db.execute(
    '''INSERT INTO memberships SELECT 'live',ROW_NUMBER() OVER (ORDER BY id),id,group_id FROM legacy_live''',
  );
  db.execute(
    '''INSERT INTO published SELECT 'live',COUNT(*) FROM legacy_live HAVING COUNT(*)>0''',
  );
  db.execute('DROP TABLE legacy_live');
  db.userVersion = 3;
}

void _atomic(Database db, void Function() change, [PublicationTiming? timing]) {
  db.execute('BEGIN IMMEDIATE');
  try {
    change();
    timing?.committing = Timeline.now;
    db.execute('COMMIT');
    timing?.committed = Timeline.now;
  } catch (_) {
    if (!db.autocommit) db.execute('ROLLBACK');
    rethrow;
  }
}

ChannelRecord _channel(Row row) => ChannelRecord(
  ChannelId(row['id'] as int),
  ChannelGroupId(row['group_id'] as int),
  row['title'] as String,
);

void _validateLegacyRows(Database db) {
  final query = db.prepare(
    'SELECT id, group_id, title, favourite FROM old_channels',
  );
  try {
    final cursor = query.selectCursor();
    while (cursor.moveNext()) {
      _channel(cursor.current);
      final favourite = cursor.current['favourite'];
      if (favourite != 0 && favourite != 1) throw DatabaseFailure.migration;
    }
  } finally {
    query.close();
  }
}

const _upsertProgress = '''
  INSERT INTO watch_progress(kind,listing,episode,position_us,updated_us,audio_track,subtitle_track,playback_completion)
  VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(kind,listing,episode) DO UPDATE SET
  playback_completion=excluded.playback_completion,
  position_us=excluded.position_us, updated_us=excluded.updated_us,
  audio_track=excluded.audio_track, subtitle_track=excluded.subtitle_track''';
const _upsertChannelVideo = '''
  INSERT INTO channel_video(id,codec,width,height,fps) VALUES(?,?,?,?,?)
  ON CONFLICT(id) DO UPDATE SET codec=excluded.codec,width=excluded.width,
  height=excluded.height,fps=excluded.fps
  WHERE (codec,width,height,fps) IS NOT
    (excluded.codec,excluded.width,excluded.height,excluded.fps)
''';

void _migrate(Database db) {
  _atomic(db, () {
    final version = db.userVersion;
    if (version > 16 || version < 0) throw DatabaseFailure.migration;
    if (version < 2) {
      db.execute(
        'CREATE TABLE favourites (id INTEGER PRIMARY KEY CHECK (id > 0))',
      );
      if (version == 1) {
        db.execute('ALTER TABLE channels RENAME TO old_channels');
      }
      db.execute('CREATE TABLE channels ($_columns)');
      db.execute('CREATE INDEX channels_by_group ON channels(group_id, id)');
      if (version == 1) {
        _validateLegacyRows(db);
        db.execute(
          'INSERT INTO channels SELECT id, group_id, title FROM old_channels',
        );
        db.execute(
          'INSERT INTO favourites SELECT id FROM old_channels WHERE favourite = 1',
        );
        db.execute('DROP TABLE old_channels');
      }
      db.userVersion = 2;
    }
    if (version < 3) _upgradeLibrary(db);
    if (version < 4) {
      // Version 3 did not record publication times. Leave them unknown
      // until a complete refresh succeeds.
      db.execute('ALTER TABLE published ADD COLUMN success_ms INTEGER');
      db.execute('ALTER TABLE favourites RENAME TO live_favourites');
      db.execute(
        'CREATE TABLE favourites(kind TEXT NOT NULL,id TEXT NOT NULL,PRIMARY KEY(kind,id))',
      );
      db.execute(
        "INSERT INTO favourites SELECT 'live',id FROM live_favourites",
      );
      db.execute('DROP TABLE live_favourites');
      db.userVersion = 4;
    }
    if (version < 5) {
      db.execute(
        'CREATE TABLE guide_sources(source TEXT PRIMARY KEY,updated INTEGER NOT NULL)',
      );
      db.execute(
        'CREATE TABLE guide_stations(source TEXT,channel TEXT,occurrences INTEGER,PRIMARY KEY(source,channel))',
      );
      db.execute(
        'CREATE TABLE guide_entries(source TEXT,channel TEXT,start INTEGER,stop INTEGER,title TEXT)',
      );
      db.execute(
        'CREATE INDEX by_interval ON guide_entries(source,channel,start,stop)',
      );
      db.execute(
        'CREATE INDEX IF NOT EXISTS by_guide_id ON channels(kind,guide_id)',
      );
      db.userVersion = 5;
    }
    if (version < 6) {
      db.execute(
        'CREATE TABLE group_preferences(kind TEXT NOT NULL,id TEXT NOT NULL,rank INTEGER NOT NULL,hidden INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(kind,id))',
      );
      db.execute('CREATE INDEX group_ranks ON group_preferences(kind,rank)');
      db.userVersion = 6;
    }
    if (version < 7) {
      db.execute(
        'CREATE TABLE IF NOT EXISTS protected_groups(kind TEXT NOT NULL,id TEXT NOT NULL,PRIMARY KEY(kind,id))',
      );
      db.execute(
        'CREATE TABLE IF NOT EXISTS pin_state(singleton INTEGER PRIMARY KEY CHECK(singleton=1), failures INTEGER NOT NULL DEFAULT 0,retry_us INTEGER,reset_pending INTEGER NOT NULL DEFAULT 0)',
      );
      db.userVersion = 7;
    }
    if (version < 8) {
      db.execute(
        'CREATE TABLE IF NOT EXISTS movie_extras(id TEXT PRIMARY KEY, title TEXT NOT NULL, summary TEXT, duration TEXT, year TEXT, rating TEXT)',
      );
      db.userVersion = 8;
    }
    if (version < 9) {
      db.execute(
        'CREATE TABLE IF NOT EXISTS series_cache(id TEXT PRIMARY KEY,title TEXT NOT NULL,summary TEXT,year TEXT,rating TEXT)',
      );
      db.execute(
        'CREATE TABLE IF NOT EXISTS episodes(series TEXT NOT NULL, id TEXT NOT NULL, title TEXT NOT NULL, season INTEGER, number INTEGER, format TEXT, summary TEXT, PRIMARY KEY(series,id))',
      );
      db.userVersion = 9;
    }
    // Both experimental v10 layouts exist. Complete the missing columns
    // and tables in this same atomic upgrade without replacing saved rows.
    if (version < 11) {
      if (!db
          .select('PRAGMA table_info(guide_entries)')
          .any((row) => row['name'] == 'description')) {
        db.execute('ALTER TABLE guide_entries ADD COLUMN description TEXT');
      }
      if (!db
          .select('PRAGMA table_info(guide_stations)')
          .any((row) => row['name'] == 'label')) {
        db.execute('ALTER TABLE guide_stations ADD COLUMN label TEXT');
      }
      db.execute(
        'CREATE TABLE IF NOT EXISTS guide_mapping(live TEXT PRIMARY KEY,source TEXT,station TEXT,minutes INTEGER NOT NULL)',
      );
      db.execute(
        'CREATE TABLE IF NOT EXISTS guide_offsets(source TEXT PRIMARY KEY,minutes INTEGER NOT NULL)',
      );
      db.userVersion = 11;
    }
    // Channel observations can already have set v12 without this table.
    // Like favourites, progress outlives a temporary catalogue omission.
    // A movie uses the empty episode sentinel, never a valid episode ID.
    db.execute('''CREATE TABLE IF NOT EXISTS watch_progress(
      kind TEXT NOT NULL, listing TEXT NOT NULL, episode TEXT NOT NULL,
      position_us INTEGER CHECK (position_us > 0), updated_us INTEGER NOT NULL,
      CHECK ((kind='movies' AND episode='') OR (kind='series' AND episode!='')),
      PRIMARY KEY(kind,listing,episode))''');
    if (version < 15) {
      final columns = db
          .select('PRAGMA table_info(watch_progress)')
          .map((row) => row['name'])
          .toSet();
      for (final name in ['audio_track', 'subtitle_track']) {
        if (!columns.contains(name)) {
          db.execute('ALTER TABLE watch_progress ADD COLUMN $name TEXT');
        }
      }
    }
    // Older watched records may be manual edits. Keep their status without
    // promoting them above known playback checkpoints.
    if (version < 16 &&
        !db
            .select('PRAGMA table_info(watch_progress)')
            .any((row) => row['name'] == 'playback_completion')) {
      db.execute(
        'ALTER TABLE watch_progress ADD COLUMN playback_completion INTEGER NOT NULL DEFAULT 0',
      );
    }
    // Preparing the actual write validates both the columns and the unique
    // conflict target before the upgrade commits, without touching user data.
    db.prepare(_upsertProgress).close();
    // The parallel watch-progress migration may already have advanced
    // user_version. Never drop or recreate that branch's tables.
    db.execute('''CREATE TABLE IF NOT EXISTS channel_video(
      id TEXT PRIMARY KEY NOT NULL, codec TEXT, width INTEGER,
      height INTEGER, fps REAL)''');
    // Validate the unique conflict target and columns without writing a row.
    db.prepare(_upsertChannelVideo).close();
    // Both the guide and Search must reject a station shared with a locked
    // channel. Look up bindings by station instead of scanning live channels
    // for each visible row. These additive indexes also cover existing files.
    db.execute(
      'CREATE INDEX IF NOT EXISTS mapped_stations ON guide_mapping(source,station,live)',
    );
    db.execute(
      'CREATE INDEX IF NOT EXISTS station_sources ON guide_stations(channel,source,occurrences)',
    );
    if (version < 13) _migrateDates(db);
    if (version < 14) {
      db.execute('''CREATE TABLE IF NOT EXISTS guide_search(
        source TEXT NOT NULL, channel TEXT NOT NULL, block INTEGER NOT NULL,
        folded TEXT NOT NULL, PRIMARY KEY(channel,source,block)
      ) WITHOUT ROWID''');
      for (final source in GuideSource.values) {
        _indexProgrammes(db, source.name);
      }
      db.userVersion = 14;
    }
    if (version < 16) {
      db.execute(
        '''CREATE INDEX IF NOT EXISTS playback_activity
        ON watch_progress(updated_us DESC,kind,listing,episode)
        WHERE position_us IS NOT NULL OR (kind='series' AND playback_completion=1)''',
      );
      db.execute('DROP INDEX IF EXISTS unfinished_titles');
      db.execute(
        '''CREATE INDEX IF NOT EXISTS unfinished_series
        ON watch_progress(listing) WHERE kind='series' AND position_us IS NOT NULL''',
      );
      db.userVersion = 16;
    }
    db.select('SELECT source,channel,block,folded FROM guide_search LIMIT 0');
    db.select('SELECT kind,id,first_ms FROM import_dates LIMIT 0');
    db.select('SELECT added_ms FROM channels LIMIT 0');
    db.select(
      'SELECT g.kind,g.id,s.failures,s.retry_us,s.reset_pending FROM protected_groups g,pin_state s LIMIT 0',
    );
    db.select(
      '''SELECT c.kind,c.id,c.title,c.artwork,c.position,m.group_id,g.title,f.kind,f.id,p.total,p.success_ms
      FROM channels c,memberships m,provider_groups g,favourites f,published p LIMIT 0''',
    );
  });
}

// Stable, non-URL tags in the existing nullable column. Previous nulls and
// validated references read unchanged. Unknown text still requires validation.
const _invalidArtwork = '!invalid', _privateArtwork = '!private';
ArtworkRejection? _rejection(Row row) => switch (row['artwork']) {
  _invalidArtwork => ArtworkRejection.invalid,
  _privateArtwork => ArtworkRejection.private,
  _ => null,
};
String? _reference(Row row) =>
    _rejection(row) == null ? row['artwork'] as String? : null;

T _storage<T>(T Function() operation) {
  try {
    return operation();
  } on DatabaseFailure {
    rethrow;
  } catch (_) {
    throw DatabaseFailure.storage;
  }
}

final class _SqliteStore implements LocalDatabase, SnapshotOwner {
  _SqliteStore(this._db, this._path, this._onSearchTiming);
  final void Function(SearchSnapshotTiming)? _onSearchTiming;
  void Function(PublicationTiming)? _onPublicationTiming;
  // Allocated only by an instrumented background writer.
  PublicationTiming? _writerTiming;
  @override
  List<UnfinishedRow> unfinishedTitles(
    int limit, {
    int offset = 0,
    bool Function(UnfinishedRow)? supported,
  }) {
    _check();
    return _storage(() => _unfinished(_db, limit, offset, supported));
  }

  @override
  List<ListingRow> recentTitles(LibraryKind kind, int limit, {int offset = 0}) {
    _check();
    return _storage(() => _recent(_db, kind, limit, offset));
  }

  final String _path;
  final Database _db;
  final _events = StreamController<DatabaseChange>.broadcast();
  SectionLoad? _pending;
  @override
  final readers = SnapshotReaders();

  static const _progressListing =
      '''
    SELECT 1 FROM channels c WHERE c.kind=?1 AND c.id=?2 AND $_playable
    AND (?3='' OR EXISTS (SELECT 1 FROM episodes e JOIN series_cache s ON s.id=e.series
      WHERE e.series=c.id AND e.id=?3 AND s.title=c.title))
  ''';

  List<String> _progressIds(ProgressKey key) => [
    key.listing.kind.name,
    key.listing.id,
    key.episodeId ?? '',
  ];

  bool _progressAllowed(ProgressKey key) {
    _check();
    return _storage(
      () => _db.select(_progressListing, _progressIds(key)).isNotEmpty,
    );
  }

  @override
  late final progress = ProgressStore(
    allowed: _progressAllowed,
    read: (key) {
      _check();
      return _storage(() {
        final row = _db.select(
          '''SELECT position_us,updated_us,audio_track,subtitle_track,playback_completion FROM watch_progress
          WHERE kind=?1 AND listing=?2 AND episode=?3 AND EXISTS ($_progressListing)''',
          _progressIds(key),
        ).firstOrNull;
        if (row == null) return null;
        final updated = _instant(row['updated_us']);
        final offset = row['position_us'] as int?;
        return offset == null
            ? WatchProgress.watched(
                updated,
                playbackCompletion: row['playback_completion'] == 1,
              )
            : WatchProgress.resume(
                Duration(microseconds: offset),
                updated,
                tracks: (
                  audio: row['audio_track'] as String?,
                  subtitle: row['subtitle_track'] as String?,
                ),
              );
      });
    },
    persist: (key, value) {
      _check();
      var accepted = false, changed = false;
      // A background publication cannot relock or remove this item between
      // the permission check and the checkpoint.
      _storage(
        () => _atomic(_db, () {
          if (!_progressAllowed(key)) return;
          accepted = true;
          final ids = _progressIds(key);
          if (value == null) {
            _db.execute(
              'DELETE FROM watch_progress WHERE kind=? AND listing=? AND episode=?',
              ids,
            );
          } else {
            _db.execute(_upsertProgress, [
              ...ids,
              value.position?.inMicroseconds,
              value.updated.microsecondsSinceEpoch,
              value.tracks.audio,
              value.tracks.subtitle,
              value.playbackCompletion ? 1 : 0,
            ]);
          }
          changed = _db.updatedRows != 0;
        }),
      );
      if (changed) _events.add(DatabaseChange.progress);
      return accepted;
    },
  );

  BatchLoad<GuideEntry>? _guide;
  @override
  BatchLoad<GuideEntry> beginGuideLoad(GuideSource source) {
    _check();
    if (_guide != null) throw DatabaseFailure.busy;
    return _guide = _BackgroundLoad<GuideEntry>(
      this,
      source,
      () => _guide = null,
      () {
        if (!_events.isClosed) _events.add(DatabaseChange.guide);
      },
    );
  }

  // A single locked membership wins over a different visible or unlocked
  // group. Filter in each query before ordering, paging and projections.
  static const _allowed = allowedListing;

  @override
  bool get resetPending {
    _check();
    return _storage(
      () => _db
          .select('SELECT 1 FROM pin_state WHERE reset_pending=1')
          .isNotEmpty,
    );
  }

  @override
  void markResetPending() {
    _check();
    _storage(
      () => _db.execute(
        'INSERT INTO pin_state(singleton,reset_pending) VALUES(1,1) ON CONFLICT(singleton) DO UPDATE SET reset_pending=1',
      ),
    );
    progress.invalidate();
    _events.add(DatabaseChange.reset);
  }

  @override
  PinAttempts get pinAttempts {
    _check();
    return _storage(() {
      final row = _db
          .select('SELECT failures,retry_us FROM pin_state WHERE singleton=1')
          .firstOrNull;
      final time = row?['retry_us'];
      return (
        failures: row?['failures'] as int? ?? 0,
        retryAfter: time == null ? null : _instant(time),
      );
    });
  }

  @override
  void recordAttempts(PinAttempts attempts) {
    _check();
    _storage(
      () => _db.execute(
        'INSERT INTO pin_state(singleton,failures,retry_us) VALUES(1,?,?) ON CONFLICT(singleton) DO UPDATE SET failures=excluded.failures,retry_us=excluded.retry_us',
        [attempts.failures, attempts.retryAfter?.microsecondsSinceEpoch],
      ),
    );
  }

  @override
  bool get hasProtection {
    _check();
    return _storage(
      () => _db.select('SELECT 1 FROM protected_groups LIMIT 1').isNotEmpty,
    );
  }

  @override
  GroupAccess groupAccess(LibraryKey key) {
    _check();
    return _storage(() {
      final match = _db.select(
        'SELECT u.id AS grant_id FROM protected_groups g LEFT JOIN session_unlocks u ON g.kind=u.kind AND g.id=u.id WHERE g.kind=? AND g.id=?',
        [key.kind.name, key.id],
      ).firstOrNull;
      return match == null
          ? GroupAccess.normal
          : match['grant_id'] == null
          ? GroupAccess.locked
          : GroupAccess.unlocked;
    });
  }

  @override
  void setProtected(LibraryKey key, {required bool enabled}) {
    _check();
    final args = [key.kind.name, key.id];
    _storage(
      () => _atomic(_db, () {
        if (!enabled) progress.recheckAccess();
        _db.execute('DELETE FROM session_unlocks WHERE kind=? AND id=?', args);
        _db.execute(
          enabled
              ? 'INSERT OR IGNORE INTO protected_groups VALUES(?,?)'
              : 'DELETE FROM protected_groups WHERE kind=? AND id=?',
          args,
        );
      }),
    );
    progress.recheckAccess();
    _events.add(DatabaseChange.groups);
  }

  @override
  void unlockGroup(LibraryKey key) {
    _check();
    if (groupAccess(key) == GroupAccess.normal) throw DatabaseFailure.invalid;
    _storage(
      () => _atomic(_db, () {
        // A background publication can commit before its acknowledgement
        // reaches this handle. Check the old grant state under the same lock.
        progress.recheckAccess();
        _db.execute('INSERT OR IGNORE INTO session_unlocks VALUES(?,?)', [
          key.kind.name,
          key.id,
        ]);
      }),
    );
    _events.add(DatabaseChange.groups);
  }

  @override
  void relockGroups([LibraryKey? only]) {
    _check();
    _storage(() {
      if (only == null) {
        _db.execute('DELETE FROM session_unlocks');
      } else {
        _db.execute('DELETE FROM session_unlocks WHERE kind=? AND id=?', [
          only.kind.name,
          only.id,
        ]);
      }
    });
    progress.recheckAccess();
    _events.add(DatabaseChange.groups);
  }

  // Five fixed statements, scoped to this connection. Reuse the compiled
  // query only. Always read the current memberships, grants and programme
  // intervals, even before asynchronous change notifications arrive.
  final _guideReads = <String, PreparedStatement>{};
  ResultSet _guideRows(String sql, List<Object> arguments) =>
      _guideReads.putIfAbsent(sql, () => _db.prepare(sql)).select(arguments);

  @override
  bool canAccessListing(LibraryKey key) {
    _check();
    return _storage(
      () => _guideRows(
        'SELECT 1 FROM channels c WHERE c.kind=? AND c.id=? AND $_allowed',
        [key.kind.name, key.id],
      ).isNotEmpty,
    );
  }

  @override
  bool visibleSeries(String id, String title) {
    _check();
    return _storage(
      () => _db.select(
        "SELECT 1 FROM channels c WHERE c.kind='series' AND c.id=? AND c.title=? AND $_playable",
        [id, title],
      ).isNotEmpty,
    );
  }

  @override
  SeriesCache? seriesDetails(String id, String title) {
    if (!visibleSeries(id, title)) return null;
    return _storage(() {
      final records = _db.select(
        'SELECT * FROM series_cache WHERE id=? AND title=?',
        [id, title],
      );
      if (records.isEmpty) return null;
      final row = records.single;
      return (
        extras: TitleExtras(
          summary: row['summary'] as String?,
          year: row['year'] as String?,
          rating: row['rating'] as String?,
        ),
        rows: List<EpisodeRow>.unmodifiable(
          _db
              .select('SELECT * FROM episodes WHERE series=? ORDER BY rowid', [
                id,
              ])
              .map(
                (r) => EpisodeRow(
                  r['id'] as String,
                  r['title'] as String,
                  season: r['season'] as int?,
                  number: r['number'] as int?,
                  format: r['format'] as String?,
                  summary: r['summary'] as String?,
                ),
              ),
        ),
      );
    });
  }

  @override
  void cacheEpisodes(
    String id,
    String title,
    List<EpisodeRow> rows, {
    TitleExtras? extras,
  }) {
    _check();
    if (rows.map((row) => row.id).toSet().length != rows.length)
      throw DatabaseFailure.invalid;
    _storage(
      () => _atomic(_db, () {
        // The catalogue writer can replace this ID on another connection.
        if (!visibleSeries(id, title)) throw DatabaseFailure.invalid;
        _db.execute(
          'INSERT OR REPLACE INTO series_cache(id,title,summary,year,rating) VALUES (?,?,?,?,?)',
          [id, title, extras?.summary, extras?.year, extras?.rating],
        );
        _db.execute('DELETE FROM episodes WHERE series=?', [id]);
        final insert = _db.prepare(
          'INSERT INTO episodes(series,id,title,season,number,format,summary) VALUES (?,?,?,?,?,?,?)',
        );
        try {
          for (final row in rows) {
            insert.execute([
              id,
              row.id,
              row.title,
              row.season,
              row.number,
              row.format,
              row.summary,
            ]);
          }
        } finally {
          insert.close();
        }
      }),
    );
    progress.recheckAccess();
    _events.add(DatabaseChange.progress);
  }

  @override
  bool visibleMovie(String id, String title) {
    _check();
    return _storage(
      () => _db.select(
        "SELECT 1 FROM channels c WHERE c.kind='movies' AND c.id=? AND c.title=? AND $_playable",
        [id, title],
      ).isNotEmpty,
    );
  }

  @override
  TitleExtras? movieExtras(String id, String title) {
    if (!visibleMovie(id, title)) return null;
    final row = _storage(
      () => _db.select('SELECT * FROM movie_extras WHERE id=? AND title=?', [
        id,
        title,
      ]).firstOrNull,
    );
    if (row == null) return null;
    return TitleExtras(
      summary: row['summary'] as String?,
      duration: row['duration'] as String?,
      year: row['year'] as String?,
      rating: row['rating'] as String?,
    );
  }

  @override
  void cacheMovie(String id, String title, TitleExtras extras) {
    if (!visibleMovie(id, title)) throw DatabaseFailure.invalid;
    _storage(
      () => _db.execute(
        'INSERT OR REPLACE INTO movie_extras(id,title,summary,duration,year,rating) VALUES (?,?,?,?,?,?)',
        [
          id,
          title,
          extras.summary,
          extras.duration,
          extras.year,
          extras.rating,
        ],
      ),
    );
    // Continue Watching includes the cached movie rating.
    _events.add(DatabaseChange.progress);
  }

  @override
  GuideSettings? guideSettings(String liveId) {
    final key = LibraryKey(LibraryKind.live, liveId);
    _check();
    return guideRead(() {
      final row = _guideRows(
        '''
        SELECT m.source,m.station,m.minutes,
          (SELECT minutes FROM guide_offsets WHERE source='provider') AS provider,
          (SELECT minutes FROM guide_offsets WHERE source='extra') AS extra
        FROM channels c LEFT JOIN guide_mapping m ON m.live=c.id
        WHERE c.kind='live' AND c.id=? AND $_allowed
      ''',
        [key.id],
      ).firstOrNull;
      if (row == null) return null;
      return GuideSettings(
        manual: row['source'] == null
            ? null
            : (
                source: GuideSource.values.byName(row['source'] as String),
                id: row['station'] as String,
              ),
        channel: row['minutes'] as int? ?? 0,
        provider: row['provider'] as int? ?? 0,
        extra: row['extra'] as int? ?? 0,
      );
    });
  }

  @override
  void saveGuideSettings(String liveId, GuideSettings settings) {
    if (!canAccessListing(LibraryKey(LibraryKind.live, liveId)))
      throw DatabaseFailure.invalid;
    settings.validate();
    _storage(
      () => _atomic(_db, () {
        _db.execute('INSERT OR REPLACE INTO guide_mapping VALUES(?,?,?,?)', [
          liveId,
          settings.manual?.source.name,
          settings.manual?.id,
          settings.channel,
        ]);
        for (final source in GuideSource.values) {
          _db.execute('INSERT OR REPLACE INTO guide_offsets VALUES(?,?)', [
            source.name,
            source == GuideSource.provider ? settings.provider : settings.extra,
          ]);
        }
      }),
    );
    _events.add(DatabaseChange.guide);
  }

  static const _visibleStation = visibleStation;

  @override
  List<StationMatch> findStations(String query, int offset) {
    _check();
    if (offset < 0 || query.length > 1024) throw DatabaseFailure.invalid;
    return guideRead(
      () => List.unmodifiable(
        _db
            .select(
              '''
      SELECT s.* FROM guide_stations s WHERE occurrences=1
      AND (instr(lower(channel),lower(?))>0 OR instr(lower(label),lower(?))>0)
      AND $_visibleStation ORDER BY source,channel LIMIT 6 OFFSET ?
    ''',
              [query, query, offset],
            )
            .map<StationMatch>(
              (row) => (
                key: (
                  source: GuideSource.values.byName(row['source'] as String),
                  id: row['channel'] as String,
                ),
                name: row['label'] as String?,
              ),
            ),
      ),
    );
  }

  @override
  String? guideIdFor(String liveId) {
    _check();
    return guideRead(
      () =>
          _guideRows(
                '''
      SELECT guide_id FROM channels c WHERE c.kind='live' AND c.id=? AND c.guide_id IS NOT NULL AND $_allowed
      AND NOT EXISTS (SELECT 1 FROM channels x WHERE x.kind='live' AND x.guide_id=c.guide_id AND x.id<>c.id)
    ''',
                [liveId],
              ).firstOrNull?['guide_id']
              as String?,
    );
  }

  @override
  GuideLoad beginGuide(GuideSource source) {
    _check();
    if (_guide != null) throw DatabaseFailure.busy;
    final key = source.name;
    void clear() {
      _db.execute('DELETE FROM staging_stations');
      _db.execute('DELETE FROM staging_entries');
    }

    guideWrite(() {
      _db.execute(
        'CREATE TEMP TABLE IF NOT EXISTS staging_stations(channel TEXT PRIMARY KEY,occurrences INTEGER,label TEXT)',
      );
      _db.execute(
        'CREATE TEMP TABLE IF NOT EXISTS staging_entries(channel TEXT,start INTEGER,stop INTEGER,title TEXT,description TEXT)',
      );
      clear();
    });
    final tx = GuideLoad(
      (batch) => guideWrite(() {
        final station = _db.prepare(
          'INSERT INTO staging_stations VALUES(?,1,?) ON CONFLICT(channel) DO UPDATE SET occurrences=occurrences+1',
        );
        final interval = _db.prepare(
          'INSERT INTO staging_entries VALUES(?,?,?,?,?)',
        );
        try {
          for (final entry in batch) {
            switch (entry) {
              case GuideStation():
                station.execute([entry.channel, entry.name]);
              case GuideInterval():
                interval.execute([
                  entry.channel,
                  entry.start.microsecondsSinceEpoch,
                  entry.end.microsecondsSinceEpoch,
                  entry.title,
                  entry.description,
                ]);
            }
          }
        } finally {
          interval.close();
          station.close();
        }
      }),
      (time) {
        guideWrite(
          () => _atomic(_db, () {
            _db.execute('DELETE FROM guide_stations WHERE source=?', [key]);
            _db.execute('DELETE FROM guide_entries WHERE source=?', [key]);
            _db.execute(
              'INSERT INTO guide_stations SELECT ?,* FROM staging_stations',
              [key],
            );
            _db.execute(
              'INSERT INTO guide_entries SELECT ?,* FROM staging_entries',
              [key],
            );
            _indexProgrammes(_db, key);
            _db.execute('INSERT OR REPLACE INTO guide_sources VALUES(?,?)', [
              key,
              time.microsecondsSinceEpoch,
            ]);
            clear();
          }, _writerTiming),
        );
        _guide = null;
        _events.add(DatabaseChange.guide);
      },
      () {
        _guide = null;
        guideWrite(clear);
      },
    );
    _guide = tx;
    return tx;
  }

  DateTime _instant(Object? value) =>
      DateTime.fromMicrosecondsSinceEpoch(value as int, isUtc: true);

  @override
  DateTime? guideSuccess(GuideSource source) {
    _check();
    return guideRead(() {
      final row = _db.select(
        'SELECT updated FROM guide_sources WHERE source=?',
        [source.name],
      ).firstOrNull;
      return row == null ? null : _instant(row['updated']);
    });
  }

  @override
  bool hasStation(GuideSource source, String channel) {
    _check();
    return guideRead(
      () => _guideRows(
        'SELECT 1 FROM guide_stations s WHERE source=? AND channel=? AND occurrences=1 AND $_visibleStation',
        [source.name, channel],
      ).isNotEmpty,
    );
  }

  @override
  void removeExtraGuide() {
    _check();
    if (_guide != null) throw DatabaseFailure.busy;
    final args = [GuideSource.extra.name];
    _storage(
      () => _atomic(_db, () {
        _db.execute('DELETE FROM guide_search WHERE source=?', args);
        _db.execute('DELETE FROM guide_entries WHERE source=?', args);
        _db.execute('DELETE FROM guide_stations WHERE source=?', args);
        _db.execute('DELETE FROM guide_sources WHERE source=?', args);
        // Explicit removal restores automatic matching. A refresh that merely
        // loses a station instead preserves its selection for repair.
        _db.execute(
          'UPDATE guide_mapping SET source=NULL, station=NULL WHERE source=?',
          args,
        );
      }),
    );
    _events.add(DatabaseChange.guide);
  }

  @override
  List<GuideInterval> programmes(GuideWindow window) {
    _check();
    return guideRead(
      () => List.unmodifiable(
        _guideRows(guideWindowSql, [
          window.source.name,
          window.channel,
          window.end.microsecondsSinceEpoch,
          window.start.microsecondsSinceEpoch,
          window.limit,
        ]).map(
          (row) => GuideInterval(
            window.channel,
            _instant(row['start']),
            _instant(row['stop']),
            row['title'] as String,
            description: row['description'] as String?,
          ),
        ),
      ),
    );
  }

  void _check() {
    if (_events.isClosed) throw DatabaseFailure.closed;
  }

  @override
  Stream<DatabaseChange> get changes => _events.stream;

  @override
  List<ChannelView> channels(ChannelPage page) {
    _check();
    return _storage(() {
      final group = page.group;
      const membership =
          'SELECT 1 FROM memberships WHERE kind=c.kind AND id=c.id';
      final filter = switch (group?.value) {
        null => '',
        0 =>
          'AND (NOT EXISTS ($membership) OR EXISTS ($membership AND group_id=?))',
        _ => 'AND EXISTS ($membership AND group_id=?)',
      };
      final rows = _db.select(
        '''
        SELECT c.numeric_id, c.title, f.id AS favourite,
          (SELECT group_id FROM memberships WHERE kind=c.kind AND id=c.id ORDER BY position LIMIT 1) AS group_id
        FROM channels c LEFT JOIN favourites f ON c.kind=f.kind AND c.id=f.id
        WHERE c.kind='live' AND c.numeric_id > ? AND $_allowed $filter
        ORDER BY c.numeric_id LIMIT ?
      ''',
        [page.after?.value ?? 0, if (group != null) group.value, page.limit],
      );
      return List<ChannelView>.unmodifiable(
        rows.map((row) {
          final primary =
              int.tryParse(row['group_id'] as String? ?? '', radix: 10) ?? 0;
          final membership =
              group ??
              (primary == 0
                  ? const ChannelGroupId.ungrouped()
                  : ChannelGroupId(primary));
          return (
            channel: ChannelRecord(
              ChannelId(row['numeric_id'] as int),
              membership,
              row['title'] as String,
            ),
            favourite: row['favourite'] != null,
          );
        }),
      );
    });
  }

  @override
  CatalogueTransaction beginCatalogue() =>
      channelImport(beginSection(LibraryKind.live));

  @override
  SectionLoad beginLoad(LibraryKind kind) {
    _check();
    if (_pending != null) throw DatabaseFailure.busy;
    return _pending = _BackgroundLoad<LibraryRow>(
      this,
      kind,
      () => _pending = null,
      () {
        if (!_events.isClosed) _cataloguePublished();
      },
    );
  }

  @override
  SectionTransaction beginSection(LibraryKind kind) {
    _check();
    if (_pending != null) throw DatabaseFailure.busy;
    _clearStage();
    return _pending = SectionTransaction(
      stage: _stage,
      publish: (success) => _publish(kind, success),
      discard: () {
        _pending = null;
        _clearStage();
      },
    );
  }

  void _clearStage() => _storage(() {
    for (final table in _schemas.keys) {
      _db.execute('DELETE FROM incoming_$table');
    }
  });

  void _stage(List<LibraryRow> batch) {
    _storage(() {
      final insert = <String, PreparedStatement>{};
      try {
        for (final entry in _schemas.entries) {
          insert[entry.key] = _db.prepare(
            'INSERT INTO incoming_${entry.key} VALUES(${entry.value.placeholders})',
          );
        }
        for (final row in batch) {
          switch (row) {
            case GroupRow():
              insert['provider_groups']!.execute([row.id, row.title]);
            case ListingRow():
              insert['channels']!.execute([
                row.id,
                row.title,
                switch (row.artworkRejection) {
                  ArtworkRejection.invalid => _invalidArtwork,
                  ArtworkRejection.private => _privateArtwork,
                  null => row.artwork,
                },
                row.summary,
                row.rating,
                row.year,
                row.added,
                row.format,
                row.guideId,
                row.numericId,
                additionMillis(row.added),
              ]);
              for (final group in row.groups) {
                insert['memberships']!.execute([row.id, group]);
              }
          }
        }
      } on SqliteException catch (error) {
        if (error.extendedResultCode ==
            SqlExtendedError.SQLITE_CONSTRAINT_UNIQUE)
          throw DatabaseFailure.invalid;
        rethrow;
      } finally {
        for (final stmt in insert.values) {
          stmt.close();
        }
      }
    });
  }

  void _publish(LibraryKind kind, DateTime? success) {
    _storage(
      () => _atomic(_db, () {
        if (kind != LibraryKind.live) {
          _db.execute(_rememberPublication, [
            kind.name,
            success?.millisecondsSinceEpoch ?? 0,
          ]);
          _db.execute(
            '''UPDATE incoming_channels SET added_ms=(
            SELECT first_ms FROM import_dates WHERE kind=? AND id=incoming_channels.id
          ) WHERE added_ms IS NULL''',
            [kind.name],
          );
        }
        // Staging rowid is the incoming position. Leave a key in place
        // when it already owns that slot. Only moved keys need temporary
        // negative positions to make room for swaps and insertions.
        for (final entry in _schemas.entries) {
          final table = entry.key;
          final key = entry.value.key;
          final join = key
              .split(',')
              .map((column) => 'src.$column=$table.$column')
              .join(' AND ');
          final update = switch (table) {
            'channels' => ', title=excluded.title,artwork=excluded.artwork,summary=excluded.summary,rating=excluded.rating,year=excluded.year,added=excluded.added,format=excluded.format,guide_id=excluded.guide_id,numeric_id=excluded.numeric_id,added_ms=excluded.added_ms',
            'provider_groups' => ', title=excluded.title',
            // Memberships carry no other mutable fields. Listings and
            // group names must still refresh even when they do not move.
            'memberships' => ' WHERE memberships.position<>excluded.position',
            _ => '',
          };
          _db.execute(
            'DELETE FROM $table WHERE kind=? AND NOT EXISTS (SELECT 1 FROM incoming_$table src WHERE $join)',
            [kind.name],
          );
          _db.execute(
            '''UPDATE $table SET position=-position WHERE kind=? AND NOT EXISTS
              (SELECT 1 FROM incoming_$table src
               WHERE src.rowid=$table.position AND $join)''',
            [kind.name],
          );
          _db.execute(
            '''INSERT INTO $table SELECT ?,rowid,* FROM incoming_$table WHERE true
              ON CONFLICT(kind,$key) DO UPDATE SET position=excluded.position$update''',
            [kind.name],
          );
        }
        if (kind == LibraryKind.movies) {
          _db.execute(
            "DELETE FROM movie_extras WHERE NOT EXISTS (SELECT 1 FROM channels c WHERE c.kind='movies' AND c.id=movie_extras.id AND c.title=movie_extras.title)",
          );
        }
        if (kind == LibraryKind.series) {
          _db.execute(
            "DELETE FROM series_cache WHERE NOT EXISTS (SELECT 1 FROM channels c WHERE c.kind='series' AND c.id=series_cache.id AND c.title=series_cache.title)",
          );
          _db.execute(
            'DELETE FROM episodes WHERE NOT EXISTS (SELECT 1 FROM series_cache s WHERE s.id=episodes.series)',
          );
        }
        if (_custom(kind)) _appendGroups(kind);
        _db.execute(
          'INSERT OR REPLACE INTO published(kind,total,success_ms) SELECT ?,COUNT(*),? FROM incoming_channels',
          [kind.name, success?.millisecondsSinceEpoch],
        );
        _clearStage();
      }, _writerTiming),
    );
    _pending = null;
    _cataloguePublished();
  }

  void _cataloguePublished() {
    progress.recheckAccess();
    _events.add(DatabaseChange.catalogue);
  }

  @override
  int? count(LibraryKind kind) {
    _check();
    return _storage(
      () =>
          _db.select('SELECT total FROM published WHERE kind=?', [
                kind.name,
              ]).firstOrNull?['total']
              as int?,
    );
  }

  bool _custom(LibraryKind kind) => _db.select(
    'SELECT 1 FROM group_preferences WHERE kind=? LIMIT 1',
    [kind.name],
  ).isNotEmpty;

  // Ranks are independent of provider positions. Missing IDs retain their
  // slot and new IDs follow all known groups, in the incoming order.
  void _appendGroups(LibraryKind kind) {
    _db.execute(
      '''
      INSERT OR IGNORE INTO group_preferences(kind,id,rank)
      SELECT kind,id,position+COALESCE((SELECT MAX(rank) FROM group_preferences WHERE kind=?),0)
      FROM provider_groups WHERE kind=? ORDER BY position''',
      [kind.name, kind.name],
    );
  }

  static const _joinedGroups = '''
    FROM provider_groups g LEFT JOIN group_preferences p ON p.kind=g.kind AND p.id=g.id
    WHERE g.kind=? AND (? OR COALESCE(p.hidden,0)=0 OR EXISTS (
      SELECT 1 FROM protected_groups pg LEFT JOIN session_unlocks u
      ON u.kind=pg.kind AND u.id=pg.id
      WHERE pg.kind=g.kind AND pg.id=g.id AND u.id IS NULL))''';

  @override
  List<GroupRow> groups(LibraryPage page) {
    _check();
    return _storage(
      () => List.unmodifiable(
        _db
            .select(
              'SELECT g.id,g.title,p.hidden $_joinedGroups ORDER BY COALESCE(p.rank,g.position) LIMIT ? OFFSET ?',
              [
                page.kind.name,
                page.includeHidden ? 1 : 0,
                page.limit,
                page.offset,
              ],
            )
            .map(
              (r) => GroupRow(
                r['id'] as String,
                r['title'] as String,
                hidden: r['hidden'] == 1,
              ),
            ),
      ),
    );
  }

  @override
  int? groupIndex(LibraryKey key, {required bool includeHidden}) {
    _check();
    return _storage(
      () =>
          _db
                  .select(
                    '''
      SELECT idx FROM (SELECT g.id,ROW_NUMBER() OVER(ORDER BY COALESCE(p.rank,g.position))-1 idx
      $_joinedGroups) WHERE id=?''',
                    [key.kind.name, includeHidden ? 1 : 0, key.id],
                  )
                  .firstOrNull?['idx']
              as int?,
    );
  }

  @override
  void changeGroup(LibraryKey key, GroupChange change) {
    _check();
    final kind = key.kind.name;
    _storage(
      () => _atomic(_db, () {
        if (groupIndex(key, includeHidden: true) == null)
          throw DatabaseFailure.invalid;
        _appendGroups(key.kind);
        switch (change) {
          case GroupChange.hide || GroupChange.restore:
            _db.execute(
              'UPDATE group_preferences SET hidden=? WHERE kind=? AND id=?',
              [change == GroupChange.hide ? 1 : 0, kind, key.id],
            );
          case GroupChange.up || GroupChange.down:
            final up = change == GroupChange.up;
            final rank = _db.select(
              'SELECT rank FROM group_preferences WHERE kind=? AND id=?',
              [kind, key.id],
            ).single['rank'];
            final target = _db
                .select(
                  '''
            SELECT p.id,p.rank FROM group_preferences p JOIN provider_groups g ON g.kind=p.kind AND g.id=p.id
            WHERE p.kind=? AND p.rank ${up ? '<' : '>'} ? ORDER BY p.rank ${up ? 'DESC' : 'ASC'} LIMIT 1''',
                  [kind, rank],
                )
                .firstOrNull;
            if (target == null) return;
            _db.execute(
              'UPDATE group_preferences SET rank=CASE id WHEN ? THEN ? ELSE ? END WHERE kind=? AND id IN (?,?)',
              [key.id, target['rank'], rank, kind, key.id, target['id']],
            );
        }
      }),
    );
    if (change == GroupChange.hide) progress.recheckAccess();
    _events.add(DatabaseChange.groups);
  }

  @override
  void resetGroups(LibraryKind kind) {
    _check();
    _storage(
      () => _db.execute('DELETE FROM group_preferences WHERE kind=?', [
        kind.name,
      ]),
    );
    _events.add(DatabaseChange.groups);
  }

  // Filter before LIMIT. A listing shared with another visible group is
  // still browsable. Favourites and raw catalogue counts remain untouched.
  static const _visible = '''
    (NOT EXISTS(SELECT 1 FROM memberships m WHERE m.kind=c.kind AND m.id=c.id)
      OR EXISTS(SELECT 1 FROM memberships m LEFT JOIN group_preferences p
      ON p.kind=m.kind AND p.id=m.group_id WHERE m.kind=c.kind AND m.id=c.id AND COALESCE(p.hidden,0)=0))''';
  static const _saved =
      'EXISTS(SELECT 1 FROM favourites f WHERE f.kind=c.kind AND f.id=c.id)';

  // Hidden groups leave normal browsing, but their saved entries can still
  // be opened. A PIN lock or a pending reset always wins.
  static const _playable = '($_allowed) AND (($_visible) OR ($_saved))';

  String _filter(LibraryPage page) {
    final filter = _visibility(page);
    return hasProtection || resetPending ? '($_allowed) AND ($filter)' : filter;
  }

  String _visibility(LibraryPage page) {
    if (page.group == LibraryPage.favourites) return _saved;
    if (page.group != null)
      return '''EXISTS(SELECT 1 FROM memberships m LEFT JOIN group_preferences p
      ON p.kind=m.kind AND p.id=m.group_id WHERE m.kind=c.kind AND m.id=c.id AND m.group_id=?
      AND (${page.includeHidden ? 1 : 0} OR COALESCE(p.hidden,0)=0))''';
    return page.includeHidden || !_custom(page.kind) ? '1' : _visible;
  }

  @override
  int? visibleCount(LibraryKind kind, {String? group}) {
    final total = count(kind);
    if (total == null) return null;
    return _storage(() {
      final page = LibraryPage(kind, group: group);
      final grouped = group != null && group != LibraryPage.favourites;
      final source = grouped
          ? groupedSource(
              includeHidden: false,
              restricted: hasProtection || resetPending,
            )
          : _filter(page);
      if (!grouped && source == '1') return total;
      final from = grouped ? source : 'channels c WHERE c.kind=? AND $source';
      return _db.select('SELECT COUNT(*) n FROM $from', [
            kind.name,
            if (grouped) group,
          ]).single['n']
          as int;
    });
  }

  _SessionReader? _sessionReader;
  @override
  late final LibrarySearchIndex search = _SqlSearch(this);

  @override
  List<GroupRow> channelGroups(
    String id, {
    required int offset,
    required int limit,
  }) => _channelGroups(
    this,
    id,
    LibraryPage(LibraryKind.live, offset: offset, limit: limit),
  );

  @override
  int? channelIndex(String id, String group) => _channelIndex(this, id, group);

  @override
  ChannelLabel? liveChannel(String id, LiveLookup lookup, {String? group}) =>
      _liveChannel(this, id, lookup, group);

  @override
  List<ListingRow> listings(LibraryPage page) {
    _check();
    return _storage(() {
      // Start with the saved keys. An empty or sparse favourites shelf
      // must not walk the entire catalogue on every local invalidation.
      final grouped =
          page.group != null && page.group != LibraryPage.favourites;
      final source = grouped
          ? groupedSource(
              includeHidden: page.includeHidden,
              restricted: hasProtection || resetPending,
            )
          : page.group == LibraryPage.favourites
          ? '''favourites f CROSS JOIN channels c ON c.kind=f.kind AND c.id=f.id
             WHERE f.kind=? AND $_allowed'''
          : 'channels c WHERE c.kind=? AND ${_filter(page)}';
      final rows = _db.select(
        grouped
            ? groupedPageSql(source)
            : '''
        WITH slice AS (SELECT c.* FROM $source ORDER BY c.position LIMIT ? OFFSET ?)
        SELECT s.*,m.group_id FROM slice s LEFT JOIN memberships m
        ON s.kind=m.kind AND s.id=m.id ORDER BY s.position,m.position
      ''',
        [
          page.kind.name,
          if (page.group != null && page.group != LibraryPage.favourites)
            page.group,
          page.limit,
          page.offset,
        ],
      );
      final result = <String, Row>{};
      final groups = <String, List<String>>{};
      for (final row in rows) {
        final id = row['id'] as String;
        result[id] = row;
        if (row['group_id'] case final String group)
          (groups[id] ??= []).add(group);
      }
      return List<ListingRow>.unmodifiable(
        result.entries.map((entry) {
          final row = entry.value;
          return ListingRow(
            entry.key,
            row['title'] as String,
            groups: groups[entry.key] ?? const [],
            artwork: _reference(row),
            artworkRejection: _rejection(row),
            summary: row['summary'] as String?,
            rating: row['rating'] as String?,
            year: row['year'] as String?,
            added: row['added'] as String?,
            format: row['format'] as String?,
            guideId: row['guide_id'] as String?,
          );
        }),
      );
    });
  }

  @override
  DateTime? lastSuccess(LibraryKind kind) {
    _check();
    return _storage(() {
      final ms =
          _db.select('SELECT success_ms FROM published WHERE kind=?', [
                kind.name,
              ]).firstOrNull?['success_ms']
              as int?;
      return ms == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    });
  }

  @override
  bool containsListing(LibraryKey key) {
    _check();
    return _storage(
      () => _db.select(
        'SELECT 1 FROM channels c WHERE c.kind=? AND c.id=? AND $_playable',
        [key.kind.name, key.id],
      ).isNotEmpty,
    );
  }

  @override
  Map<String, ChannelVideo> channelVideos(Set<String> ids) {
    _check();
    if (ids.isEmpty) return const {};
    if (ids.length > ChannelPage.maximum) throw DatabaseFailure.invalid;
    return _storage(() {
      final parameters = List.filled(ids.length, '?').join(',');
      final rows = _db.select('''
        SELECT v.* FROM channel_video v JOIN channels c ON c.id=v.id
        WHERE c.kind='live' AND v.id IN ($parameters) AND $_playable
      ''', ids.toList());
      return {
        for (final row in rows)
          row['id'] as String: (
            codec: row['codec'] == null
                ? null
                : ChannelCodec.values.byName(row['codec'] as String),
            width: row['width'] as int?,
            height: row['height'] as int?,
            fps: row['fps'] as double?,
          ),
      };
    });
  }

  @override
  void observeChannel(String id, ChannelVideo video) {
    validateChannelVideo(video);
    if (!containsListing(LibraryKey(LibraryKind.live, id))) return;
    _storage(() {
      _db.execute(_upsertChannelVideo, [
        id,
        video.codec?.name,
        video.width,
        video.height,
        video.fps,
      ]);
      if (_db.updatedRows != 0) _events.add(DatabaseChange.guide);
    });
  }

  @override
  bool isSaved(LibraryKey key) {
    _check();
    return _storage(
      () => _db.select('SELECT 1 FROM favourites WHERE kind=? AND id=?', [
        key.kind.name,
        key.id,
      ]).isNotEmpty,
    );
  }

  @override
  void setFavourite(ChannelId id, {required bool enabled}) =>
      save(LibraryKey(LibraryKind.live, id.value.toString()), enabled: enabled);
  @override
  void save(LibraryKey key, {required bool enabled}) {
    _check();
    _storage(() {
      _db.execute(
        enabled
            ? 'INSERT OR IGNORE INTO favourites(kind,id) VALUES (?,?)'
            : 'DELETE FROM favourites WHERE kind = ? AND id = ?',
        [key.kind.name, key.id],
      );
      if (_db.updatedRows != 0) {
        if (!enabled) progress.recheckAccess();
        _events.add(DatabaseChange.favourites);
      }
    });
  }

  @override
  void reset({bool keepPending = false}) {
    _check();
    if (_sessionReader != null) throw DatabaseFailure.busy;
    _guide?.rollback();
    _pending?.rollback();
    if (_pending != null || _guide != null) throw DatabaseFailure.busy;
    _storage(
      () => _atomic(_db, () {
        for (final table in [
          ..._schemas.keys,
          'published',
          'group_preferences',
          'session_unlocks',
          'protected_groups',
          'pin_state',
          'guide_mapping',
          'guide_offsets',
          'guide_stations',
          'guide_search',
          'guide_entries',
          'guide_sources',
          'movie_extras',
          'episodes',
          'series_cache',
          'watch_progress',
          'import_dates',
        ]) {
          _db.execute('DELETE FROM $table');
        }
        _db.execute('DELETE FROM channel_video');
        _db.execute('DELETE FROM favourites');
        if (keepPending)
          _db.execute(
            'INSERT INTO pin_state(singleton, reset_pending) VALUES(1,1)',
          );
      }),
    );
    progress.invalidate();
    _events.add(DatabaseChange.reset);
  }

  @override
  void close() {
    if (_events.isClosed) return;
    if (_sessionReader != null) throw DatabaseFailure.busy;
    try {
      _guide?.rollback();
      _pending?.rollback();
    } finally {
      progress.invalidate();
      _events.close();
      _storage(() {
        try {
          for (final query in _guideReads.values) {
            query.close();
          }
        } finally {
          _guideReads.clear();
          _db.close();
        }
      });
    }
  }
}
