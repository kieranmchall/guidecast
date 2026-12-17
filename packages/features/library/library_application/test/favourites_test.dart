import 'package:library_application/library_application.dart';
import 'package:library_domain/library_domain.dart';
import 'package:test/test.dart';

class _Memory implements FavouriteRepository {
  final items = <FavouriteId>{};
  var writes = 0;
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  bool saved(FavouriteId item) => items.contains(item);
  @override
  void setSaved(FavouriteId item, {required bool enabled}) {
    writes++;
    enabled ? items.add(item) : items.remove(item);
  }
}

void main() {
  test(
    'duplicate actions do not rewrite data and stale actions recheck access',
    () {
      var allowed = true;
      final store = _Memory();
      final use = ManageFavourites(store, (_) => allowed);
      for (final family in GroupFamily.values) {
        final item = (family: family, id: '7');
        use.setSaved(item, enabled: true);
        use.setSaved(item, enabled: true);
      }
      expect(store.writes, 3);
      expect(store.items, hasLength(3));
      const movie = (family: GroupFamily.movies, id: '7');
      allowed = false;
      expect(use.saved(movie), isNull);
      expect(
        () => use.setSaved(movie, enabled: false),
        throwsA(FavouriteFailure.unavailable),
      );
      allowed = true;
      use.setSaved(movie, enabled: false);
      use.setSaved(movie, enabled: false);
      expect(store.writes, 4);
      expect(store.items, hasLength(2));
    },
  );
}
