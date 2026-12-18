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

  for (final table in [
    'subtitle_offsets',
    'subtitle_choices',
    'subtitle_archive',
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
