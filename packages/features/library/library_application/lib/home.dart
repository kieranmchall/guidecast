import 'package:library_domain/home.dart';
import 'package:library_domain/library_domain.dart';

typedef HomePage = ({
  Map<HomeShelf, List<HomeCard>> shelves,
  List<HomeFailure> failures,
});

/// Refresh each section independently. Never carry an old, possibly locked
/// card across an invalidation, even when another shelf cannot be read.
final class ObserveHome {
  ObserveHome(this._repository, this._allowed);
  final HomeRepository _repository;
  final bool Function(HomeCard) _allowed;
  static const limit = 6;

  Stream<void> get changes => _repository.changes;
  HomePage read() {
    final shelves = <HomeShelf, List<HomeCard>>{};
    final failures = <HomeFailure>[];
    for (final shelf in HomeShelf.values) {
      try {
        final cards = _repository
            .read(shelf, limit)
            .take(limit)
            .where(_allowed);
        final visible = List<HomeCard>.unmodifiable(cards);
        if (visible.isNotEmpty) shelves[shelf] = visible;
      } on HomeFailure catch (failure) {
        failures.add(failure);
      } catch (_) {
        failures.add(HomeFailure(shelf, HistoryCause.unknown));
      }
    }
    return (
      shelves: Map.unmodifiable(shelves),
      failures: List.unmodifiable(failures),
    );
  }
}
