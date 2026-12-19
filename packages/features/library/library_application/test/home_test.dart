import 'package:library_application/home.dart';
import 'package:library_domain/home.dart';
import 'package:library_domain/library_domain.dart';
import 'package:test/test.dart';

final class _Library implements HomeRepository {
  bool failing = false;
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  List<HomeCard> read(HomeShelf shelf, int limit, {int offset = 0}) {
    expect(limit, lessThanOrEqualTo(97));
    if (failing && shelf == HomeShelf.unfinished)
      throw const HomeFailure(HomeShelf.unfinished, HistoryCause.storage);
    if (failing && shelf == HomeShelf.movies)
      throw StateError('synthetic-marker');
    if (shelf == HomeShelf.series || offset != 0) return const [];
    return List.generate(
      ObserveHome.limit,
      (index) => (
        item: (family: GroupFamily.movies, id: '$index'),
        title: 'Title $index',
        rating: null,
        format: null,
        position: null,
        episode: null,
        episodeTitle: null,
      ),
    );
  }
}

final class _Paged implements HomeRepository {
  final reads = <(HomeShelf, int, int)>[];
  int size = 79;
  HomeShelf? failing;
  @override
  Stream<void> get changes => const Stream.empty();

  @override
  List<HomeCard> read(HomeShelf shelf, int limit, {int offset = 0}) {
    reads.add((shelf, offset, limit));
    if (failing == shelf)
      throw const HomeFailure(HomeShelf.movies, HistoryCause.busy);
    return List.generate((size - offset).clamp(0, limit), (index) {
      final id = '${offset + index}';
      return (
        item: (family: GroupFamily.movies, id: id),
        title: 'Title $id',
        rating: null,
        format: null,
        position: null,
        episode: null,
        episodeTitle: null,
      );
    });
  }
}

void main() {
  test('returning to a distant favourite restores only its neighbourhood', () {
    final source = _Paged()..size = 10000;
    final feed = ObserveHome(source, (_) => true);
    final page = feed.restoreChannel(7000);
    expect(page.rows[HomeShelf.channels]!.at(7000)?.item.id, '7000');
    expect(source.reads, hasLength(HomeShelf.values.length));
    expect(source.reads.every((read) => read.$3 <= 97), isTrue);
    expect(page.rows[HomeShelf.movies]!.offset, 0);
    source.size = 3;
    final updated = feed.restoreChannel(7000);
    expect(updated.rows[HomeShelf.channels]!.at(7000), isNull);
    expect(updated.rows[HomeShelf.channels]!.at(0)?.item.id, '0');
  });

  test('each shelf scrolls both ways with a bounded independent window', () {
    final source = _Paged();
    final feed = ObserveHome(source, (_) => true);
    var page = feed.read();
    expect(source.reads, hasLength(HomeShelf.values.length));
    for (final shelf in HomeShelf.values) {
      final before = page;
      source.reads.clear();
      for (final index in [
        ...List.generate(source.size, (i) => i),
        0,
        41,
        78,
        33,
        0,
      ]) {
        page = feed.reveal(page, shelf, index, index);
        final row = page.rows[shelf]!;
        expect(row.at(index)?.item.id, '$index');
        expect(row.cards.length, lessThanOrEqualTo(24));
        if (index == source.size - 1) {
          expect(row.more, isFalse);
          expect(row.count, source.size);
        }
      }
      expect(page.rows[shelf]!.count, source.size);
      expect(source.reads.map((r) => r.$1).toSet(), {shelf});
      expect(source.reads.every((r) => r.$3 <= 25), isTrue);
      for (final other in HomeShelf.values.where((s) => s != shelf)) {
        expect(page.rows[other], same(before.rows[other]));
      }
    }
  });

  test('a full refresh revalidates the trailing edge of a wide viewport', () {
    final source = _Paged()..size = 80;
    var allowed = true;
    final feed = ObserveHome(source, (_) => allowed);
    const movies = HomeShelf.movies;
    var page = feed.read();
    for (final (first, last) in [(0, 5), (0, 20), (10, 30)]) {
      page = feed.reveal(page, movies, first, last);
    }
    final edge = page.rows[movies]!.at(30)!;
    expect(page.rows[movies]!.offset, 4);
    expect(page.rows[movies]!.cards, hasLength(33));
    page = feed.read(page);
    expect(page.rows[movies]!.at(30), edge);
    expect(source.reads.every((read) => read.$3 <= 97), isTrue);
    allowed = false;
    expect(feed.read(page).rows, isEmpty);
  });

  test('a tail invalidation and a failed shelf do not retain stale cards', () {
    final source = _Paged();
    final feed = ObserveHome(source, (_) => true);
    var page = feed.read();
    const movies = HomeShelf.movies;
    for (var i = 0; i < source.size; i++) {
      page = feed.reveal(page, movies, i, i);
    }
    expect(page.rows[movies]!.offset, greaterThan(0));
    source.size = 2;
    page = feed.read(page);
    expect(page.rows[movies]!.offset, 0);
    expect(page.rows[movies]!.count, 2);
    expect(page.rows[movies]!.at(78), isNull);
    source.size = 42;
    page = feed.read(page);
    source.failing = movies;
    page = feed.reveal(page, movies, 1, 4);
    expect(page.rows[movies], isNull);
    expect(page.failures.single.cause, HistoryCause.busy);
    page = feed.reveal(page, HomeShelf.series, 1, 4);
    expect(page.rows[movies], isNull);
    expect(page.failures.single.shelf, movies);
    source.failing = null;
    expect(feed.read(page).failures, isEmpty);
  });

  test('combines bounded observations and drops denied or failing shelves', () {
    final source = _Library();
    var allowed = true;
    final feed = ObserveHome(source, (card) => allowed && card.item.id != '0');
    final first = feed.read();
    expect(
      first.shelves.keys,
      HomeShelf.values.where((s) => s != HomeShelf.series),
    );
    expect(first.shelves[HomeShelf.movies]!.length, ObserveHome.limit - 1);
    expect(first.shelves.clear, throwsUnsupportedError);
    expect(first.shelves[HomeShelf.movies]!.clear, throwsUnsupportedError);
    source.failing = true;
    final page = feed.read();
    expect(page.shelves.keys, [
      HomeShelf.channels,
      HomeShelf.newMovies,
      HomeShelf.newSeries,
    ]);
    expect(page.failures.map((f) => f.code), ['HM105', 'HM300']);
    expect(page.toString(), isNot(contains('synthetic-marker')));
    allowed = false;
    expect(feed.read().shelves, isEmpty);
  });
}
