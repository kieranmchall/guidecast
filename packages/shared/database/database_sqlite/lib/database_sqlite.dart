import 'dart:async';
import 'dart:isolate';

import 'package:database_core/database_core.dart';
import 'package:sqlite3/sqlite3.dart';

part 'src/load.dart';

/// The host supplies one file in application-private storage.
LocalDatabase openLocalDatabase(String path) {
  if (path.trim().isEmpty || path == ':memory:' || path.contains('\u0000')) {
    throw DatabaseFailure.invalid;
  }
  return _connect(path, writer: false);
}

_SqliteStore _connect(String path, {required bool writer, bool guide = false}) {
  final db = _storage(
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
      // Readers keep browsing the last publication during a large write.
      db.execute('PRAGMA journal_mode = WAL');
    }
    for (final entry in _schemas.entries) {
      db.execute(
        'CREATE TEMP TABLE incoming_${entry.key} (${entry.value.columns}, UNIQUE(${entry.value.key}))',
      );
    }
    return _SqliteStore(db, path);
  } catch (_) {
    db.close();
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
    columns: 'id TEXT NOT NULL, title TEXT NOT NULL, artwork TEXT, summary TEXT, rating TEXT, year TEXT, added TEXT, format TEXT, guide_id TEXT, numeric_id INTEGER',
    key: 'id',
    placeholders: '?,?,?,?,?,?,?,?,?,?',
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

void _atomic(Database db, void Function() change) {
  db.execute('BEGIN IMMEDIATE');
  try {
    change();
    db.execute('COMMIT');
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

void _migrate(Database db) {
  _atomic(db, () {
    final version = db.userVersion;
    if (version > 5 || version < 0) throw DatabaseFailure.migration;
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
    db.select(
      '''SELECT c.kind,c.id,c.title,c.artwork,c.position,m.group_id,g.title,f.kind,f.id,p.total,p.success_ms
      FROM channels c,memberships m,provider_groups g,favourites f,published p LIMIT 0''',
    );
  });
}

T _storage<T>(T Function() operation) {
  try {
    return operation();
  } on DatabaseFailure {
    rethrow;
  } catch (_) {
    throw DatabaseFailure.storage;
  }
}

final class _SqliteStore implements LocalDatabase {
  _SqliteStore(this._db, this._path);
  final String _path;
  final Database _db;
  final _events = StreamController<DatabaseChange>.broadcast();
  SectionLoad? _pending;
  BatchLoad<GuideEntry>? _guide;
  @override
  BatchLoad<GuideEntry> beginGuideLoad(GuideSource source) {
    _check();
    if (_guide != null) throw DatabaseFailure.busy;
    return _guide = _BackgroundLoad<GuideEntry>(_path, source, (published) {
      _guide = null;
      if (published && !_events.isClosed) _events.add(DatabaseChange.guide);
    });
  }

  @override
  String? guideIdFor(String liveId) {
    _check();
    return _storage(
      () =>
          _db
                  .select(
                    '''
      SELECT guide_id FROM channels c WHERE c.kind='live' AND c.id=? AND c.guide_id IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM channels x WHERE x.kind='live' AND x.guide_id=c.guide_id AND x.id<>c.id)
    ''',
                    [liveId],
                  )
                  .firstOrNull?['guide_id']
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

    _storage(() {
      _db.execute(
        'CREATE TEMP TABLE IF NOT EXISTS staging_stations(channel TEXT PRIMARY KEY,occurrences INTEGER)',
      );
      _db.execute(
        'CREATE TEMP TABLE IF NOT EXISTS staging_entries(channel TEXT,start INTEGER,stop INTEGER,title TEXT)',
      );
      clear();
    });
    final tx = GuideLoad(
      (batch) => _storage(() {
        final station = _db.prepare(
          'INSERT INTO staging_stations VALUES(?,1) ON CONFLICT(channel) DO UPDATE SET occurrences=occurrences+1',
        );
        final interval = _db.prepare(
          'INSERT INTO staging_entries VALUES(?,?,?,?)',
        );
        try {
          for (final entry in batch) {
            switch (entry) {
              case GuideStation():
                station.execute([entry.channel]);
              case GuideInterval():
                interval.execute([
                  entry.channel,
                  entry.start.microsecondsSinceEpoch,
                  entry.end.microsecondsSinceEpoch,
                  entry.title,
                ]);
            }
          }
        } finally {
          interval.close();
          station.close();
        }
      }),
      (time) {
        _storage(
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
            _db.execute('INSERT OR REPLACE INTO guide_sources VALUES(?,?)', [
              key,
              time.microsecondsSinceEpoch,
            ]);
            clear();
          }),
        );
        _guide = null;
        _events.add(DatabaseChange.guide);
      },
      () {
        _guide = null;
        _storage(clear);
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
    return _storage(() {
      final row = _db.select(
        'SELECT updated FROM guide_sources WHERE source=?',
        [source.name],
      ).firstOrNull;
      return row == null ? null : _instant(row['updated']);
    });
  }

  @override
  List<GuideInterval> programmes(GuideWindow window) {
    _check();
    return _storage(
      () => List.unmodifiable(
        _db
            .select(
              '''
      SELECT p.start,p.stop,p.title FROM guide_entries p
      JOIN guide_stations s ON s.source=p.source AND s.channel=p.channel
      WHERE p.source=? AND p.channel=? AND s.occurrences=1
      AND p.start<? AND p.stop>? ORDER BY p.start,p.rowid LIMIT ?
    ''',
              [
                window.source.name,
                window.channel,
                window.end.microsecondsSinceEpoch,
                window.start.microsecondsSinceEpoch,
                window.limit,
              ],
            )
            .map(
              (row) => GuideInterval(
                window.channel,
                _instant(row['start']),
                _instant(row['stop']),
                row['title'] as String,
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
        WHERE c.kind='live' AND c.numeric_id > ? $filter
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
    return _pending = _BackgroundLoad<LibraryRow>(_path, kind, (published) {
      _pending = null;
      if (published && !_events.isClosed) _events.add(DatabaseChange.catalogue);
    });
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
                row.artwork,
                row.summary,
                row.rating,
                row.year,
                row.added,
                row.format,
                row.guideId,
                row.numericId,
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
        // Temporarily move positions out of the incoming range so swaps
        // never collide. Upserts retain the identities of returning rows.
        for (final entry in _schemas.entries) {
          final table = entry.key;
          final key = entry.value.key;
          final join = key
              .split(',')
              .map((column) => 'src.$column=$table.$column')
              .join(' AND ');
          final update = switch (table) {
            'channels' => ', title=excluded.title,artwork=excluded.artwork,summary=excluded.summary,rating=excluded.rating,year=excluded.year,added=excluded.added,format=excluded.format,guide_id=excluded.guide_id,numeric_id=excluded.numeric_id',
            'provider_groups' => ', title=excluded.title',
            _ => '',
          };
          _db.execute(
            'DELETE FROM $table WHERE kind=? AND NOT EXISTS (SELECT 1 FROM incoming_$table src WHERE $join)',
            [kind.name],
          );
          _db.execute('UPDATE $table SET position=-position WHERE kind=?', [
            kind.name,
          ]);
          _db.execute(
            '''INSERT INTO $table SELECT ?,rowid,* FROM incoming_$table WHERE true
              ON CONFLICT(kind,$key) DO UPDATE SET position=excluded.position$update''',
            [kind.name],
          );
        }
        _db.execute(
          'INSERT OR REPLACE INTO published(kind,total,success_ms) SELECT ?,COUNT(*),? FROM incoming_channels',
          [kind.name, success?.millisecondsSinceEpoch],
        );
        _clearStage();
      }),
    );
    _pending = null;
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

  @override
  List<GroupRow> groups(LibraryPage page) {
    _check();
    return _storage(
      () => List<GroupRow>.unmodifiable(
        _db
            .select(
              'SELECT id,title FROM provider_groups WHERE kind=? AND position>? ORDER BY position LIMIT ?',
              [page.kind.name, page.offset, page.limit],
            )
            .map(
              (row) => GroupRow(row['id'] as String, row['title'] as String),
            ),
      ),
    );
  }

  @override
  List<ListingRow> listings(LibraryPage page) {
    _check();
    return _storage(() {
      final group = page.group;
      final slice = group == null
          ? 'SELECT * FROM channels WHERE kind=? AND position>? ORDER BY position LIMIT ?'
          : 'SELECT c.* FROM channels c JOIN memberships g ON c.kind=g.kind AND c.id=g.id '
                'WHERE c.kind=? AND g.group_id=? ORDER BY c.position LIMIT ? OFFSET ?';
      final rows = _db.select(
        '''
        WITH slice AS ($slice)
        SELECT s.*,m.group_id FROM slice s LEFT JOIN memberships m
        ON s.kind=m.kind AND s.id=m.id ORDER BY s.position,m.position
      ''',
        group == null
            ? [page.kind.name, page.offset, page.limit]
            : [page.kind.name, group, page.limit, page.offset],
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
            artwork: row['artwork'] as String?,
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
      () => _db.select('SELECT 1 FROM channels WHERE kind=? AND id=?', [
        key.kind.name,
        key.id,
      ]).isNotEmpty,
    );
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
      if (_db.updatedRows != 0) _events.add(DatabaseChange.favourites);
    });
  }

  @override
  void reset() {
    _check();
    _guide?.rollback();
    _pending?.rollback();
    if (_pending != null || _guide != null) throw DatabaseFailure.busy;
    _storage(
      () => _atomic(_db, () {
        for (final table in [
          ..._schemas.keys,
          'published',
          'guide_stations',
          'guide_entries',
          'guide_sources',
        ]) {
          _db.execute('DELETE FROM $table');
        }
        _db.execute('DELETE FROM favourites');
      }),
    );
    _events.add(DatabaseChange.reset);
  }

  @override
  void close() {
    if (_events.isClosed) return;
    try {
      _guide?.rollback();
      _pending?.rollback();
    } finally {
      _events.close();
      _storage(_db.close);
    }
  }
}
