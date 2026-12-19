import 'package:library_domain/home.dart';
import 'package:library_domain/library_domain.dart';

/// Keep only one neighbourhood per shelf. [count] preserves the scroll
/// extent when going back without retaining every previously visited card.
final class HomeWindow {
  HomeWindow._(this.offset, this.cards, this.more, int known)
    : count = more && known > offset + cards.length
          ? known
          : offset + cards.length;
  final int offset, count;
  final List<HomeCard> cards;
  final bool more;
  bool get complete => offset == 0 && !more;

  HomeCard? at(int index) =>
      index < offset ? null : cards.elementAtOrNull(index - offset);
}

final class HomePage {
  HomePage._(Map<HomeShelf, HomeWindow> windows, List<HomeFailure> failures)
    : rows = Map.unmodifiable(windows),
      failures = List.unmodifiable(failures);
  final Map<HomeShelf, HomeWindow> rows;
  final List<HomeFailure> failures;

  late final Map<HomeShelf, List<HomeCard>> shelves = Map.unmodifiable({
    for (final entry in rows.entries) entry.key: entry.value.cards,
  });
}

/// Refresh each section independently. Never carry an old, possibly locked
/// card across an invalidation, even when another shelf cannot be read.
final class ObserveHome {
  ObserveHome(this._repository, this._allowed);
  final HomeRepository _repository;
  final bool Function(HomeCard) _allowed;
  static const limit = 6;
  static const _window = limit * 4;
  static const _maximum = _window * 4;

  Stream<void> get changes => _repository.changes;

  HomePage read([HomePage? previous]) => _load(previous);

  /// Restore a distant channel without loading every card before it.
  HomePage restoreChannel(int channelIndex) =>
      _load(null, channelIndex: channelIndex);

  /// A viewport update only reads the affected shelf. Keep several cards on
  /// either side so held keys can cross the next boundary without a stop.
  HomePage reveal(HomePage page, HomeShelf shelf, int first, int last) {
    final row = page.rows[shelf];
    if (row == null || first < 0 || last < first || last >= row.count) {
      return page;
    }
    final nearStart = row.offset > 0 && first < row.offset + limit;
    final nearEnd = row.more && last >= row.offset + row.cards.length - limit;
    if (!nearStart && !nearEnd) return page;
    final visible = last - first + 1;
    final capacity = (visible + limit * 2).clamp(_window, _maximum);
    final before = (capacity - visible) ~/ 2;
    final offset = first > before ? first - before : 0;
    if (offset == row.offset && row.cards.length == capacity) return page;
    return _load(page, only: shelf, offset: offset, size: capacity);
  }

  HomePage _load(
    HomePage? previous, {
    HomeShelf? only,
    int? channelIndex,
    int offset = 0,
    int size = limit,
  }) {
    final windows = <HomeShelf, HomeWindow>{};
    final failures = <HomeFailure>[];
    if (only != null && previous != null) {
      failures.addAll(previous.failures.where((f) => f.shelf != only));
    }
    for (final shelf in HomeShelf.values) {
      final old = previous?.rows[shelf];
      if (only != null && shelf != only) {
        if (old != null) windows[shelf] = old;
        continue;
      }
      try {
        var start = only == null ? old?.offset ?? 0 : offset;
        // A full read also validates activation. Keep the entire previously
        // loaded range so wide displays can open their trailing visible card.
        var length = only == null && old != null && old.count > limit
            ? old.cards.length.clamp(_window, _maximum)
            : size;
        if (shelf == HomeShelf.channels && channelIndex != null) {
          start = channelIndex > limit ? channelIndex - limit : 0;
          length = _window;
        }
        // The repository applies visibility, locks and format support before
        // the offset. The host rechecks the same canAccessListing rule and
        // can also deny the whole session during pause, reset or relock.
        // Never use this last safety check as a separate paging filter.
        List<HomeCard> fetch() =>
            _repository.read(shelf, length + 1, offset: start);
        var batch = fetch();
        if (batch.isEmpty && start != 0) {
          // A refresh, relock or removal can invalidate the entire tail.
          start = 0;
          batch = fetch();
        }
        final cards = List<HomeCard>.unmodifiable(
          batch.take(length).where(_allowed),
        );
        if (cards.isNotEmpty) {
          windows[shelf] = HomeWindow._(
            start,
            cards,
            batch.length > length,
            only == null ? 0 : old?.count ?? 0,
          );
        }
      } on HomeFailure catch (failure) {
        failures.add(failure);
      } catch (_) {
        failures.add(HomeFailure(shelf, HistoryCause.unknown));
      }
    }
    return HomePage._(windows, failures);
  }
}
