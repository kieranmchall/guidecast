import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:library_data/library_data.dart';
import 'package:library_domain/library_domain.dart';
import 'package:test/test.dart';

void main() {
  test(
    'changes affect only the requested media family and report storage errors',
    () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      for (final kind in LibraryKind.values) {
        db.beginSection(kind)
          ..stage([GroupRow('a', 'News'), GroupRow('b', 'Travel')])
          ..commit();
      }
      final movie = StoredGroups(db, GroupFamily.movies);
      final changed = movie.changes.first;
      movie.change('a', GroupAction.hide);
      await changed;
      expect(movie.index('a', includeHidden: false), isNull);
      expect(movie.read(0, 1, includeHidden: true).single.hidden, isTrue);
      for (final family in [GroupFamily.live, GroupFamily.series]) {
        expect(StoredGroups(db, family).index('a', includeHidden: false), 0);
      }
      movie.change('a', GroupAction.restore);
      movie.change('b', GroupAction.up);
      expect(movie.index('b', includeHidden: false), 0);
      movie.reset();
      expect(movie.index('a', includeHidden: false), 0);
      expect(
        () => movie.change('missing', GroupAction.down),
        throwsA(GroupFailure.unavailable),
      );
    },
  );
}
