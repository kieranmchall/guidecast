import 'dart:async';

import 'package:library_application/search.dart';
import 'package:library_domain/search.dart';
import 'package:test/test.dart';

final class _Delayed implements SearchSource {
  final updates = StreamController<void>.broadcast(sync: true);
  final requests = <StreamController<SearchPage>>[];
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
    expect(views.every((view) => view.page?.hits.isEmpty ?? true), isTrue);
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

  test(
    'rapid paging, stale actions, refresh and a shrinking last page',
    () async {
      final data = _Delayed();
      final search = SearchLibrary(data);
      final views = <SearchView>[];
      search.start(views.add);
      search.edit('movie');
      const hit = (
        kind: SearchKind.movie,
        id: '1',
        title: 'Movie',
        channel: null,
        start: null,
        slot: null,
      );
      final page = SearchPage(true, hits: [hit], more: true);
      data.requests.last.add(page);
      final first = views.last;
      search.next(first);
      search.next(first);
      search.next(views.last);
      expect(views.last.query.offset, SearchQuery.limit);
      expect(data.requests, hasLength(3));
      data.requests.last.add(page);
      final second = views.last;
      search.next(first);
      expect(views.last, same(second));
      data.updates.add(null);
      expect(views.last.query.offset, SearchQuery.limit);
      data.requests.last.add(page);
      expect(views.last.query.offset, SearchQuery.limit);
      search.next(second);
      expect(views.last.phase, SearchPhase.results);
      data.updates.add(null);
      data.requests.last.add(SearchPage(true));
      final empty = views.last;
      expect(empty.phase, SearchPhase.noMatches);
      expect(empty.previous, isTrue);
      search.previous(empty);
      search.previous(empty);
      expect(views.last.query.offset, 0);
      data.requests.last.add(SearchPage(true, hits: [hit]));
      final last = views.last;
      search.next(last);
      expect(views.last, same(last));
      search.edit('different');
      search.next(first);
      expect(views.last.query.text, 'different');
      expect(views.last.query.offset, 0);
      await search.close();
      await data.updates.close();
    },
  );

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
