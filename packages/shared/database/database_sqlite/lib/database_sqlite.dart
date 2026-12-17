import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:sqlite3/sqlite3.dart';

/// The host supplies one file in application-private storage.
LocalDatabase openLocalDatabase(String path) {
  if (path.trim().isEmpty || path == ':memory:' || path.contains('\u0000')) {
    throw DatabaseFailure.invalid;
  }
  final db = _storage(() => sqlite3.open(path));
  try {
    db.execute('PRAGMA secure_delete = ON');
    db.execute('PRAGMA temp_store = MEMORY');
    _migrate(db);
    db.execute('CREATE TEMP TABLE incoming ($_columns)');
    return _SqliteStore(db);
  } catch (_) {
    db.close();
    throw DatabaseFailure.migration;
  }
}

const _columns = '''
  id INTEGER PRIMARY KEY CHECK (id > 0),
  group_id INTEGER NOT NULL CHECK (group_id > 0),
  title TEXT NOT NULL
''';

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
    if (version > 2 || version < 0) throw DatabaseFailure.migration;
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
    // Reject a malformed current schema before handing a connection to the host.
    db.select(
      'SELECT c.id, c.group_id, c.title, f.id FROM channels c LEFT JOIN favourites f ON c.id = f.id LIMIT 0',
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
  _SqliteStore(this._db);
  final Database _db;
  final _events = StreamController<DatabaseChange>.broadcast();
  CatalogueTransaction? _pending;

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
      final rows = _db.select(
        '''
        SELECT c.id, c.group_id, c.title, f.id AS favourite
        FROM channels c LEFT JOIN favourites f ON c.id = f.id
        WHERE c.id > ? ${group == null ? '' : 'AND c.group_id = ?'}
        ORDER BY c.id LIMIT ?
      ''',
        [page.after?.value ?? 0, if (group != null) group.value, page.limit],
      );
      return List<ChannelView>.unmodifiable(
        rows.map(
          (row) =>
              (channel: _channel(row), favourite: row['favourite'] != null),
        ),
      );
    });
  }

  @override
  CatalogueTransaction beginCatalogue() {
    _check();
    if (_pending != null) throw DatabaseFailure.busy;
    _storage(() => _db.execute('DELETE FROM incoming'));
    return _pending = CatalogueTransaction(
      stage: _stage,
      publish: _publish,
      discard: () {
        _pending = null;
        _storage(() => _db.execute('DELETE FROM incoming'));
      },
    );
  }

  void _stage(ChannelBatch batch) {
    _storage(() {
      final insert = _db.prepare(
        'INSERT INTO incoming(id, group_id, title) VALUES (?, ?, ?)',
      );
      try {
        for (final row in batch.records) {
          insert.execute([row.id.value, row.group.value, row.title]);
        }
      } on SqliteException catch (error) {
        if (error.extendedResultCode ==
            SqlExtendedError.SQLITE_CONSTRAINT_PRIMARYKEY)
          throw DatabaseFailure.invalid;
        rethrow;
      } finally {
        insert.close();
      }
    });
  }

  void _publish() {
    _storage(
      () => _atomic(_db, () {
        _db.execute('DELETE FROM channels');
        _db.execute(
          'INSERT INTO channels(id, group_id, title) SELECT id, group_id, title FROM incoming',
        );
        _db.execute('DELETE FROM incoming');
      }),
    );
    _pending = null;
    _events.add(DatabaseChange.catalogue);
  }

  @override
  void setFavourite(ChannelId id, {required bool enabled}) {
    _check();
    _storage(() {
      _db.execute(
        enabled
            ? 'INSERT OR IGNORE INTO favourites(id) VALUES (?)'
            : 'DELETE FROM favourites WHERE id = ?',
        [id.value],
      );
      if (_db.updatedRows != 0) _events.add(DatabaseChange.favourites);
    });
  }

  @override
  void reset() {
    _check();
    _pending?.rollback();
    _storage(
      () => _atomic(_db, () {
        _db.execute('DELETE FROM channels');
        _db.execute('DELETE FROM favourites');
      }),
    );
    _events.add(DatabaseChange.reset);
  }

  @override
  void close() {
    if (_events.isClosed) return;
    try {
      _pending?.rollback();
    } finally {
      _events.close();
      _storage(_db.close);
    }
  }
}
