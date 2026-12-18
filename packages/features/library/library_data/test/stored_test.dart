import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:library_data/library_data.dart';
import 'package:library_domain/library_domain.dart';
import 'package:test/test.dart';

void main() {
  test('history codes preserve failure stage without identifiers', () {
    final db = MemoryDatabase();
    final history = StoredHistory(db);
    const ViewingId item = (listing: '1', episode: null);
    Matcher code(String expected) => throwsA(
      isA<HistoryFailure>().having((error) => error.code, 'code', expected),
    );
    expect(() => history.mark(item, DateTime.utc(2026)), code('W207'));
    expect(() => history.read((listing: '', episode: null)), code('W101'));
    db.close();
    expect(() => history.read(item), code('W103'));
    expect(() => history.mark(item, null), code('W303'));
    expect(() => history.begin(item, restart: false), code('W403'));
    expect(() => history.begin(item, restart: true), code('W503'));
    expect({
      for (final op in HistoryOperation.values)
        for (final cause in HistoryCause.values) HistoryFailure(op, cause).code,
    }, hasLength(HistoryOperation.values.length * HistoryCause.values.length));
  });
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
