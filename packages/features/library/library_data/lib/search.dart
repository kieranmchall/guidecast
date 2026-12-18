import 'package:database_core/database_core.dart';
import 'package:library_domain/search.dart';

final class StoredSearch implements SearchSource {
  StoredSearch(this._db);
  final LocalDatabase _db;

  @override
  Stream<void> get changes => _db.changes
      .where((change) => change != DatabaseChange.favourites)
      .map<void>((_) {});

  @override
  bool allows(SearchHit hit) {
    try {
      return _db.canAccessListing(
        LibraryKey(switch (hit.kind) {
          SearchKind.channel || SearchKind.programme => LibraryKind.live,
          SearchKind.movie => LibraryKind.movies,
          SearchKind.series => LibraryKind.series,
        }, hit.id),
      );
    } on DatabaseFailure {
      return false;
    }
  }

  @override
  Stream<SearchPage> read(SearchQuery query) async* {
    try {
      // A raw published count includes locked listings. Only the filtered
      // first row can distinguish an accessible library from no visible items.
      final visible = LibraryKind.values.any(
        (kind) => _db
            .listings(LibraryPage(kind, limit: 1, includeHidden: true))
            .isNotEmpty,
      );
      if (!visible || query.text.isEmpty) {
        yield SearchPage(visible);
        return;
      }
      final hits = <SearchHit>[];
      var more = false;
      for (final kind in SearchKind.values) {
        final section = switch (kind) {
          SearchKind.channel || SearchKind.programme => LibraryKind.live,
          SearchKind.movie => LibraryKind.movies,
          SearchKind.series => LibraryKind.series,
        };
        final rows = _db.searchTitles(
          LibraryPage(
            section,
            offset: query.offset,
            limit: SearchQuery.limit + 1,
          ),
          query.text,
          programmes: kind == SearchKind.programme,
        );
        if (rows.length > SearchQuery.limit) more = true;
        for (final row in rows.take(SearchQuery.limit)) {
          hits.add((
            kind: kind,
            id: row.id,
            title: row.title,
            start: row.start,
            channel: row.channel,
          ));
        }
      }
      yield SearchPage(true, hits: hits, more: more);
    } on DatabaseFailure catch (error) {
      throw switch (error) {
        DatabaseFailure.busy => SearchFailure.busy,
        DatabaseFailure.closed => SearchFailure.closed,
        DatabaseFailure.storage => SearchFailure.storage,
        DatabaseFailure.invalid => SearchFailure.invalid,
        DatabaseFailure.migration => SearchFailure.migration,
        DatabaseFailure.finished => SearchFailure.finished,
      };
    }
  }
}
