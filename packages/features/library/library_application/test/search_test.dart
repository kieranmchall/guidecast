import 'dart:async';

import 'package:library_application/search.dart';
import 'package:library_domain/search.dart';
import 'package:test/test.dart';

final class _Delayed implements SearchSource {
  final updates = StreamController<void>.broadcast(sync: true);
  final requests = <StreamController<SearchPage>>[];
  final queries = <SearchQuery>[];
  bool visible = true;
  Object? failure;
  @override
  Stream<void> get changes => updates.stream;
  @override
  bool allows(SearchHit hit) {
    if (failure case final error?) throw error;
    return visible;
  }

  @override
  Stream<SearchPage> read(SearchQuery query) {
    final request = StreamController<SearchPage>(sync: true);
    requests.add(request);
    queries.add(query);
    return request.stream;
  }
}

void main() {
  test('relock discards a search page already in flight', () async {
    final source = _Delayed();
    final search = SearchLibrary(source);
    final views = <SearchView>[];
    addTearDown(source.updates.close);
    addTearDown(search.close);
    search.start(views.add);
    search.edit('station');
    final pending = source.requests.last;
    const private = (
      kind: SearchKind.channel,
      id: '1',
      title: 'Private station',
      channel: null,
      start: null,
      slot: null,
    );
    source.visible = false;
    source.updates.add(null);
    pending.add(SearchPage(true, hits: [private]));
    source.requests.last.add(SearchPage(true));
    expect(views.last.phase, SearchPhase.noMatches);
    expect(views.every((view) => view.rows.isEmpty), isTrue);
  });

  test('validate once, stop on storage failure, bound a stale re-read and ignore old effects', () async {
    const hit = (
      kind: SearchKind.movie,
      id: '1',
      title: 'Movie',
      channel: null,
      start: null,
      slot: null,
    );
    final page = SearchPage(true, hits: [hit]);
    final source = _Delayed();
    final views = <SearchView>[];
    final search = SearchLibrary(source);
    addTearDown(source.updates.close);
    addTearDown(search.close);
    search.start(views.add);
    search.edit('Movie');
    source.failure = SearchFailure.busy;
    source.requests.last.add(page);
    expect(views.last.failure, SearchFailure.busy);
    expect(source.requests, hasLength(2));
    expect(source.requests.last.hasListener, isFalse);
    source.failure = null;
    source.visible = false;
    search.refresh();
    source.requests.last.add(page);
    expect(views.last.phase, SearchPhase.loading);
    source.requests.last.add(page);
    expect(source.requests, hasLength(4));
    expect(views.last.failure, SearchFailure.stale);
    source.visible = true;
    search.refresh();
    source.requests.last.add(page);
    final view = views.last;
    source.failure = SearchFailure.closed;
    expect(search.select(view, hit), isFalse);
    expect(views.last.failure, SearchFailure.closed);
    source.failure = null;
    search.refresh();
    source.requests.last.add(page);
    search.failed(view, StateError('obsolete'));
    expect(views.last.phase, SearchPhase.results);
    expect(search.select(views.last, hit), isTrue);
  });

  test('independent windows stay bounded, discard late work and recover from shrinkage', () async {
    final source = _Delayed();
    final search = SearchLibrary(source);
    final views = <SearchView>[];
    addTearDown(source.updates.close);
    addTearDown(search.close);
    const movie = SearchKind.movie, series = SearchKind.series;
    SearchPage respond(int i, {int count = 500}) {
      final query = source.queries[i];
      final offsets = query.offsets ?? {movie: 0, series: 0};
      final page = SearchPage(
        true,
        hits: [
          for (final entry in offsets.entries)
            for (
              var n = entry.value;
              n < entry.value + query.size && n < count;
              n++
            )
              (
                kind: entry.key,
                id: '$n',
                title: 'Item $n',
                channel: null,
                start: null,
                slot: null,
              ),
        ],
        continued: [
          for (final entry in offsets.entries)
            if (entry.value + query.size < count) entry.key,
        ],
      );
      source.requests[i].add(page);
      return page;
    }

    search.start(views.add);
    search.edit('item');
    respond(1);
    final first = views.last;
    final movieEnd = first.rows[movie]!.count - 1;
    search.reveal(first, movie, movieEnd - 4, movieEnd);
    search.reveal(first, movie, movieEnd - 4, movieEnd);
    search.reveal(first, series, movieEnd - 4, movieEnd);
    expect(source.requests, hasLength(4));
    expect(source.queries[2].offsets!.keys, [movie]);
    expect(source.queries[3].offsets!.keys, [series]);
    respond(3);
    final shows = views.last.rows[series]!;
    respond(2);
    expect(views.last.rows[series], same(shows));
    expect(search.select(first, first.rows[series]!.at(0)!), isTrue);
    for (var j = 0; j < 5; j++) {
      final row = views.last.rows[movie]!;
      search.reveal(views.last, movie, row.count - 5, row.count - 1);
      final next = source.requests.length - 1;
      respond(next);
      final updated = views.last.rows[movie]!;
      expect(updated.hits.length, lessThanOrEqualTo(48));
      expect(updated.at(row.count - 1), row.hits.last);
      expect(updated.at(row.count)!.id, '${row.count}');
      expect(views.last.rows[series], same(shows));
    }
    final later = views.last;
    expect(later.rows[movie]!.offset, greaterThan(0));
    search.reveal(later, movie, 0, 5);
    respond(source.requests.length - 1);
    expect(views.last.rows[movie]!.at(0)!.id, '0');
    expect(views.last.rows[movie]!.count, later.rows[movie]!.count);
    search.reveal(views.last, movie, 80, 84);
    respond(source.requests.length - 1);
    expect(views.last.rows[movie]!.at(81)!.id, '81');
    source.updates.add(null);
    expect(views.last.phase, SearchPhase.loading);
    respond(source.requests.length - 1, count: 2);
    expect(source.queries.last.offsets![movie], 0);
    respond(source.requests.length - 1, count: 2);
    expect(views.last.rows[movie]!.count, 2);
    expect(search.select(later, later.rows[movie]!.hits.first), isFalse);
    search.edit('item');
    respond(source.requests.length - 1);
    search.reveal(views.last, movie, movieEnd - 4, movieEnd);
    final pending = source.requests.last;
    search.edit('different');
    expect(pending.hasListener, isFalse);
    pending.addError(SearchFailure.busy);
    expect(views.last.phase, SearchPhase.loading);
    expect(views.last.query.text, 'different');
  });

  test(
    'late search, erased query and access changes cannot reopen an old hit',
    () async {
      final data = _Delayed();
      final search = SearchLibrary(data);
      final views = <SearchView>[];
      search.start(views.add);
      expect(views.last.phase, SearchPhase.loading);
      data.requests.last.add(SearchPage(true));
      expect(views.last.phase, SearchPhase.prompt);
      search.edit('ab');
      final first = data.requests.last;
      search.edit('ABC');
      expect(first.hasListener, isFalse);
      first.addError(StateError('late'));
      expect(views.last.phase, SearchPhase.loading);
      const hit = (
        kind: SearchKind.movie,
        id: '1',
        title: 'Abc',
        channel: null,
        start: null,
        slot: null,
      );
      data.requests.last.add(SearchPage(true, hits: [hit]));
      final prior = views.last;
      expect(prior.phase, SearchPhase.results);
      expect(search.select(prior, hit), isTrue);
      data.visible = false;
      data.updates.add(null);
      expect(views.last.phase, SearchPhase.loading);
      expect(search.select(prior, hit), isFalse);
      data.requests.last.add(SearchPage(false));
      expect(views.last.phase, SearchPhase.empty);
      search.edit('');
      data.requests.last.addError(Exception('untrusted fixture'));
      expect(views.last.failure, SearchFailure.unknown);
      search.refresh();
      data.requests.last.add(SearchPage(true));
      expect(views.last.phase, SearchPhase.prompt);
      await search.close();
      expect(data.requests.last.hasListener, isFalse);
      expect(data.updates.hasListener, isFalse);
      await data.updates.close();
    },
  );
}
