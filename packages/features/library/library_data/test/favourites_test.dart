import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:library_data/library_data.dart';
import 'package:library_domain/library_domain.dart';
import 'package:test/test.dart';

void main() {
  test(
    'late actions fail closed on relock and a saved key remains dormant',
    () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      final repo = StoredFavourites(db);
      const item = (family: GroupFamily.movies, id: '7');
      const kind = LibraryKind.movies;
      db.beginSection(kind)
        ..stage([
          GroupRow('g', 'Travel'),
          ListingRow('7', 'Shared', groups: ['g']),
        ])
        ..commit();
      final observed = repo.changes.first;
      repo.setSaved(item, enabled: true);
      await observed;
      expect(repo.saved(item), isTrue);
      db.setProtected(LibraryKey(kind, 'g'), enabled: true);
      expect(repo.saved(item), isNull);
      expect(
        () => repo.setSaved(item, enabled: false),
        throwsA(FavouriteFailure.unavailable),
      );
      db.unlockGroup(LibraryKey(kind, 'g'));
      expect(repo.saved(item), isTrue);
      db.beginSection(kind)
        ..stage([ListingRow('8', 'Other')])
        ..commit();
      expect(repo.saved(item), isNull);
      expect(db.isSaved(LibraryKey(kind, '7')), isTrue);
    },
  );
}
