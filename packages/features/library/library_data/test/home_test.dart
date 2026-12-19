import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:library_data/home.dart';
import 'package:library_domain/home.dart';
import 'package:library_domain/library_domain.dart';
import 'package:test/test.dart';

final class _Broken implements LocalDatabase {
  _Broken(this.error);
  final Object error;
  @override
  dynamic noSuchMethod(Invocation invocation) => throw error;
}

void main() {
  test(
    'access, favourites, cache and progress share local invalidations',
    () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      final home = LocalHome(db);
      for (final kind in LibraryKind.values) {
        final id = LibraryKey(kind, '1');
        db.beginSection(kind)
          ..stage([
            GroupRow('g', 'Group'),
            ListingRow('1', 'Shared', groups: ['g'], rating: '7.8'),
          ])
          ..commit();
        final changed = home.changes.first;
        db.save(id, enabled: true);
        await changed;
        final shelf = switch (kind) {
          LibraryKind.live => HomeShelf.channels,
          LibraryKind.movies => HomeShelf.movies,
          LibraryKind.series => HomeShelf.series,
        };
        expect(home.read(shelf, 1).single.item.family.name, kind.name);
        final group = LibraryKey(kind, 'g');
        db.changeGroup(group, GroupChange.hide);
        expect(home.read(shelf, 1).single.title, 'Shared');
        db.setProtected(group, enabled: true);
        expect(home.read(shelf, 1), isEmpty);
        db.unlockGroup(group);
        expect(home.read(shelf, 1).single.title, 'Shared');
      }
      final key = ProgressKey.episode('1', 'e');
      db.cacheEpisodes('1', 'Shared', [EpisodeRow('e', 'Pilot')]);
      final changed = home.changes.first;
      const position = Duration(minutes: 2);
      db.progress
          .begin(key)
          .save(WatchProgress.resume(position, DateTime.utc(2026)));
      await changed;
      expect(home.read(HomeShelf.unfinished, 1).single, (
        item: (family: GroupFamily.series, id: '1'),
        title: 'Shared',
        rating: '7.8',
        format: null,
        episode: 'e',
        episodeTitle: 'Pilot',
        position: position,
      ));
      final removed = home.changes.first;
      db.cacheEpisodes('1', 'Shared', []);
      await removed;
      expect(home.read(HomeShelf.unfinished, 1), isEmpty);
      db.relockGroups();
      for (final shelf in HomeShelf.values) {
        expect(home.read(shelf, 1), isEmpty);
      }
    },
  );

  test('operation, cause and fallback codes are stable and redacted', () {
    for (final (shelf, prefix) in [
      (HomeShelf.unfinished, 'HM1'),
      (HomeShelf.channels, 'HM2'),
      (HomeShelf.movies, 'HM3'),
      (HomeShelf.series, 'HM4'),
      (HomeShelf.newMovies, 'HM5'),
      (HomeShelf.newSeries, 'HM6'),
    ]) {
      for (final (error, suffix) in [
        (DatabaseFailure.invalid, '01'),
        (DatabaseFailure.busy, '02'),
        (DatabaseFailure.closed, '03'),
        (DatabaseFailure.finished, '04'),
        (DatabaseFailure.storage, '05'),
        (DatabaseFailure.migration, '06'),
        (StateError('synthetic-marker'), '00'),
      ]) {
        expect(
          () => LocalHome(_Broken(error)).read(shelf, 1),
          throwsA(
            isA<HomeFailure>()
                .having((e) => e.code, 'code', '$prefix$suffix')
                .having(
                  (e) => e.toString(),
                  'redaction',
                  isNot(contains('synthetic-marker')),
                ),
          ),
        );
      }
    }
  });
}
