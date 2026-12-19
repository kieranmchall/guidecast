import 'package:library_application/home.dart';
import 'package:library_domain/home.dart';
import 'package:library_domain/library_domain.dart';
import 'package:test/test.dart';

final class _Library implements HomeRepository {
  bool failing = false;
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  List<HomeCard> read(HomeShelf shelf, int limit) {
    expect(limit, ObserveHome.limit);
    if (failing && shelf == HomeShelf.unfinished)
      throw const HomeFailure(HomeShelf.unfinished, HistoryCause.storage);
    if (failing && shelf == HomeShelf.movies)
      throw StateError('synthetic-marker');
    if (shelf == HomeShelf.series) return const [];
    return List.generate(
      limit,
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

void main() {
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
