import 'dart:async';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusNode, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_application/library_application.dart';
import 'package:library_domain/library_domain.dart';
import 'package:library_presentation/library_presentation.dart';

class _Store implements GroupRepository {
  bool failed = true;
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  List<Group> read(int offset, int limit, {required bool includeHidden}) {
    if (failed) throw GroupFailure.unavailable;
    return includeHidden ? [(id: 'x', title: 'Sports' * 50, hidden: true)] : [];
  }

  @override
  int? index(String id, {required bool includeHidden}) => null;
  @override
  void change(String id, GroupAction action) {}
  @override
  void reset() {}
}

class _Many extends _Store {
  final rows = List<Group>.generate(
    75,
    (i) => (id: '$i', title: 'Group $i', hidden: false),
  );
  final offsets = <int>{};
  final updates = StreamController<void>.broadcast();
  @override
  Stream<void> get changes => updates.stream;
  @override
  List<Group> read(int offset, int limit, {required bool includeHidden}) {
    expect(limit, lessThanOrEqualTo(32));
    if (includeHidden) offsets.add(offset);
    return rows
        .where((g) => includeHidden || !g.hidden)
        .skip(offset)
        .take(limit)
        .toList();
  }

  @override
  int? index(String id, {required bool includeHidden}) {
    final at = rows
        .where((g) => includeHidden || !g.hidden)
        .toList()
        .indexWhere((g) => g.id == id);
    return at < 0 ? null : at;
  }

  @override
  void change(String id, GroupAction action) {
    final at = index(id, includeHidden: true)!;
    final row = rows[at];
    if (action == GroupAction.up) {
      rows.insert(at - 1, rows.removeAt(at));
    } else if (action == GroupAction.hide || action == GroupAction.restore) {
      rows[at] = (
        id: row.id,
        title: row.title,
        hidden: action == GroupAction.hide,
      );
    }
  }
}

void main() {
  testWidgets('remote crosses batches, edits one group and returns to it', (
    tester,
  ) async {
    final store = _Many();
    addTearDown(store.updates.close);
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final back = FocusNode();
    addTearDown(back.dispose);
    final use = OrganiseGroups(store);
    await tester.pumpWidget(
      GcApp(
        tv: true,
        home: GcBrowseShell(
          memory: GcBrowseMemory(),
          section: GcSymbol.movies,
          items: const [],
          child: LibraryGroups(
            sidebarTitle: 'Movies',
            groups: use,
            back: back,
            select: (_) {},
            child: const GcStatus(message: 'Saved'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manage groups'));
    await tester.pumpAndSettle();
    expect(find.text('More groups'), findsNothing);
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    for (int i = 1; i < 75; i++) {
      await press(LogicalKeyboardKey.arrowDown);
      expect(use.editingIndex, i);
    }
    expect(store.offsets, containsAll([0, 32, 64]));
    expect(find.text('Group 74').hitTestable(), findsOneWidget);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 480);
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    await tester.pumpAndSettle();
    expect(find.text('Group 74').hitTestable(), findsOneWidget);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select);
    expect(store.rows.last.hidden, isTrue);
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowUp);
    expect(use.editingIndex, 73);
    await press(LogicalKeyboardKey.arrowUp);
    await press(LogicalKeyboardKey.arrowRight);
    final held = await tester.startGesture(
      tester.getCenter(find.text('Hide group')),
    );
    store.rows.removeAt(72);
    store.updates.add(null);
    await tester.pumpAndSettle();
    expect(find.text('Editing Group 73'), findsOneWidget);
    await held.up();
    await tester.pumpAndSettle();
    expect(store.rows[72].hidden, isFalse);
  });

  testWidgets(
    'errors recover and the editor remains available when all groups are hidden',
    (tester) async {
      final store = _Store();
      final back = FocusNode();
      addTearDown(back.dispose);
      await tester.pumpWidget(
        GcApp(
          home: GcBrowseShell(
            memory: GcBrowseMemory(),
            section: GcSymbol.movies,
            items: const [],
            child: LibraryGroups(
              sidebarTitle: 'Movies',
              groups: OrganiseGroups(store),
              back: back,
              select: (_) {},
              child: const GcStatus(message: 'Saved listings'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Saved listings'), findsOneWidget);
      store.failed = false;
      await tester.tap(find.text('Reload groups'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manage groups'));
      await tester.pumpAndSettle();
      expect(find.text('Hidden').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Sports' * 50));
      await tester.pumpAndSettle();
      expect(find.text('Restore group'), findsOneWidget);
    },
  );
}
