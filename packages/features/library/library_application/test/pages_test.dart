import 'package:library_application/library_application.dart';
import 'package:library_domain/library_domain.dart';
import 'package:test/test.dart';

class _Groups implements GroupRepository {
  final rows = List.generate(
    17,
    (i) => (id: '$i', title: 'Group $i', hidden: false),
  );
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  List<Group> read(int offset, int limit, {required bool includeHidden}) {
    expect(limit, lessThanOrEqualTo(7));
    return rows.skip(offset).take(limit).toList();
  }

  @override
  int? index(String id, {required bool includeHidden}) {
    final at = rows.indexWhere((g) => g.id == id);
    return at < 0 ? null : at;
  }

  @override
  void change(String id, GroupAction action) {
    final i = index(id, includeHidden: true)!;
    rows.insert(i + 1, rows.removeAt(i));
  }

  @override
  void reset() {}
}

void main() {
  test('single-row scrolling preserves the selected group and bounds', () {
    final store = _Groups();
    final use = OrganiseGroups(store)..select('2');
    expect(use.read().selected, '2');
    for (var i = 1; i <= 11; i++) {
      use.slide(true);
      expect(use.read().rows.first.id, '$i');
    }
    use.slide(true);
    expect(use.read().rows.last.id, '16');
    expect(use.read().more, isFalse);
    for (var i = 0; i < 15; i++) {
      use.slide(false);
    }
    expect(use.read().rows.first.id, '0');
    expect(use.read().selected, '2');
  });

  test('collapse several pages to the final visible neighbour', () {
    final store = _Groups();
    final use = OrganiseGroups(store)
      ..page(true)
      ..page(true)
      ..select('16');
    expect(use.read().selected, '16');
    store.rows.removeRange(4, 17);
    final view = use.read();
    expect(view.selected, '3');
    expect(view.previous, isFalse);
  });
  test(
    'follow an edit over the page boundary and recover from a vanished group',
    () {
      final groups = _Groups();
      final use = OrganiseGroups(groups);
      expect(use.read().more, isTrue);
      use.select('1');
      expect(use.read().selected, '1');
      groups.rows.removeAt(1);
      expect(use.read().selected, '2');
      use.manage();
      final id = use.read().rows.last.id;
      use.select(id);
      use.edit(id, GroupAction.down);
      final moved = use.read();
      expect(moved.editing?.id, id);
      expect(moved.rows.first.id, id);
      expect(moved.previous, isTrue);
      use.page(false);
      expect(use.read().editing, isNull);
      use.manage();
      expect(use.read().selected, '2');
    },
  );
}
