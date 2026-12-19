part of '../database_sqlite.dart';

const _saveOffset = '''
  INSERT INTO subtitle_offsets(kind,listing,episode,fingerprint,delay_ms)
  VALUES(?,?,?,?,?)
  ON CONFLICT(kind,listing,episode,fingerprint)
  DO UPDATE SET delay_ms=excluded.delay_ms
''';

void _migrateOffsets(Database db) {
  // Independent additive migration, including already-published databases.
  db.execute('''CREATE TABLE IF NOT EXISTS subtitle_offsets(
    kind TEXT NOT NULL, listing TEXT NOT NULL, episode TEXT NOT NULL,
    fingerprint TEXT NOT NULL CHECK(length(fingerprint)=64 AND fingerprint NOT GLOB '*[^0-9a-f]*'),
    delay_ms INTEGER NOT NULL CHECK(typeof(delay_ms)='integer' AND delay_ms != 0 AND abs(delay_ms)<=${SubtitleOffsets.limit.inMilliseconds}),
    CHECK ((kind='movies' AND episode='') OR (kind='series' AND episode!='')),
    PRIMARY KEY(kind,listing,episode,fingerprint)) WITHOUT ROWID''');
  db.prepare(_saveOffset).close();
  db.execute('''CREATE TABLE IF NOT EXISTS subtitle_choices(
    kind TEXT NOT NULL, listing TEXT NOT NULL, episode TEXT NOT NULL,
    video TEXT NOT NULL CHECK(length(video)=64 AND video NOT GLOB '*[^0-9a-f]*'),
    digest TEXT CHECK(digest IS NULL OR (length(digest)=64 AND digest NOT GLOB '*[^0-9a-f]*')),
    CHECK ((kind='movies' AND episode='') OR (kind='series' AND episode!='')),
    PRIMARY KEY(kind,listing,episode,video)) WITHOUT ROWID''');
  if (!db
      .select('PRAGMA table_info(subtitle_choices)')
      .any((column) => column['name'] == 'archive_nonce')) {
    db.execute(
      '''ALTER TABLE subtitle_choices ADD COLUMN archive_nonce TEXT
      CHECK(archive_nonce IS NULL OR (length(archive_nonce)=64 AND archive_nonce NOT GLOB '*[^0-9a-f]*'))''',
    );
  }
  db.prepare(_saveChoice).close();
  db.execute(
    '''CREATE TABLE IF NOT EXISTS subtitle_archive(
    nonce TEXT NOT NULL PRIMARY KEY CHECK(length(nonce)=64 AND nonce NOT GLOB '*[^0-9a-f]*'),
    proof TEXT NOT NULL CHECK(length(proof)=64 AND proof NOT GLOB '*[^0-9a-f]*'))''',
  );
  db.prepare(_bindChoice).close();
  db.execute('''CREATE TABLE IF NOT EXISTS subtitle_archive_session(
    singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    owner TEXT NOT NULL CHECK(length(owner)=32))''');
  if (!db
      .select('PRAGMA table_info(subtitle_archive_session)')
      .any((column) => column['name'] == 'pending')) {
    // Previous one-row markers always represented an unclean owner.
    db.execute(
      'ALTER TABLE subtitle_archive_session ADD COLUMN pending INTEGER NOT NULL DEFAULT 1 CHECK(pending IN (0,1))',
    );
  }
  db.prepare(_claimArchive).close();
}

