import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final refresh in ['remove', 'clear', 'remove twice']) {
    testWidgets(
      'refresh under a dialog restores the missing opener, $refresh',
      (tester) async {
        final menu = FocusNode();
        final first = FocusNode();
        final opener = FocusNode();
        final last = FocusNode();
        final visible = ValueNotifier([first, opener, last]);
        addTearDown(() {
          visible.dispose();
          for (final node in [menu, first, opener, last]) {
            node.dispose();
          }
        });
        await tester.pumpWidget(
          GcApp(
            home: Builder(
              builder: (context) => GcPage(
                title: 'View',
                body: GcSectionsList(
                  children: [
                    GcButton(label: 'Menu', focusNode: menu, onPressed: () {}),
                    ValueListenableBuilder<List<FocusNode>>(
                      valueListenable: visible,
                      builder: (context, items, _) => GcShelf(
                        title: 'Sample',
                        fallback: menu,
                        children: [
                          for (final node in items)
                            GcTile(
                              key: ObjectKey(node),
                              label: 'Sample',
                              symbol: GcSymbol.movies,
                              focusNode: node,
                              onPressed: () => GcConfirmation.ask(
                                context,
                                title: 'Open?',
                                message: 'Continue?',
                                cancel: 'Cancel',
                                confirm: 'Open',
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        menu.requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(first.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(opener.hasPrimaryFocus, isTrue);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        final empty = refresh == 'clear';
        visible.value = empty ? [] : [first, last];
        if (refresh == 'remove twice') {
          await tester.pumpAndSettle();
          visible.value = [last];
        }
        await tester.pumpAndSettle();
        expect(find.text('Cancel'), findsOneWidget);
        expect(menu.hasFocus || first.hasFocus || last.hasFocus, isFalse);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Cancel'), findsNothing);
        expect((empty ? menu : last).hasPrimaryFocus, isTrue);
      },
    );
  }

  testWidgets(
    'focus follows keys, moves to a neighbour on removal and leaves an empty shelf',
    (tester) async {
      final nodes = {
        for (final name in ['Menu', 'One', 'Two', 'Three']) name: FocusNode(),
      };
      addTearDown(() {
        for (final node in nodes.values) {
          node.dispose();
        }
      });
      Future<void> render(List<String> ids, {String? selected}) async {
        await tester.pumpWidget(
          GcApp(
            home: GcPage(
              title: 'View',
              body: GcSectionsList(
                children: [
                  GcButton(
                    label: 'Menu',
                    focusNode: nodes['Menu'],
                    onPressed: () {},
                  ),
                  GcShelf(
                    title: 'Sample',
                    fallback: nodes['Menu']!,
                    selectedKey: selected == null ? null : ValueKey(selected),
                    children: [
                      for (final id in ids)
                        GcTile(
                          key: ValueKey(id),
                          label: id,
                          symbol: GcSymbol.series,
                          onPressed: () {},
                          focusNode: nodes[id],
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await render(['One', 'Two', 'Three']);
      nodes['Two']!.requestFocus();
      await tester.pumpAndSettle();
      expect(nodes['Two']!.hasPrimaryFocus, isTrue);
      await render(['Two', 'One', 'Three']);
      expect(nodes['Two']!.hasPrimaryFocus, isTrue);
      await render(['One', 'Three']);
      expect(nodes['One']!.hasPrimaryFocus, isTrue);
      await render(['Three']);
      expect(nodes['Three']!.hasPrimaryFocus, isTrue);
      await render([]);
      expect(nodes['Menu']!.hasPrimaryFocus, isTrue);
      await render(['Two'], selected: 'Two');
      expect(nodes['Menu']!.hasPrimaryFocus, isTrue);
      nodes['Two']!.requestFocus();
      await tester.pumpAndSettle();
      await render(['One', 'Three'], selected: 'Three');
      expect(nodes['Three']!.hasPrimaryFocus, isTrue);
    },
  );

  testWidgets(
    'wheel, trackpad and pointer work beside keyboard focus with a single safe inset',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 440);
      tester.view.padding = const FakeViewPadding(
        left: 70,
        top: 10,
        right: 8,
        bottom: 64,
      );
      addTearDown(tester.view.reset);
      final menu = FocusNode();
      addTearDown(menu.dispose);
      String? chosen;
      await tester.pumpWidget(
        GcApp(
          tv: true,
          home: GcPage(
            title: 'View',
            navigation: GcNavigationBar(
              brand: 'Gallery',
              items: [
                GcNavigationItem(
                  label: 'Home',
                  symbol: GcSymbol.home,
                  selected: true,
                  focusNode: menu,
                  onPressed: () {},
                  autofocus: true,
                ),
              ],
            ),
            body: GcShelf(
              title: 'Shelf',
              fallback: menu,
              children: [
                for (final id in ['First', 'Second', 'Third', 'Fourth', 'Last'])
                  GcTile(
                    key: ValueKey(id),
                    label: id,
                    detail: 'Sample',
                    symbol: GcSymbol.live,
                    onPressed: () => chosen = id,
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byType(SingleChildScrollView)),
        const Rect.fromLTRB(70, 48, 552, 376),
      );
      expect(tester.getTopLeft(find.byType(GcTile).first).dx, 70);
      expect(find.bySemanticsLabel('Home'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('First')), findsOneWidget);
      final first = tester.getTopLeft(find.byType(GcTile).first);
      const hit = Offset(200, 280);
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: hit,
          scrollDelta: Offset(0, 100),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pumpAndSettle();
      final scrolled = tester.getTopLeft(find.byType(GcTile).first);
      expect(scrolled.dy, lessThan(first.dy));
      final pad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
      await pad.panZoomStart(hit);
      await pad.panZoomUpdate(hit, pan: const Offset(0, -180));
      await pad.panZoomEnd();
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byType(GcTile).first).dy,
        lessThan(scrolled.dy),
      );
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: hit,
          scrollDelta: Offset(0, 1600),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getBottomRight(find.byType(GcTile).last).dy, 376);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final position = tester.getCenter(find.text('Last'));
      await mouse.addPointer(location: position);
      await mouse.moveTo(position);
      await tester.pumpAndSettle();
      expect(chosen, isNull);
      await mouse.down(position);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(chosen, 'Last');
      await mouse.removePointer();
    },
  );

  testWidgets(
    'remote Back key and Escape each dismiss the foreground layer once',
    (tester) async {
      var backs = 0;
      await tester.pumpWidget(
        GcApp(
          home: GcBack(
            onBack: () => backs++,
            child: Builder(
              builder: (context) => GcPage(
                title: 'Page',
                body: GcButton(
                  label: 'Open',
                  autofocus: true,
                  onPressed: () => GcConfirmation.ask(
                    context,
                    title: 'Confirm?',
                    message: 'Leave?',
                    cancel: 'Stay',
                    confirm: 'Leave',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('Stay'), findsOneWidget);
      await tester.sendKeyEvent(
        LogicalKeyboardKey.goBack,
        platform: "android",
        physicalKey: PhysicalKeyboardKey.escape,
      );
      await tester.pumpAndSettle();
      expect(find.text('Stay'), findsNothing);
      expect(backs, 0);
      await tester.sendKeyEvent(
        LogicalKeyboardKey.goBack,
        platform: "android",
        physicalKey: PhysicalKeyboardKey.escape,
      );
      await tester.pumpAndSettle();
      expect(backs, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(backs, 2);
    },
  );
}
