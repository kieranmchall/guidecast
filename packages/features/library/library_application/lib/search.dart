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
    if (_source.allows(hit)) return true;
    refresh();
    return false;
  }

  void _load(SearchQuery query) {
    if (_publish == null) return;
    final generation = _generation = Object();
    _query = query;
    unawaited(_work?.cancel());
    void send(SearchView view) {
      if (generation != _generation) return;
      _current = view;
      _publish?.call(view);
    }

    void fail(Object error) => send(
      SearchView(
        query,
        failure: error is SearchFailure ? error : SearchFailure.unknown,
      ),
    );
    send(SearchView(query));
    try {
      _work = _source
          .read(query)
          .listen(
            (page) {
              if (generation != _generation) return;
              if (page.hits.any((hit) => !_source.allows(hit))) {
                refresh();
                return;
              }
              send(SearchView(query, page: page));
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
