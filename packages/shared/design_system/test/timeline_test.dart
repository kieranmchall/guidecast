import 'dart:convert';

import 'package:design_system/design_system.dart';
import 'package:design_system/src/foundations.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'compact guide header hides retry in details and restores grid focus',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(960, 540);
      addTearDown(tester.view.reset);
      final grid = FocusNode();
      addTearDown(grid.dispose);
      final start = DateTime.utc(2027);
      var retries = 0;
      Future<void> render(bool details) async {
        await tester.pumpWidget(
          GcApp(
            tv: true,
            home: GcGuideViewport(
              child: GcTimeline(
                focusNode: grid,
                start: start,
                now: start,
                end: start.add(const Duration(hours: 1)),
                description: 'Current programme',
                notice: 'Guide download timed out. Check connection.',
                retryGuide: () => retries++,
                detailsPanel: details
                    ? const GcStatus(message: 'Details')
                    : null,
                earlier: () {},
                later: () {},
                up: null,
                down: null,
                activate: () => fail('Unexpected tune'),
                rows: [
                  GcTimeRow(
                    label: 'Channel',
                    cells: [
                      GcTimeCell(
                        from: start,
                        until: start.add(const Duration(hours: 1)),
                        title: 'Current programme',
                        selected: true,
                        unscheduled: false,
                        choose: () => fail('Unexpected tune'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        grid.requestFocus();
        await tester.pump();
      }

      await render(true);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(find.text('Retry guide'), findsNothing);
      expect(grid.canRequestFocus, isFalse);
      expect(retries, 0);
      await render(false);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(retries, 1);
      expect(grid.hasPrimaryFocus, isTrue);
    },
  );

  testWidgets('a held preview tap cannot transfer to a replacement tune', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    final start = DateTime(2026);
    final opened = <String>[];
    Future<void> render(Object generation, String label) async {
      await tester.pumpWidget(
        GcApp(
          home: GcPage(
            title: 'Guide',
            body: GcTimeline(
              start: start,
              end: start.add(const Duration(hours: 1)),
              now: start,
              focusNode: node,
              description: 'Current selection',
              preview: (_) => GcStatus(message: label),
              openPreview: (
                key: ValueKey(generation),
                open: () => opened.add(label),
              ),
              activate: () => fail('Unexpected activation'),
              earlier: () {},
              later: () {},
              up: null,
              down: null,
              rows: const [],
            ),
          ),
        ),
      );
    }

    final first = Object(), next = Object();
    await render(first, 'First');
    final previewLayer = find.descendant(
      of: find.byType(GcTimeline),
      matching: find.ancestor(
        of: find.text('First'),
        matching: find.byType(RepaintBoundary),
      ),
    );
    expect(previewLayer, findsOneWidget);
    final location = tester.getCenter(find.text('First'));
    final stale = await tester.startGesture(location);
    await render(next, 'Next');
    await stale.up();
    await tester.pumpAndSettle();
    expect(opened, isEmpty);

    final current = await tester.startGesture(location);
    await render(next, 'Next refreshed');
    await current.up();
    await tester.pumpAndSettle();
    expect(opened, ['Next refreshed']);
  });

  testWidgets(
    'Back holds expand one current preview and cannot transfer or scroll',
    (tester) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      final start = DateTime(2027);
      final end = start.add(const Duration(hours: 1));
      final events = <String>[];
      Future<void> render(String? channel) async {
        await tester.pumpWidget(
          GcApp(
            home: GcPage(
              title: 'Guide',
              body: GcTimeline(
                start: start,
                end: end,
                now: start,
                focusNode: node,
                description: 'Station',
                preview: channel == null
                    ? null
                    : (_) => GcStatus(message: channel),
                openPreview: channel == null
                    ? null
                    : (key: ValueKey(channel), open: () => events.add(channel)),
                activate: () => fail('Unexpected tune'),
                earlier: () => events.add('earlier'),
                later: () => fail('Unexpected movement'),
                shortBack: () => events.add('back'),
                up: null,
                down: null,
                rows: [
                  GcTimeRow(
                    label: 'Focused',
                    cells: [
                      GcTimeCell(
                        from: start,
                        until: end,
                        title: 'Programme',
                        selected: true,
                        unscheduled: false,
                        choose: () => fail('Unexpected tune'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await render('Playing');
      node.requestFocus();
      await tester.pump();
      const esc = LogicalKeyboardKey.escape;
      await tester.sendKeyDownEvent(esc);
      await tester.pump(guideBackHold - const Duration(milliseconds: 1));
      await tester.sendKeyRepeatEvent(esc);
      expect(events, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(events, ['Playing']);
      await tester.sendKeyRepeatEvent(esc);
      await tester.pump(guideBackHold * 2);
      await tester.sendKeyUpEvent(esc);
      expect(events, ['Playing']);
      await tester.sendKeyEvent(esc);
      expect(events, ['Playing', 'back']);
      events.clear();
      const back = LogicalKeyboardKey.goBack;
      const physical = PhysicalKeyboardKey.escape;
      await tester.sendKeyDownEvent(
        back,
        physicalKey: physical,
        platform: 'android',
      );
      await tester.sendKeyRepeatEvent(
        back,
        physicalKey: physical,
        platform: 'android',
      );
      await tester.pump(guideBackHold);
      await tester.sendKeyUpEvent(
        back,
        physicalKey: physical,
        platform: 'android',
      );
      expect(events, ['Playing']);
      events.clear();
      for (final next in ['Replacement', null]) {
        await tester.sendKeyDownEvent(esc);
        await render(next);
        await tester.pump(guideBackHold);
        await tester.sendKeyRepeatEvent(esc);
        await tester.sendKeyUpEvent(esc);
        expect(events, isEmpty);
      }
      // Starting playback while Back is already held never steals a scroll.
      await tester.sendKeyDownEvent(esc);
      await render('New');
      await tester.pump(guideBackHold);
      await tester.sendKeyUpEvent(esc);
      expect(events, ['earlier']);
      events.clear();
      await tester.sendKeyDownEvent(esc);
      node.unfocus();
      await tester.pump();
      node.requestFocus();
      await tester.pump(guideBackHold);
      await tester.sendKeyUpEvent(esc);
      expect(events, isEmpty);
    },
  );

  testWidgets(
    'hover follows the visible cell through rebuilds without choosing',
    (tester) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      final start = DateTime(2026);
      final end = start.add(const Duration(hours: 1));
      void unexpected() => fail('Hover must not select, move, or tune');
      Future<void> render(String? synopsis) async {
        await tester.pumpWidget(
          GcApp(
            home: GcPage(
              title: 'Guide',
              body: GcTimeline(
                start: start,
                end: end,
                now: start,
                focusNode: node,
                description: 'Current selection',
                activate: unexpected,
                earlier: unexpected,
                later: unexpected,
                up: null,
                down: null,
                canMoveEarlier: () => false,
                rows: [
                  for (final name in ['First', if (synopsis != null) 'Second'])
                    GcTimeRow(
                      label: name,
                      cells: [
                        GcTimeCell(
                          key: ValueKey(name),
                          from: start,
                          until: end,
                          title: '$name show',
                          selected: name == 'First',
                          unscheduled: false,
                          description: '$name details',
                          synopsis: synopsis,
                          choose: unexpected,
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

      await render('Original');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer();
      await mouse.moveTo(tester.getCenter(find.text('Second show')));
      await tester.pumpAndSettle();
      expect(find.text('Second details'), findsOneWidget);
      expect(find.text('Original'), findsOneWidget);
      await render('Updated');
      expect(find.text('Second details'), findsOneWidget);
      expect(find.text('Updated'), findsOneWidget);
      expect(find.text('Original'), findsNothing);
      await render(null);
      expect(find.text('Current selection'), findsOneWidget);
      expect(find.text('Second details'), findsNothing);
      expect(find.text('Updated'), findsNothing);
      await mouse.removePointer();
    },
  );

  for (final tv in [false, true]) {
    testWidgets('time proportions, wheel, select and focus (tv=$tv)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final node = FocusNode();
      addTearDown(node.dispose);
      final events = <String>[];
      var available = true;
      var checks = 0;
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
              shortBack: () => events.add('short back'),
              canMoveEarlier: () {
                checks++;
                return available;
              },
              earlier: () => events.add('earlier'),
              later: () => events.add('later'),
              up: null,
              down: () => events.add('down'),
              activate: () => events.add('watch'),
              returnToNow: () => events.add('now'),
              details: () => events.add('details'),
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
                    'iVBORw0KGgoAAAANSUhEUgAAACAAAAQACAYAAACAmVvRAAACHklEQVR4nO3OIQEAAAgDsMemC/3IQYybifklN1slICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAg0A48NZ2OxZ1KRwIAAAAASUVORK5CYII=',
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
      // A translucent synthetic 32 x 1024 portrait must fit on both axes.
      final decoded = tester.widget<RawImage>(find.byType(RawImage)).image!;
      final resize =
          tester.widget<Image>(find.byType(Image)).image as ResizeImage;
      expect(decoded.height, lessThanOrEqualTo(resize.height!));
      expect(decoded.width, lessThanOrEqualTo(resize.width!));
      expect(decoded.height / decoded.width, closeTo(32, 1));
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
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
      expect(events.sublist(events.length - 2), ['now', 'details']);
      for (final key in [
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.escape,
        LogicalKeyboardKey.browserBack,
        LogicalKeyboardKey.goBack,
      ]) {
        final platform = key == LogicalKeyboardKey.browserBack
            ? 'windows'
            : 'android';
        final physical = key == LogicalKeyboardKey.goBack
            ? PhysicalKeyboardKey.escape
            : null;
        Future<void> down() => tester.sendKeyDownEvent(
          key,
          platform: platform,
          physicalKey: physical,
        );
        Future<void> up() => tester.sendKeyUpEvent(
          key,
          platform: platform,
          physicalKey: physical,
        );
        Future<void> repeat() => tester.sendKeyRepeatEvent(
          key,
          platform: platform,
          physicalKey: physical,
        );
        events.clear();
        const tick = Duration(milliseconds: 1);
        await down();
        await tester.pump(guideBackHold - tick);
        await repeat();
        expect(events, isEmpty);
        await up();
        expect(events, ['short back']);
        events.clear();
        await down();
        await tester.pump(guideBackHold);
        expect(events, ['earlier']);
        await repeat();
        await tester.pump(guideBackRepeat * 2);
        await up();
        await tester.pump(guideBackRepeat * 2);
        expect(events, ['earlier', 'earlier', 'earlier']);
        events.clear();
        await down();
        node.unfocus();
        await tester.pump();
        expect(node.hasPrimaryFocus, isFalse);
        node.requestFocus();
        await tester.pump();
        await repeat();
        await tester.pump(guideBackHold * 2);
        await up();
        expect(events, isEmpty);
      }
      available = false;
      checks = 0;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump(guideBackHold);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump(guideBackRepeat * 5);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
      expect(checks, 1);
      expect(events, isEmpty);
      expect(node.hasPrimaryFocus, isTrue);
      tester.view.physicalSize = const Size(360, 640);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(node.hasFocus, isTrue);
    });
  }
}