SubtitleOffsets _offsetStore(_SqliteStore store) {
  final db = store._db;
  List<String> ids(SubtitleKey key) => [
    ...store._progressIds(key.item),
    key.fingerprint,
  ];
  return SubtitleOffsets(
    read: (key) {
      store._check();
      return _storage(() {
        // Check current membership and the episode in the same snapshot.
        final row = db.select(
          '''
          SELECT COALESCE((SELECT delay_ms FROM subtitle_offsets
            WHERE kind=?1 AND listing=?2 AND episode=?3 AND fingerprint=?4),0) AS delay_ms
          WHERE EXISTS (${_SqliteStore._progressListing})''',
          ids(key),
        ).firstOrNull;
        if (row == null) return null;
        final ms = row['delay_ms'];
        if (ms is! int || ms.abs() > SubtitleOffsets.limit.inMilliseconds)
          throw DatabaseFailure.invalid;
        return Duration(milliseconds: ms);
      });
    },
    save: (key, value) {
      store._check();
      var saved = false;
      _storage(
        () => _atomic(db, () {
          if (!store._progressAllowed(key.item)) return;
          if (value == Duration.zero) {
            db.execute(
              '''DELETE FROM subtitle_offsets
            WHERE kind=? AND listing=? AND episode=? AND fingerprint=?''',
              ids(key),
            );
          } else {
            db.execute(_saveOffset, [...ids(key), value.inMilliseconds]);
          }
          saved = true;
        }),
      );
      return saved;
    },
  );
}

const _saveChoice = '''
  INSERT INTO subtitle_choices(kind,listing,episode,video,digest,archive_nonce)
  VALUES(?,?,?,?,?,?)
  ON CONFLICT(kind,listing,episode,video)
  DO UPDATE SET digest=excluded.digest,archive_nonce=excluded.archive_nonce
''';

const _bindChoice = '''
  INSERT INTO subtitle_archive(nonce,proof) VALUES(?,?)''';

const _claimArchive = '''
  INSERT OR REPLACE INTO subtitle_archive_session(singleton,owner,pending)
  VALUES(1,lower(hex(randomblob(16))),1)''';
typedef _ArchiveEpoch = ({String? owner, bool pending});
final _archiveOwners = Expando<_ArchiveEpoch>();
final _archiveFaults = Expando<DatabaseFailure>();

_ArchiveEpoch _archiveOwner(Database db) {
  final rows = db.select(
    'SELECT owner,pending FROM subtitle_archive_session LIMIT 2',
  );
  if (rows.isEmpty) return (owner: null, pending: false);
  return (
    owner: rows.single['owner'] as String,
    pending: rows.single['pending'] == 1,
  );
}

/// Arm a library-local marker before allowing reuse. If revocation and file
/// cleanup both fail, even process exit cannot remove that marker. The next
/// session retires old bindings and takes ownership in a single transaction.
/// A failed recovery leaves the marker intact and only blocks archive access.
///
/// Only a clean shutdown may call finish. Concurrent sessions take over
/// conservatively. An older handle cannot publish bindings or remove a newer
/// marker. No subtitle data, provider details or paths enter the marker.
({bool recovered, void Function() finish})? beginSubtitleArchiveSession(
  LocalDatabase library, {
  required bool hasArchive,
}) {
  if (library is! _SqliteStore) return null;
  library._check();
  final db = library._db;
  return _storage(() {
    final previous = _archiveOwner(db);
    final pending = previous.pending;
    final linked = db
        .select('SELECT 1 FROM subtitle_archive LIMIT 1')
        .isNotEmpty;
    if (!hasArchive && !pending && !linked) {
      // Even an empty host must not regain authority when a newer owner closes.
      _archiveOwners[library] = previous;
      return null;
    }
    late _ArchiveEpoch owner;
    late bool recovered;
    try {
      _storage(
        () => _atomic(db, () {
          recovered = _archiveOwner(db).pending;
          if (recovered) db.execute('DELETE FROM subtitle_archive');
          db.execute(_claimArchive);
          owner = _archiveOwner(db);
        }),
      );
    } on DatabaseFailure catch (failure) {
      // Never use an unarmed, previously clean library containing links.
      // With a durable marker or no links we can keep normal playback alive.
      if (!db.autocommit || (!pending && linked)) rethrow;
      _archiveFaults[library] = failure;
      return null;
    }
    _archiveOwners[library] = owner;
    void finish() {
      library._check();
      _storage(
        () => db.execute(
          'UPDATE subtitle_archive_session SET pending=0 WHERE owner=?',
          [owner.owner],
        ),
      );
    }

    return (recovered: recovered, finish: finish);
  });
}

