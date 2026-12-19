import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:library_domain/search.dart';

LibraryKind _section(SearchKind kind) => switch (kind) {
  SearchKind.channel || SearchKind.programme => LibraryKind.live,
  SearchKind.movie => LibraryKind.movies,
  SearchKind.series => LibraryKind.series,
};

final class StoredSearch implements SearchSource {
  StoredSearch(
    this._db, {
    ({LibrarySearchIndex index, Future<void> Function() close})? session,
  }) : _session = session;
  final ({LibrarySearchIndex index, Future<void> Function() close})? _session;
  LibrarySearchIndex get _index => _session?.index ?? _db.search;
  final LocalDatabase _db;
  bool _retired = false;

  /// Seal this session immediately, then wait for its last database read.
  /// Join the optional reader before the owner resets or closes storage.
  /// View subscriptions remain caller-owned and may still be paused.
  Future<void> retire() {
    if (_retired) return _tail;
    _retired = true;
    if (_session case final session?) _tail = _tail.whenComplete(session.close);
    return _tail;
  }

  @override
  Stream<void> get changes => _db.changes
      .where(
        (change) =>
            !_retired &&
            change != DatabaseChange.favourites &&
            change != DatabaseChange.progress,
      )
      .map<void>((_) {});

  @override
  bool allows(SearchHit hit) => resolve(hit) != null;

  /// Validate and resolve in one pass. Missing access and unreadable storage
  /// have different recovery paths, including on a later activation.
  ListingRow? resolve(SearchHit hit) {
    if (_retired) return null;
    try {
      final listing = _index.listing(LibraryKey(_section(hit.kind), hit.id));
      if (listing == null) return null;
      if (hit.kind != SearchKind.programme)
        return listing.title == hit.title ? listing : null;
      final start = hit.start, slot = hit.slot;
      return listing.title == hit.channel &&
              start != null &&
              slot != null &&
              _index.contains(hit.id, hit.title, start, slot)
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
        if (_retired) {
          result.addError(SearchFailure.closed);
          unawaited(result.close());
          return;
        }
        _tail = _tail.then((_) async {
          if (cancelled) return;
          try {
            if (_retired) throw SearchFailure.closed;
            final page = await _page(query);
            if (_retired) throw SearchFailure.closed;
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
    // A paused listener can receive a previously buffered page after reset.
    return result.stream.map((page) {
      if (_retired) throw SearchFailure.closed;
      return page;
    });
  }

  Future<SearchPage> _page(SearchQuery query) async {
    try {
      final window = await _index.read(
        query.text,
        offset: query.offset,
        limit: query.size + 1,
        offsets: query.offsets == null
            ? null
            : {
                for (final entry in query.offsets!.entries)
                  switch (entry.key) {
                    SearchKind.movie => SearchSection.movies,
                    SearchKind.series => SearchSection.series,
                    SearchKind.channel => SearchSection.channels,
                    SearchKind.programme => SearchSection.programmes,
                  }: entry.value,
              },
      );
      final hits = <SearchHit>[];
      final continued = <SearchKind>{};
      for (final kind in SearchKind.values) {
        final rows = kind == SearchKind.programme
            ? window.programmes
            : window.titles[_section(kind)] ?? const <LibraryMatch>[];
        if (rows.length > query.size) continued.add(kind);
        for (final row in rows.take(query.size)) {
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
      return SearchPage(window.visible, hits: hits, continued: continued);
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
