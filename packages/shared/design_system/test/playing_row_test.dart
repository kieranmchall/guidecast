import 'dart:convert';

import 'package:design_system/design_system.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final tv in [false, true]) {
    testWidgets('play marker preserves logo, label and keyboard stop, tv=$tv', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1024, 768);
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final grid = FocusNode();
      addTearDown(grid.dispose);
      final start = DateTime(2027);
      final end = start.add(const Duration(hours: 1));
      final logo = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAIAAADZF8uwAAAAE0lEQVR4nGNwSNlGEDGMKhqMigCP9MKhxsKx3gAAAABJRU5ErkJggg==',
      );
      void unexpected() => fail('Marker must not activate the guide');

      Future<void> show(bool playing) async {
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Guide',
              body: GcTimeline(
                start: start,
                end: end,
                now: start,
                focusNode: grid,
                description: 'Regional channel',
                activate: unexpected,
                earlier: unexpected,
                later: unexpected,
                up: null,
                down: null,
                rows: [
                  GcTimeRow(
                    label: 'Regional channel',
                    quality: 'HD',
                    logo: logo,
                    playing: playing,
                    cells: [
                      GcTimeCell(
                        from: start,
                        until: end,
                        title: 'News',
                        selected: true,
                        choose: unexpected,
                        unscheduled: false,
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

      await show(false);
      grid.requestFocus();
      await tester.pumpAndSettle();
      final name = find.text('Regional channel');
      final artwork = find.byType(Image);
      final marker = find.byIcon(Icons.play_circle);
      final before = tester.getRect(name.last);
      final slot = tester.getRect(artwork);
      final quality = tester.getRect(find.text('HD'));
      final stops = grid.traversalDescendants.length;
      expect(marker, findsNothing);
      await show(true);
      await tester.runAsync(() async {
        final image = tester.widget<Image>(artwork);
        await precacheImage(image.image, tester.element(artwork));
      });
      await tester.pumpAndSettle();
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
      expect(tester.getRect(name.last), before);
      expect(tester.getRect(artwork), slot);
      expect(tester.getRect(find.text('HD')), quality);
      expect(tester.getRect(marker).bottom, lessThanOrEqualTo(quality.top));
      expect(tester.getRect(marker).right, lessThan(before.left));
      expect(tester.widget<Icon>(marker).semanticLabel, 'Now playing');
      await tester.tapAt(tester.getCenter(marker));
      await tester.pumpAndSettle();
      expect(grid.hasPrimaryFocus, isTrue);
      expect(grid.traversalDescendants.length, stops);
      await show(false);
      expect(marker, findsNothing);
    });
  }
}
