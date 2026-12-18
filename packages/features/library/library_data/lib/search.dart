import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:library_domain/search.dart';

LibraryKind _section(SearchKind kind) => switch (kind) {
  SearchKind.channel || SearchKind.programme => LibraryKind.live,
  SearchKind.movie => LibraryKind.movies,
  SearchKind.series => LibraryKind.series,
};

final class StoredSearch implements SearchSource {
  StoredSearch(this._db);
  final LocalDatabase _db;

  @override
  Stream<void> get changes => _db.changes
      .where(
        (change) =>
            change != DatabaseChange.favourites &&
            change != DatabaseChange.progress,
      )
      .map<void>((_) {});

  @override
  bool allows(SearchHit hit) => resolve(hit) != null;

  /// Validate and resolve in one pass. Missing access and unreadable storage
  /// have different recovery paths, including on a later activation.
  ListingRow? resolve(SearchHit hit) {
    try {
      final listing = _db.search.listing(
        LibraryKey(_section(hit.kind), hit.id),
      );
      if (listing == null) return null;
      if (hit.kind != SearchKind.programme)
        return listing.title == hit.title ? listing : null;
      final start = hit.start, slot = hit.slot;
      return listing.title == hit.channel &&
              start != null &&
              slot != null &&
              _db.search.contains(hit.id, hit.title, start, slot)
          ? listing
          : null;
    } on DatabaseFailure catch (error) {
      throw _failure(error);
    }
  }

  // At most one read per session can run. Superseded subscriptions cancel
  // queued reads before launch, even when an old scan is still retiring.
  Future<void> _tail = Future.value();

  @override
  Stream<SearchPage> read(SearchQuery query) {
    var cancelled = false;
    late final StreamController<SearchPage> result;
    result = StreamController(
      onCancel: () {
        cancelled = true;
      },
      onListen: () {
        _tail = _tail.then((_) async {
          if (cancelled) return;
          try {
            final page = await _page(query);
            if (!cancelled) result.add(page);
          } catch (error) {
            if (!cancelled)
              result.addError(
                error is SearchFailure ? error : SearchFailure.unknown,
              );
          } finally {
            unawaited(result.close());
          }
        });
      },
    );
    return result.stream;
  }

  Future<SearchPage> _page(SearchQuery query) async {
    try {
      final window = await _db.search.read(
        query.text,
        offset: query.offset,
        limit: SearchQuery.limit + 1,
      );
      final hits = <SearchHit>[];
      var more = false;
      for (final kind in SearchKind.values) {
        final rows = kind == SearchKind.programme
            ? window.programmes
            : window.titles[_section(kind)] ?? const <LibraryMatch>[];
        if (rows.length > SearchQuery.limit) more = true;
        for (final row in rows.take(SearchQuery.limit)) {
          hits.add((
            kind: kind,
            id: row.id,
            title: row.title,
            start: row.start,
            channel: row.channel,
            slot: row.slot,
          ));
        }
      }
      return SearchPage(window.visible, hits: hits, more: more);
    } on DatabaseFailure catch (error) {
      throw _failure(error);
    }
  }

  SearchFailure _failure(DatabaseFailure error) => switch (error) {
    DatabaseFailure.busy => SearchFailure.busy,
    DatabaseFailure.closed => SearchFailure.closed,
    DatabaseFailure.storage => SearchFailure.storage,
    DatabaseFailure.invalid => SearchFailure.invalid,
    DatabaseFailure.migration => SearchFailure.migration,
    DatabaseFailure.finished => SearchFailure.finished,
  };
}
