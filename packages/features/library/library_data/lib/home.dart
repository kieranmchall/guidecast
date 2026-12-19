import 'package:database_core/database_core.dart';
import 'package:library_domain/home.dart';
import 'package:library_domain/library_domain.dart';

/// The same committed catalogue and access filters as the library browser.
/// No provider, artwork resolver or playback session is required.
final class LocalHome implements HomeRepository {
  LocalHome(this._database, {this.supported});
  final bool Function(UnfinishedRow)? supported;
  final LocalDatabase _database;

  @override
  Stream<void> get changes => _database.changes
      .where((event) => event != DatabaseChange.guide)
      .map<void>((_) {});

  @override
  List<HomeCard> read(HomeShelf shelf, int limit, {int offset = 0}) {
    try {
      if (shelf == HomeShelf.unfinished) {
        return List.unmodifiable(
          _database
              .unfinishedTitles(limit, offset: offset, supported: supported)
              .map(
                (row) => (
                  item: (
                    family: GroupFamily.values.byName(row.listing.kind.name),
                    id: row.listing.id,
                  ),
                  title: row.title,
                  rating: row.rating,
                  format: row.format,
                  episode: row.episodeId,
                  episodeTitle: row.episodeTitle,
                  position: row.position,
                ),
              ),
        );
      }
      final kind = switch (shelf) {
        HomeShelf.channels => LibraryKind.live,
        HomeShelf.movies || HomeShelf.newMovies => LibraryKind.movies,
        HomeShelf.series || HomeShelf.newSeries => LibraryKind.series,
        HomeShelf.unfinished => throw DatabaseFailure.invalid,
      };
      final recent =
          shelf == HomeShelf.newMovies || shelf == HomeShelf.newSeries;
      final rows = recent
          ? _database.recentTitles(kind, limit, offset: offset)
          : _database.listings(
              LibraryPage(
                kind,
                group: LibraryPage.favourites,
                limit: limit,
                offset: offset,
              ),
            );
      return List.unmodifiable(
        rows.map(
          (row) => (
            item: (family: GroupFamily.values.byName(kind.name), id: row.id),
            title: row.title,
            rating: row.rating,
            format: null,
            episode: null,
            episodeTitle: null,
            position: null,
          ),
        ),
      );
    } catch (error) {
      throw HomeFailure(shelf, switch (error) {
        DatabaseFailure.invalid => HistoryCause.invalid,
        DatabaseFailure.busy => HistoryCause.busy,
        DatabaseFailure.closed => HistoryCause.closed,
        DatabaseFailure.finished => HistoryCause.finished,
        DatabaseFailure.storage => HistoryCause.storage,
        DatabaseFailure.migration => HistoryCause.migration,
        _ => HistoryCause.unknown,
      });
    }
  }
}
