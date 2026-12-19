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
    expect(id, isNot('@favourites'));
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
  test(
    'remounting the editor keeps its cursor independent of the selected filter',
    () {
      final use = OrganiseGroups(_Groups())
        ..select('9')
        ..setManaging(true);
      expect(use.read().editing?.id, '9');
      use
        ..select('13')
        ..setManaging(true)
        ..setManaging(false);
      expect(use.read().editing, isNull);
      expect(use.read().selected, '9');
      use.setManaging(true);
      expect(use.read().editing?.id, '13');
      use
        ..setManaging(false)
        ..select('6')
        ..setManaging(true);
      expect(use.read().editing?.id, '6');
    },
  );
  test(
    'the editor skips the virtual favourites filter and restores it on exit',
    () {
      final groups = _Groups();
      final use = OrganiseGroups(groups, favouritesGroup: '@favourites')
        ..select('15');
      expect(use.read().selected, '15');
      use.select('@favourites');
      expect(use.read().selected, '@favourites');
      use.setManaging(true);
      use.select('@favourites');
      expect(use.read().editing?.id, '0');
      use.setManaging(false);
      expect(use.read().selected, '@favourites');
      groups.rows.clear();
      use.setManaging(true);
      use.select('@favourites');
      expect(use.read().editing, isNull);
    },
  );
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
      use.setManaging(true);
      final id = use.read().rows.last.id;
      use.select(id);
      use.edit(id, GroupAction.down);
      final moved = use.read();
      expect(moved.editing?.id, id);
      expect(moved.rows.first.id, id);
      expect(moved.previous, isTrue);
      use.page(false);
      expect(use.read().editing, isNull);
      use.setManaging(false);
      expect(use.read().selected, '2');
    },
  );
}
