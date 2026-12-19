import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const total = Duration(hours: 2);
  const target = Duration(hours: 1, minutes: 30);
  final track = find.byKey(const ValueKey('seek-track'));
  final requests = <Duration>[];
  late GcSeekController timeline;
  setUp(() {
    requests.clear();
    timeline = GcSeekController(
      step: const Duration(seconds: 10),
      onSeek: requests.add,
    );
  });
  tearDown(() => timeline.dispose());

  Future<void> show(
    WidgetTester tester, {
    bool tv = false,
    Duration position = Duration.zero,
    Duration length = total,
  }) async {
    timeline.report(position: position, total: length);
    await tester.pumpWidget(
      GcApp(
        tv: tv,
        home: GcVideoSlot(
          fullScreen: true,
          controlFocus: true,
          label: 'Show controls',
          onPressed: () => fail('The picture must not receive control taps'),
          surface: (_) => const GcStatus(message: 'Film'),
          controls: GcTransportBar(
            timeline: GcSeekBar(controller: timeline),
            actions: [
              GcButton(label: 'Pause', autofocus: true, onPressed: () {}),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final tv in [false, true]) {
    testWidgets('target the visible track by mouse or touch, tv=$tv', (
      tester,
    ) async {
      await show(tester, tv: tv);
      final bar = tester.getRect(track);
      void checkLabels() {
        expect(tester.getTopLeft(find.text('0:00')).dx, bar.left);
        expect(tester.getTopRight(find.text('2:00:00')).dx, bar.right);
      }

      checkLabels();
      final point = bar.centerLeft + Offset(bar.width * .75, 0);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(point);
      await tester.pumpAndSettle();
      checkLabels();
      expect(tester.getCenter(find.text('Seek to 1:30:00')).dx, bar.center.dx);
      expect(requests, isEmpty);
      await mouse.down(point);
      await mouse.up();
      await mouse.removePointer();
      await tester.pumpAndSettle();
      expect(requests, [target]);
      // Elapsed time and accessibility stay on the reported position.
      expect(find.text('0:00'), findsOneWidget);
      final node = tester.getSemantics(
        find.bySemanticsLabel('Playback position'),
      );
      expect(node.value, '0:00 of 2:00:00');
      await show(tester, tv: tv, position: target);
      expect(find.text('1:30:00'), findsOneWidget);
      expect(find.textContaining('Seek to'), findsNothing);
      await tester.tapAt(bar.center);
      await tester.pump();
      expect(requests.last, const Duration(hours: 1));
      await tester.pump(const Duration(seconds: 3));
      expect(find.textContaining('Seek to'), findsNothing);
      expect(find.text('1:30:00'), findsOneWidget);
    });

    testWidgets('a drag previews once and clamps beyond either edge, tv=$tv', (
      tester,
    ) async {
      await show(tester, tv: tv, position: target);
      final bar = tester.getRect(track);
      for (final finish in [
        bar.centerLeft - const Offset(20, 0),
        bar.centerRight + const Offset(20, 0),
      ]) {
        final count = requests.length;
        final gesture = await tester.startGesture(bar.center);
        await gesture.moveBy(const Offset(30, 0));
        await gesture.moveTo(finish);
        await tester.pump();
        expect(requests, hasLength(count));
        expect(find.textContaining('Seek to'), findsOneWidget);
        await gesture.up();
        await tester.pump();
      }
      expect(requests, [Duration.zero, total]);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('large text, narrow screen and tab traversal, tv=$tv', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(440, 500);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await show(tester, tv: tv, position: target);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      for (final time in ['1:30:00', 'Seek to 1:29:50', '2:00:00']) {
        expect(find.text(time).hitTestable(), findsOneWidget);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump(const Duration(seconds: 3));
      expect(requests, [target - const Duration(seconds: 10)]);
    });
  }

  testWidgets('dragging with a mouse beyond the track keeps its final target', (
    tester,
  ) async {
    await show(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    final bar = tester.getRect(track);
    await mouse.addPointer(location: bar.center);
    await mouse.down(bar.center);
    await mouse.moveBy(const Offset(30, 0));
    await tester.pump();
    await mouse.moveTo(bar.centerRight + const Offset(12, 0));
    await tester.pumpAndSettle();
    expect(find.text('Seek to 2:00:00'), findsOneWidget);
    await mouse.up();
    await mouse.removePointer();
    await tester.pump(const Duration(seconds: 3));
    expect(requests, [total]);
  });

  testWidgets('a cancelled pointer stays cancelled through release', (
    tester,
  ) async {
    await show(tester);
    final bar = tester.getRect(track);
    for (final drag in [true, false]) {
      final gesture = await tester.startGesture(bar.center);
      if (drag) await gesture.moveBy(const Offset(30, 0));
      await tester.pump(const Duration(milliseconds: 180));
      timeline.cancel();
      if (drag) await gesture.moveTo(bar.centerRight);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      expect(find.textContaining('Seek to'), findsNothing);
    }
  });

  for (final source in [GcSeekSource.system, GcSeekSource.keyboard]) {
    testWidgets(
      'late pointer cancellation preserves a newer ${source.name} hold',
      (tester) async {
        timeline.report(position: const Duration(seconds: 60), total: total);
        await tester.pumpWidget(
          GcApp(
            home: GcTransportBar(
              actions: [
                GcSeekButton(
                  label: 'Skip',
                  controller: timeline,
                  forward: false,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final cancel in [false, true]) {
          final gesture = await tester.startGesture(
            tester.getCenter(find.text('Skip')),
          );
          timeline.begin(source, true);
          if (cancel) {
            await gesture.cancel();
          } else {
            await gesture.moveBy(const Offset(0, 80));
            await gesture.up();
          }
          await tester.pump();
          expect(timeline.holding, isTrue);
          timeline.end(source, true);
        }
        expect(requests.map((t) => t.inSeconds), [70, 80]);
        await tester.pump(const Duration(seconds: 3));
      },
    );
  }

  testWidgets('ignore invalid media lengths', (tester) async {
    for (final length in [Duration.zero, const Duration(seconds: -1)]) {
      await show(tester, length: length);
      expect(track, findsNothing);
      expect(find.bySemanticsLabel('Playback position'), findsNothing);
    }
  });
}
