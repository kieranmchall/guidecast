import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late String path;
  setUp(() {
    final directory = Directory.systemTemp.createTempSync('guidecast_offsets_');
    addTearDown(() => directory.deleteSync(recursive: true));
    path = '${directory.path}/offsets.sqlite';
  });
  LocalDatabase open() {
    final db = openLocalDatabase(path);
    addTearDown(db.close);
    return db;
  }

  test('upgrade adds preferences and timing without disturbing progress, reset and cleanup persist', () {
    final first = open();
    first.beginSection(LibraryKind.movies)
      ..stage([ListingRow('1', 'Movie')])
      ..commit();
    final item = ProgressKey.movie('1');
    final track = (item: item, fingerprint: '1' * 64);
    final second = (item: item, fingerprint: '2' * 64);
    first.progress.begin(item).save(WatchProgress.watched(DateTime.utc(2027)));
    first.close();
    final legacy = sqlite3.open(path);
    legacy.execute('DROP TABLE subtitle_archive_session');
    legacy.execute('DROP TABLE subtitle_archive');
    legacy.execute('DROP TABLE subtitle_offsets');
    legacy.execute('DROP TABLE subtitle_choices');
    legacy.close();

    final upgraded = open();
    expect(upgraded.progress.read(item)?.watched, isTrue);
    expect(upgraded.subtitleOffsets.read(track), Duration.zero);
    const earlier = Duration(milliseconds: -100);
    const later = Duration(milliseconds: 200);
    expect(upgraded.subtitleOffsets.save(track, earlier), isTrue);
    expect(upgraded.subtitleOffsets.save(second, later), isTrue);
    expect(
      upgraded.subtitleChoices.save(track, SubtitleChoice.file('a' * 64)),
      isTrue,
    );
    expect(
      upgraded.subtitleChoices.save(second, const SubtitleChoice.off()),
      isTrue,
    );
    upgraded.close();
    final records = sqlite3.open(path);
    final rows = records.select(
      'SELECT * FROM subtitle_choices ORDER BY video',
    );
    expect(rows.columnNames, [
      'kind',
      'listing',
      'episode',
      'video',
      'digest',
      'archive_nonce',
    ]);
    expect(rows.map((row) => row.values.toList()), [
      ['movies', '1', '', track.fingerprint, 'a' * 64, null],
      ['movies', '1', '', second.fingerprint, null, null],
    ]);
    // Reopen a previous choice-only schema. Its preferences must not
    // acquire archive access until a new approved download is confirmed.
    records.execute('ALTER TABLE subtitle_choices DROP COLUMN archive_nonce');
    records.execute('DROP TABLE subtitle_archive');
    records.close();

    final again = open();
    expect(again.subtitleOffsets.read(track), earlier);
    expect(again.subtitleOffsets.read(second), later);
    expect(again.subtitleOffsets.save(second, Duration.zero), isTrue);
    expect(again.subtitleChoices.read(track)?.digest, 'a' * 64);
    expect(again.subtitleChoices.read(second)?.selected, isTrue);
    expect(again.subtitleChoices.read(second)?.digest, isNull);
    expect(again.subtitleChoices.read(track)?.binding, isNull);
    final link = (nonce: 'b' * 64, proof: 'c' * 64);
    expect(
      again.subtitleChoices.save(
        track,
        SubtitleChoice.file('a' * 64, binding: link),
      ),
      isTrue,
    );
    again.close();
    final metadata = sqlite3.open(path);
    final archived = metadata.select('SELECT * FROM subtitle_archive');
    expect(archived.columnNames, ['nonce', 'proof']);
    expect(archived.single.values, [link.nonce, link.proof]);
    metadata.close();
    final reset = open();
    expect(reset.subtitleChoices.read(track)?.binding, link);
    expect(reset.subtitleOffsets.read(track), earlier);
    expect(reset.subtitleOffsets.read(second), Duration.zero);
    reset.reset(keepPending: true);
    reset.close();
    final raw = sqlite3.open(path);
    addTearDown(raw.close);
    expect(raw.select('SELECT * FROM subtitle_offsets'), isEmpty);
    expect(raw.select('SELECT * FROM subtitle_choices'), isEmpty);
    expect(raw.select('SELECT * FROM subtitle_archive'), isEmpty);
  });

  group('durable subtitle archive session', () {
    final key = (item: ProgressKey.movie('1'), fingerprint: 'a' * 64);
    final link = (nonce: 'b' * 64, proof: 'c' * 64);
    final choice = SubtitleChoice.file('d' * 64, binding: link);

    LocalDatabase seed() {
      final db = open();
      db.beginSection(LibraryKind.movies)
        ..stage([ListingRow('1', 'Movie')])
        ..commit();
      expect(db.subtitleChoices.save(key, choice), isTrue);
      return db;
    }

    test('ordinary hosts skip writes and a legacy clean binding survives', () {
      final fresh = open();
      expect(beginSubtitleArchiveSession(fresh, hasArchive: false), isNull);
      fresh.close();
      seed().close();
      final old = sqlite3.open(path);
      old.execute('DROP TABLE subtitle_archive_session');
      old.close();
      final db = open();
      final guard = beginSubtitleArchiveSession(db, hasArchive: false)!;
      expect(guard.recovered, isFalse);
      expect(db.subtitleChoices.read(key)?.binding, link);
      guard.finish();
      db.close();
      expect(open().subtitleChoices.archiveSample(), link);
    });

    test(
      'an earlier empty host cannot save Off or revoke after clean takeover',
      () {
        final empty = open();
        expect(beginSubtitleArchiveSession(empty, hasArchive: false), isNull);
        final owner = seed();
        final guard = beginSubtitleArchiveSession(owner, hasArchive: true)!;
        void refused() {
          expect(
            () => empty.subtitleChoices.save(key, const SubtitleChoice.off()),
            throwsA(DatabaseFailure.busy),
          );
          expect(
            empty.subtitleChoices.revokeArchive,
            throwsA(DatabaseFailure.busy),
          );
        }

        refused();
        guard.finish();
        owner.close();
        refused();
        expect(open().subtitleChoices.read(key)?.binding, link);
      },
    );

    test('overlap cannot release or republish under a later owner', () {
      final first = seed();
      final old = beginSubtitleArchiveSession(first, hasArchive: true)!;
      final second = open();
      final next = beginSubtitleArchiveSession(second, hasArchive: true)!;
      expect(next.recovered, isTrue);
      expect(second.subtitleChoices.archiveSample(), isNull);
      expect(second.subtitleChoices.save(key, choice), isTrue);
      old.finish();
      expect(
        first.subtitleChoices.revokeArchive,
        throwsA(DatabaseFailure.busy),
      );
      expect(
        () => clearOwnedSubtitleArchive(first, () => fail('Stale clear')),
        throwsA(DatabaseFailure.busy),
      );
      expect(
        () => first.subtitleChoices.save(key, choice),
        throwsA(DatabaseFailure.busy),
      );
      expect(
        () => first.subtitleChoices.read(key),
        throwsA(DatabaseFailure.busy),
      );
      expect(second.subtitleChoices.read(key)?.binding, link);
      first.close();
      second.close(); // Simulate exit before a clean finish.
      final third = open();
      final retry = beginSubtitleArchiveSession(third, hasArchive: false)!;
      expect(retry.recovered, isTrue);
      expect(third.subtitleChoices.read(key)?.binding, isNull);
      retry.finish();
    });

    test(
      'a failed recovery preserves its marker and blocks only the archive',
      () {
        final db = seed();
        beginSubtitleArchiveSession(db, hasArchive: true);
        db.close();
        final raw = sqlite3.open(path);
        addTearDown(raw.close);
        final marker = raw
            .select('SELECT * FROM subtitle_archive_session')
            .single;
        expect(marker.keys, ['singleton', 'owner', 'pending']);
        expect(marker['pending'], 1);
        expect(marker['owner'], matches(RegExp(r'^[a-f0-9]{32}$')));
        raw.execute("""CREATE TRIGGER refuse_archive_delete BEFORE DELETE ON subtitle_archive
        BEGIN SELECT RAISE(ABORT, 'private-marker'); END""");
        final broken = open();
        expect(beginSubtitleArchiveSession(broken, hasArchive: true), isNull);
        expect(broken.count(LibraryKind.movies), 1);
        expect(broken.subtitleOffsets.read(key), Duration.zero);
        expect(
          broken.subtitleChoices.archiveSample,
          throwsA(DatabaseFailure.storage),
        );
        expect(
          () => broken.subtitleChoices.read(key),
          throwsA(DatabaseFailure.storage),
        );
        expect(
          () => broken.subtitleChoices.save(key, choice),
          throwsA(DatabaseFailure.storage),
        );
        broken.close();
        expect(
          raw
              .select('SELECT owner FROM subtitle_archive_session')
              .single['owner'],
          marker['owner'],
        );
        expect(raw.select('SELECT nonce FROM subtitle_archive'), hasLength(1));
        raw.execute('DROP TRIGGER refuse_archive_delete');
        final retry = open();
        final guard = beginSubtitleArchiveSession(retry, hasArchive: false)!;
        expect(guard.recovered, isTrue);
        expect(retry.subtitleChoices.read(key)?.binding, isNull);
        expect(retry.subtitleChoices.read(key)?.digest, choice.digest);
        guard.finish();
        expect(
          raw
              .select('SELECT pending FROM subtitle_archive_session')
              .single['pending'],
          0,
        );
      },
    );
  });

  for (final table in [
    'subtitle_offsets',
    'subtitle_choices',
    'subtitle_archive',
    'subtitle_archive_session',
  ]) {
    test(
      'incompatible $table aborts migration without dropping prior data',
      () {
        open().close();
        final old = sqlite3.open(path);
        old.execute('DROP TABLE $table');
        old.execute('CREATE TABLE $table(marker INTEGER)');
        old.execute('INSERT INTO $table VALUES(1)');
        old.close();
        expect(open, throwsA(DatabaseFailure.migration));
        final raw = sqlite3.open(path);
        addTearDown(raw.close);
        expect(raw.select('SELECT marker FROM $table').single['marker'], 1);
      },
    );
  }
}
