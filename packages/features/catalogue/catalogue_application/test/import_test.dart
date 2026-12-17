import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:test/test.dart';

class _Repository implements CatalogueRepository {
  final totals = <Shelf, int>{Shelf.movies: 0};
  var fail = true;
  var cancelled = false;
  @override
  void cancel() => cancelled = true;
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  ListingPage read(Shelf shelf, int offset, int limit, {String? group}) {
    final total = totals[shelf];
    return ListingPage(
      shelf,
      offset,
      total,
      Iterable.generate(
        total ?? 0,
        (i) =>
            Listing((shelf: shelf, providerId: (i + 1).toString()), 'Listing'),
      ).skip(offset).take(limit),
    );
  }

  @override
  Stream<int> importSection(Shelf shelf) async* {
    if (cancelled) throw ImportFailure.cancelled;
    yield 3;
    if (fail && shelf == Shelf.live) throw ImportFailure.unreachable;
    totals[shelf] = 13;
    yield 13;
  }
}

void main() {
  test('continue after failure, skip empty snapshot and retry only requested shelf', () async {
    final repo = _Repository();
    final load = ImportCatalogue(repo);
    final progress = await load().toList();
    expect(progress.map((p) => p.shelf).toSet(), {Shelf.live, Shelf.series});
    expect(
      progress.where((p) => p.shelf == Shelf.live).last.failure,
      ImportFailure.unreachable,
    );
    expect(
      progress.where((p) => p.shelf == Shelf.series).map((p) => p.staged),
      [0, 3, 13, 13],
    );
    expect(progress.last.complete, isTrue);
    repo.fail = false;
    expect((await load(retry: Shelf.live).toList()).last.complete, isTrue);
    expect(await load().toList(), isEmpty);
    final first = load.read(Shelf.live);
    expect(first.range, '1–12 of 13');
    final last = load.next(first, forward: true);
    expect(last.range, '13–13 of 13');
    expect(load.next(last, forward: true), same(last));
    expect(load.next(last, forward: false).range, first.range);
  });
  test(
    'cancellation terminates setup without starting another section',
    () async {
      final load = ImportCatalogue(_Repository())..cancel();
      expect(await load().toList(), hasLength(1));
    },
  );
}
