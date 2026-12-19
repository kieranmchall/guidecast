import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:test/test.dart';

void main() {
  test('large reads stay asynchronous, isolate session grants and reject pending relocks', () async {
    final dir = Directory.systemTemp.createTempSync('guidecast_search_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/library.sqlite';
    final db = openLocalDatabase(path);
    addTearDown(db.close);
    final tx = db.beginSection(LibraryKind.movies);
    tx.stage([GroupRow('a', 'Saved')]);
    for (var start = 0; start < 12000; start += 100) {
      tx.stage([
        for (var id = start; id < start + 100; id++)
          ListingRow('$id', 'Movie $id', groups: ['a']),
      ]);
    }
    tx.commit();
    final group = LibraryKey(LibraryKind.movies, 'a');
    db.setProtected(group, enabled: true);
    db.unlockGroup(group);
    final other = openLocalDatabase(path);
    addTearDown(other.close);
    Future<LibraryMatches> read(LocalDatabase database, String text) =>
        database.search.read(text, offset: 0, limit: 7);
    expect((await read(other, 'movie')).visible, isFalse);
    expect((await read(db, 'movie')).titles[LibraryKind.movies], hasLength(7));
    expect(
      (await read(db, 'movie 11999')).titles[LibraryKind.movies]!.single.id,
      '11999',
    );
    final pending = read(db, 'movie 11999');
    db.relockGroups();
    await expectLater(pending, throwsA(DatabaseFailure.finished));
    expect((await read(db, 'movie')).visible, isFalse);
  });
}
