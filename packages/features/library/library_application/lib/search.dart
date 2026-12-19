import 'dart:async';

import 'package:library_domain/search.dart';

enum SearchPhase { loading, prompt, empty, noMatches, results, unavailable }

/// A bounded, contiguous part of a single horizontal row. Keep an absolute
/// high-water mark when moving left, without retaining off-screen records.
final class SearchWindow {
  SearchWindow(this.offset, List<SearchHit> matches, this.more, int known)
    : hits = List.unmodifiable(matches),
      count = more && known > offset + matches.length
          ? known
          : offset + matches.length;

  final int offset, count;
  final bool more;
  final List<SearchHit> hits;

  SearchHit? at(int index) {
    final relative = index - offset;
    return relative < 0 ? null : hits.elementAtOrNull(relative);
  }
}

final class SearchView {
  SearchView(
    this.query, {
    this.visible,
    this.failure,
    Map<SearchKind, SearchWindow> rows = const {},
  }) : rows = Map.unmodifiable(rows);
  final SearchQuery query;
  final Map<SearchKind, SearchWindow> rows;
  final bool? visible;
  final SearchFailure? failure;

  SearchPhase get phase {
    if (failure != null) return SearchPhase.unavailable;
    if (visible == null) return SearchPhase.loading;
    if (visible == false) return SearchPhase.empty;
    if (query.text.isEmpty) return SearchPhase.prompt;
    return rows.isEmpty ? SearchPhase.noMatches : SearchPhase.results;
  }
}

/// A new query or library generation retires all pending reads. Scrolling
/// only replaces one row, so it cannot cancel or rewind an adjacent row.
final class SearchLibrary {
  SearchLibrary(this._source);
  final SearchSource _source;
  StreamSubscription<void>? _changes;
  final _work = <SearchKind?, StreamSubscription<SearchPage>>{};
  SearchQuery _query = SearchQuery('');
  SearchView? _current;
  // One keyboard anchor can outlive a pointer-driven page change. Retire
  // it on blur, query replacement or a catalogue/access invalidation.
  ({SearchHit hit, int index})? _focused;

  void focus(SearchQuery query, SearchHit hit, int index, bool active) {
    if (!identical(query, _query)) return;
    if (!active) {
      if (_focused?.hit == hit) _focused = null;
    } else if (_current?.rows[hit.kind]?.at(index) == hit) {
      _focused = (hit: hit, index: index);
    }
  }

  SearchHit? retained(SearchView view, SearchKind kind, int index) {
    final anchor = _focused;
    if (!identical(view.query, _query) ||
        anchor == null ||
        anchor.hit.kind != kind ||
        anchor.index != index)
      return null;
    return anchor.hit;
  }

  bool contains(SearchView view, SearchHit hit) =>
      view.rows[hit.kind]?.hits.contains(hit) == true ||
      identical(view.query, _query) && _focused?.hit == hit;
  void Function(SearchView)? _publish;

  // Enough room on either side to traverse page boundaries during a read.
  static const _window = SearchQuery.limit * 8;
  static const _readLimit = _window * 4;

  void start(void Function(SearchView) publish) {
    _publish = publish;
    _changes = _source.changes.listen((_) => refresh());
    refresh();
  }

  void edit(String text) =>
      _load(SearchQuery(text, size: SearchQuery.limit * 2));

  void refresh() {
    final rows = _current?.rows;
    if (rows == null || rows.isEmpty) {
      _load(
        SearchQuery(_query.text, offsets: _query.offsets, size: _query.size),
      );
      return;
    }
    _load(
      SearchQuery(
        _query.text,
        size: rows.values.any((row) => row.count > SearchQuery.limit)
            ? _window
            : SearchQuery.limit,
        offsets: {
          for (final kind in SearchKind.values) kind: rows[kind]?.offset ?? 0,
        },
      ),
    );
  }

