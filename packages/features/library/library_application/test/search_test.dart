import 'dart:async';

import 'package:library_application/search.dart';
import 'package:library_domain/search.dart';
import 'package:test/test.dart';

final class _Delayed implements SearchSource {
  final updates = StreamController<void>.broadcast(sync: true);
  final requests = <StreamController<SearchPage>>[];
  bool visible = true;
  @override
  Stream<void> get changes => updates.stream;
  @override
  bool allows(SearchHit hit) => visible;
  @override
  Stream<SearchPage> read(SearchQuery query) {
    final request = StreamController<SearchPage>(sync: true);
    requests.add(request);
    return request.stream;
  }
}

void main() {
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
