import 'dart:convert';

import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final tv in [false, true]) {
    testWidgets(
      'group edges scroll independently of programme focus (tv=$tv)',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final edges = <String>[];
        final node = FocusNode();
        addTearDown(node.dispose);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcBrowsePage(
              destinations: [
                GcNavigationItem(
                  label: 'Live TV',
                  symbol: GcSymbol.live,
                  compact: true,
                  selected: true,
                  onPressed: () {},
                ),
              ],
              body: GcBrowsePanes(
                before: () => edges.add('before'),
                after: () => edges.add('after'),
                groups: [
                  GcButton(
                    label: 'Station group',
                    focusNode: node,
                    autofocus: true,
                    onPressed: () => edges.add('select'),
                  ),
                ],
                content: const GcStatus(message: 'Guide'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(find.text('Station group')),
            scrollDelta: const Offset(0, 20),
          ),
        );
        await tester.pumpAndSettle();
        expect(edges, ['before', 'after', 'after']);
        expect(node.hasFocus, isTrue);
      },
    );
    testWidgets('time proportions, wheel, select and focus (tv=$tv)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final node = FocusNode();
      addTearDown(node.dispose);
      final events = <String>[];
      final start = DateTime(2026);
      DateTime at(int m) => start.add(Duration(minutes: m));
      GcTimeCell cell(int from, int until, String label) => GcTimeCell(
        from: at(from),
        until: at(until),
        title: label,
        selected: from == 0,
        unscheduled: false,
        choose: () => events.add(label),
      );
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: GcPage(
            title: 'Guide',
            body: GcTimeline(
              start: start,
              end: at(120),
              now: at(14),
              focusNode: node,
              earlier: () => events.add('earlier'),
              later: () => events.add('later'),
              up: null,
              down: () => events.add('down'),
              activate: () => events.add('watch'),
              description: 'Station, First',
              rows: [
                GcTimeRow(
                  label: 'Station',
                  cells: [
                    cell(0, 30, 'First'),
                    cell(30, 90, 'Second'),
                    cell(90, 120, 'Last'),
                  ],
                ),
                GcTimeRow(
                  label: 'Logo',
                  logo: base64Decode(
                    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
                  ),
                  cells: [cell(30, 120, 'Feed')],
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      double left(String label) => tester.getTopLeft(find.text(label)).dx;
      expect(
        left('Last') - left('Second'),
        closeTo(2 * (left('Second') - left('First')), 0.01),
      );
      expect(find.byType(Image), findsOneWidget);
      await tester.runAsync(() async {
        final image = tester.widget<Image>(find.byType(Image));
        await precacheImage(image.image, tester.element(find.byType(Image)));
      });
      await tester.pumpAndSettle();
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
      // The preview and the one row without artwork both have a fallback.
      expect(find.text('Preview unavailable'), findsOneWidget);
      expect(find.byIcon(Icons.live_tv), findsNWidgets(2));
      await tester.tap(find.text('Second'));
      await tester.pumpAndSettle();
      expect(node.hasFocus, isTrue);
      for (final delta in [const Offset(0, 10), const Offset(-10, 0)]) {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(find.text('Second')),
            scrollDelta: delta,
          ),
        );
        await tester.pump();
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      expect(events, ['Second', 'down', 'earlier', 'later']);
      await tester.sendKeyEvent(
        tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
      );
      expect(events.last, 'watch');
      tester.view.physicalSize = const Size(360, 640);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(node.hasFocus, isTrue);
    });
  }
}