void _checkArchiveOwner(_SqliteStore store) {
  if (_archiveFaults[store] case final failure?) throw failure;
  final current = _archiveOwner(store._db);
  final observed = _archiveOwners[store];
  if (observed == null ? current.pending : observed != current) {
    throw DatabaseFailure.busy;
  }
}

/// The callback acts only on the host's bounded, preloaded snapshot. Keep
/// ownership stable until it returns, never across a private storage flush.
void clearOwnedSubtitleArchive(LocalDatabase library, void Function() clear) {
  if (library is! _SqliteStore) return clear();
  library._check();
  _storage(
    () => _atomic(library._db, () {
      _checkArchiveOwner(library);
      clear();
    }),
  );
}

SubtitleChoices _choiceStore(_SqliteStore store) {
  final db = store._db;
  List<String> ids(SubtitleKey key) => [
    ...store._progressIds(key.item),
    key.fingerprint,
  ];
  SubtitleBinding? binding(Row? row) {
    if (row == null || row['nonce'] == null) return null;
    _checkArchiveOwner(store);
    return (nonce: row['nonce'] as String, proof: row['proof'] as String);
  }

  return SubtitleChoices(
    revokeArchive: () {
      store._check();
      _storage(
        () => _atomic(db, () {
          _checkArchiveOwner(store);
          db.execute('DELETE FROM subtitle_archive');
        }),
      );
    },
    archiveSample: () {
      if (_archiveFaults[store] case final failure?) throw failure;
      if (store.resetPending) return null;
      return _storage(
        () => binding(
          db
              .select('SELECT nonce,proof FROM subtitle_archive LIMIT 1')
              .firstOrNull,
        ),
      );
    },
    read: (key) {
      store._check();
      return _storage(() {
        // Distinguish a missing row from the NULL that records explicit Off.
        final row = db.select(
          '''
          SELECT video,digest,nonce,proof FROM (SELECT 1)
          LEFT JOIN subtitle_choices
          ON kind=?1 AND listing=?2 AND episode=?3 AND video=?4
          LEFT JOIN subtitle_archive ON nonce=archive_nonce
          WHERE EXISTS (${_SqliteStore._progressListing})''',
          ids(key),
        ).firstOrNull;
        if (row == null) return null;
        if (row['video'] == null) return const SubtitleChoice.none();
        return switch (row['digest']) {
          null => const SubtitleChoice.off(),
          String digest => SubtitleChoice.file(digest, binding: binding(row)),
          _ => throw DatabaseFailure.invalid,
        };
      });
    },
    save: (key, value) {
      store._check();
      var saved = false;
      _storage(
        () => _atomic(db, () {
          if (!store._progressAllowed(key.item)) return;
          _checkArchiveOwner(store);
          db.execute('''DELETE FROM subtitle_archive WHERE nonce=(
            SELECT archive_nonce FROM subtitle_choices
            WHERE kind=? AND listing=? AND episode=? AND video=?)''', ids(key));
          if (value.binding case final link?) {
            db.execute(_bindChoice, [link.nonce, link.proof]);
            db.execute(
              '''DELETE FROM subtitle_archive WHERE rowid NOT IN
              (SELECT rowid FROM subtitle_archive ORDER BY rowid DESC LIMIT ?)''',
              [SubtitleChoices.archiveLimit],
            );
          }
          if (value.selected) {
            db.execute(_saveChoice, [
              ...ids(key),
              value.digest,
              value.binding?.nonce,
            ]);
          } else {
            db.execute('''DELETE FROM subtitle_choices
            WHERE kind=? AND listing=? AND episode=? AND video=?''', ids(key));
          }
          saved = true;
        }),
      );
      return saved;
    },
  );
}
