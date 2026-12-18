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
  db.prepare(_saveChoice).close();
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
  INSERT INTO subtitle_choices(kind,listing,episode,video,digest)
  VALUES(?,?,?,?,?)
  ON CONFLICT(kind,listing,episode,video)
  DO UPDATE SET digest=excluded.digest
''';

SubtitleChoices _choiceStore(_SqliteStore store) {
  final db = store._db;
  List<String> ids(SubtitleKey key) => [
    ...store._progressIds(key.item),
    key.fingerprint,
  ];
  return SubtitleChoices(
    read: (key) {
      store._check();
      return _storage(() {
        // Distinguish a missing row from the NULL that records explicit Off.
        final row = db.select(
          '''
          SELECT video,digest FROM (SELECT 1)
          LEFT JOIN subtitle_choices
          ON kind=?1 AND listing=?2 AND episode=?3 AND video=?4
          WHERE EXISTS (${_SqliteStore._progressListing})''',
          ids(key),
        ).firstOrNull;
        if (row == null) return null;
        if (row['video'] == null) return const SubtitleChoice.none();
        return switch (row['digest']) {
          null => const SubtitleChoice.off(),
          String digest => SubtitleChoice.file(digest),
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
          if (value.selected) {
            db.execute(_saveChoice, [...ids(key), value.digest]);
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