  /// The UI reports the visible interval in absolute result indices.
  /// Re-read a bounded neighbourhood even after a large backward fling.
  void reveal(SearchView view, SearchKind kind, int first, int last) {
    final row = view.rows[kind];
    if (row == null ||
        !identical(_current?.rows[kind], row) ||
        _work.containsKey(kind) ||
        first < 0 ||
        last < first)
      return;
    final nearStart = row.offset > 0 && first < row.offset + SearchQuery.limit;
    final nearEnd =
        row.more && last >= row.offset + row.hits.length - SearchQuery.limit;
    if (!nearStart && !nearEnd) return;
    final visible = last - first + 1;
    final requested = (visible + SearchQuery.limit * 2).clamp(
      _window,
      _readLimit,
    );
    final before = (requested - visible) ~/ 2;
    final offset = first > before ? first - before : 0;
    if (offset == row.offset && requested == row.hits.length) return;
    _read(
      SearchQuery(_query.text, offsets: {kind: offset}, size: requested),
      only: kind,
    );
  }

  bool current(SearchView view) => identical(_current, view);

  bool select(SearchView view, SearchHit hit) {
    final current = _current;
    if (!identical(_query, view.query) ||
        current == null ||
        !contains(current, hit))
      return false;
    try {
      if (_source.allows(hit)) return true;
      _load(SearchQuery(_query.text), retry: false);
    } catch (error) {
      failed(view, error);
    }
    return false;
  }

  void failed(SearchView view, Object error) {
    if (identical(_query, view.query) && _current?.phase == SearchPhase.results)
      _fail(error);
  }

  void _cancel() {
    _focused = null;
    for (final request in _work.values) {
      unawaited(request.cancel());
    }
    _work.clear();
  }

  void _send(SearchView view) {
    if (_focused case final anchor?) {
      final row = view.rows[anchor.hit.kind];
      final replacement = row?.at(anchor.index);
      if (row == null ||
          anchor.index >= row.count ||
          replacement != null && replacement != anchor.hit)
        _focused = null;
    }
    _current = view;
    _publish?.call(view);
  }

  void _fail(Object error) {
    _cancel();
    _send(
      SearchView(
        _query,
        failure: error is SearchFailure ? error : SearchFailure.unknown,
      ),
    );
  }

  void _load(SearchQuery query, {bool retry = true}) {
    if (_publish == null) return;
    _cancel();
    _query = query;
    _send(SearchView(query));
    _read(query, retry: retry);
  }

  void _read(SearchQuery request, {SearchKind? only, bool retry = true}) {
    final generation = _query;
    bool active() =>
        identical(_query, generation) &&
        _publish != null &&
        _current?.failure == null;
    void fail(Object error) {
      if (active()) _fail(error);
    }

    try {
      _work[only] = _source
          .read(request)
          .listen(
            (page) {
              if (!active()) return;
              unawaited(_work.remove(only)?.cancel());
              try {
                if (page.hits.any((hit) => !_source.allows(hit))) {
                  // Never expose a relocked hit, even when the read won the race.
                  if (retry) {
                    _load(SearchQuery(_query.text), retry: false);
                  } else {
                    fail(SearchFailure.stale);
                  }
                  return;
                }
                final rows = <SearchKind, SearchWindow>{
                  if (only != null) ..._current!.rows,
                };
                for (final kind in request.offsets?.keys ?? SearchKind.values) {
                  final matches = page.hits
                      .where((hit) => hit.kind == kind)
                      .toList();
                  final offset = request.offsets?[kind] ?? 0;
                  if (matches.isEmpty) {
                    if (offset > 0) {
                      // A replacement catalogue may be much smaller. Re-read
                      // vanished windows at the start, retaining the other cursors.
                      _load(
                        SearchQuery(
                          _query.text,
                          size: request.size,
                          offsets: {
                            for (final k in SearchKind.values)
                              k: k == kind ? 0 : _query.offsets?[k] ?? 0,
                          },
                        ),
                        retry: retry,
                      );
                      return;
                    }
                    rows.remove(kind);
                  } else {
                    rows[kind] = SearchWindow(
                      offset,
                      matches,
                      page.continued.contains(kind),
                      rows[kind]?.count ?? 0,
                    );
                  }
                }
                _send(SearchView(_query, visible: page.visible, rows: rows));
              } catch (error) {
                fail(error);
              }
            },
            onError: fail,
            cancelOnError: true,
          );
    } catch (error) {
      fail(error);
    }
  }

  Future<void> close() async {
    _current = null;
    _publish = null;
    _cancel();
    await _changes?.cancel();
  }
}
