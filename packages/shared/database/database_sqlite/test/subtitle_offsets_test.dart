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

  test('upgrade adds timing without disturbing progress, reset and cleanup persist', () {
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
    legacy.execute('DROP TABLE subtitle_offsets');
    legacy.close();

    final upgraded = open();
    expect(upgraded.progress.read(item)?.watched, isTrue);
    expect(upgraded.subtitleOffsets.read(track), Duration.zero);
    const earlier = Duration(milliseconds: -100);
    const later = Duration(milliseconds: 200);
    expect(upgraded.subtitleOffsets.save(track, earlier), isTrue);
    expect(upgraded.subtitleOffsets.save(second, later), isTrue);
    upgraded.close();

    final again = open();
    expect(again.subtitleOffsets.read(track), earlier);
    expect(again.subtitleOffsets.read(second), later);
    expect(again.subtitleOffsets.save(second, Duration.zero), isTrue);
    again.close();
    final reset = open();
    expect(reset.subtitleOffsets.read(track), earlier);
    expect(reset.subtitleOffsets.read(second), Duration.zero);
    reset.reset(keepPending: true);
    reset.close();
    final raw = sqlite3.open(path);
    addTearDown(raw.close);
    expect(raw.select('SELECT * FROM subtitle_offsets'), isEmpty);
  });

  test(
    'incompatible timing table aborts migration without dropping prior data',
    () {
      open().close();
      final old = sqlite3.open(path);
      old.execute('DROP TABLE subtitle_offsets');
      old.execute('CREATE TABLE subtitle_offsets(marker INTEGER)');
      old.execute('INSERT INTO subtitle_offsets VALUES(1)');
      old.close();
      expect(open, throwsA(DatabaseFailure.migration));
      final raw = sqlite3.open(path);
      addTearDown(raw.close);
      expect(
        raw.select('SELECT marker FROM subtitle_offsets').single['marker'],
        1,
      );
    },
  );
}
