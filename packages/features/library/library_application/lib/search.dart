import 'dart:async';

import 'package:library_domain/search.dart';

enum SearchPhase { loading, prompt, empty, noMatches, results, unavailable }

final class SearchView {
  SearchView(this.query, {this.page, this.failure});
  final SearchQuery query;
  final SearchPage? page;
  final SearchFailure? failure;

  SearchPhase get phase {
    if (failure != null) return SearchPhase.unavailable;
    final data = page;
    if (data == null) return SearchPhase.loading;
    if (!data.visible) return SearchPhase.empty;
    if (query.text.isEmpty) return SearchPhase.prompt;
    return data.hits.isEmpty ? SearchPhase.noMatches : SearchPhase.results;
  }

  bool get previous => query.offset > 0;
}

/// Each edit and catalogue or access change invalidates the previous window
/// before awaiting any asynchronous cancellation or replacement query.
final class SearchLibrary {
  SearchLibrary(this._source);
  final SearchSource _source;
  StreamSubscription<void>? _changes;
  StreamSubscription<SearchPage>? _work;
  SearchQuery _query = SearchQuery('');
  Object? _generation;
  SearchView? _current;
  void Function(SearchView)? _publish;

  void start(void Function(SearchView) publish) {
    _publish = publish;
    _changes = _source.changes.listen((_) => refresh());
    refresh();
  }

  void edit(String text) => _load(SearchQuery(text));
  void refresh() => _load(_query);

  // A repeated input from the old window cannot page a replacement query,
  // including while a refreshed catalogue is still being read.
  void next(SearchView view) {
    if (!current(view) || view.page?.more != true) return;
    _load(SearchQuery(_query.text, offset: _query.offset + SearchQuery.limit));
  }

  void previous(SearchView view) {
    if (!current(view) || view.page == null || !view.previous) return;
    _load(SearchQuery(_query.text, offset: _query.offset - SearchQuery.limit));
  }

  bool current(SearchView view) => identical(_current, view);
  bool select(SearchView view, SearchHit hit) {
    if (!current(view) || view.page?.hits.contains(hit) != true) return false;
    try {
      if (_source.allows(hit)) return true;
      _load(_query, retry: false);
    } catch (error) {
      failed(view, error);
    }
    return false;
  }

  /// Failure is terminal for this read. An older route or stream cannot
  /// overwrite a newer query, access generation or library.
  void failed(SearchView view, Object error) {
    if (current(view)) _fail(error);
  }

  void _fail(Object error) {
    _generation = null;
    unawaited(_work?.cancel());
    final failure = SearchView(
      _query,
      failure: error is SearchFailure ? error : SearchFailure.unknown,
    );
    _current = failure;
    _publish?.call(failure);
  }

  void _load(SearchQuery query, {bool retry = true}) {
    if (_publish == null) return;
    final generation = _generation = Object();
    _query = query;
    unawaited(_work?.cancel());
    void send(SearchView view) {
      if (generation != _generation) return;
      _current = view;
      _publish?.call(view);
    }

    void fail(Object error) {
      if (generation == _generation) _fail(error);
    }

    send(SearchView(query));
    try {
      _work = _source
          .read(query)
          .listen(
            (page) {
              if (generation != _generation) return;
              try {
                if (page.hits.any((hit) => !_source.allows(hit))) {
                  // A relock can race a completed read. Retry once without
                  // publishing the stale page, then wait for explicit recovery.
                  if (retry) {
                    _load(query, retry: false);
                  } else {
                    fail(SearchFailure.stale);
                  }
                  return;
                }
                send(SearchView(query, page: page));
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
    _generation = null;
    _current = null;
    _publish = null;
    await _changes?.cancel();
    await _work?.cancel();
  }
}
