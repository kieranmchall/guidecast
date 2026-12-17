import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show FocusNode;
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
    return includeHidden ? [(id: 'x', title: 'Sports', hidden: true)] : [];
  }

  @override
  int? index(String id, {required bool includeHidden}) => null;
  @override
  void change(String id, GroupAction action) {}
  @override
  void reset() {}
}

void main() {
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
      await tester.tap(find.text('Sports · Hidden'));
      await tester.pumpAndSettle();
      expect(find.text('Restore group'), findsOneWidget);
    },
  );
}
