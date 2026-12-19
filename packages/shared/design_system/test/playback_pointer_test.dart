import 'dart:ui' show ViewFocusDirection, ViewFocusEvent, ViewFocusState;

import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const _idle = Duration(seconds: 3);

void main() {
  for (final tv in [false, true]) {
    testWidgets(
      'pointer inactivity leaves picture and control clicks intact (tv=$tv)',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final focus = FocusNode();
        addTearDown(focus.dispose);
        tester.view.display.size = tester.view.physicalSize;
        addTearDown(tester.view.display.resetSize);
        var clicks = 0, pauses = 0;
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPlaybackInput(
              fullScreenPlaying: true,
              activity: (_) {},
              child: GcVideoSlot(
                surface: (_) => const GcStatus(message: 'Picture'),
                fullScreen: true,
                label: 'Controls',
                focusNode: focus,
                onPressed: () => clicks++,
                controls: GcTransportBar(
                  actions: [
                    GcButton(label: 'Pause', onPressed: () => pauses++),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final tracker = tester.binding.mouseTracker;
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        final point = tester.getCenter(find.byType(GcVideoSlot));
        await mouse.addPointer(location: point);
        Future<void> check(Duration time, MouseCursor cursor) async {
          await tester.pump(time);
          expect(tracker.debugDeviceActiveCursor(1), cursor);
        }

        const visible = SystemMouseCursors.click,
            hidden = SystemMouseCursors.none;
        const before = Duration(milliseconds: 2999);
        await check(before, visible);
        await mouse.moveBy(const Offset(1, 0));
        await check(before, visible);
        await check(const Duration(milliseconds: 1), hidden);
        expect(focus.hasPrimaryFocus, isTrue);
        await mouse.moveTo(point);
        await check(Duration.zero, visible);
        await check(_idle, hidden);
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: point,
            device: 1,
            scrollDelta: const Offset(0, 1),
          ),
        );
        await check(Duration.zero, visible);
        await check(_idle, hidden);
        await mouse.down(point);
        await check(Duration.zero, visible);
        await mouse.up();
        await tester.pump();
        expect(clicks, 1);

        final pause = tester.getCenter(find.text('Pause'));
        await mouse.moveTo(pause);
        await tester.pump();
        final controlCursor = tracker.debugDeviceActiveCursor(1)!;
        expect(controlCursor, isNot(hidden));
        await check(_idle, hidden);
        await mouse.down(pause);
        await check(Duration.zero, controlCursor);
        await mouse.up();
        await tester.pump();
        expect(pauses, 1);
        expect(clicks, 1);

        await mouse.down(point);
        await check(before, visible);
        await mouse.moveBy(const Offset(30, 0));
        await check(before, visible);
        await mouse.cancel();
        await check(_idle, hidden);
        await mouse.removePointer();
        await mouse.addPointer(location: point);
        await check(Duration.zero, visible);
        await check(_idle, hidden);
        await mouse.removePointer();
      },
    );
  }

  for (final gesture in ['release', 'cancel', 'pan']) {
    testWidgets('late $gesture ignores a disposed player', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.display.size = tester.view.physicalSize;
      addTearDown(tester.view.display.resetSize);
      final focus = FocusNode();
      addTearDown(focus.dispose);
      final activity = <bool>[];
      await tester.pumpWidget(
        GcApp(
          home: GcPlaybackInput(
            fullScreenPlaying: true,
            activity: activity.add,
            child: GcVideoSlot(
              surface: (_) => const GcStatus(message: 'Picture'),
              fullScreen: true,
              label: 'Controls',
              focusNode: focus,
              onPressed: () => fail('Stale click'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final pad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
      final point = tester.getCenter(find.byType(GcVideoSlot));
      await mouse.addPointer(location: point);
      if (gesture == 'pan') {
        await pad.panZoomStart(point);
      } else {
        await mouse.down(point);
      }
      await tester.pump(_idle);
      final tracker = tester.binding.mouseTracker;
      expect(tracker.debugDeviceActiveCursor(1), SystemMouseCursors.none);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Library')));
      expect(tracker.debugDeviceActiveCursor(1), SystemMouseCursors.basic);
      activity.clear();
      if (gesture == 'pan') {
        await pad.panZoomUpdate(point, pan: const Offset(0, 10));
        await pad.panZoomEnd();
      } else if (gesture == 'cancel') {
        await mouse.cancel();
      } else {
        await mouse.moveBy(const Offset(1, 0));
        await mouse.up();
      }
      await tester.pump(_idle);
      expect(tester.takeException(), isNull);
      expect(activity, isEmpty);
      expect(tracker.debugDeviceActiveCursor(1), SystemMouseCursors.basic);
      await mouse.removePointer();
    });
  }

  testWidgets(
    'only focused, playing, display-filling theatre can hide the pointer',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final focus = FocusNode();
      addTearDown(focus.dispose);
      final display = tester.view.physicalSize;
      tester.view.display.size = display;
      addTearDown(tester.view.display.resetSize);
      addTearDown(tester.view.reset);
      Future<void> show(bool playing) async {
        await tester.pumpWidget(
          GcApp(
            home: GcPlaybackInput(
              fullScreenPlaying: playing,
              activity: (_) {},
              child: GcVideoSlot(
                surface: (_) => const GcStatus(message: 'Picture'),
                label: 'Controls',
                fullScreen: true,
                onPressed: () {},
                focusNode: focus,
              ),
            ),
          ),
        );
      }

      Future<void> check(Duration time, {bool hidden = false}) async {
        await tester.pump(time);
        expect(
          tester.binding.mouseTracker.debugDeviceActiveCursor(1),
          hidden ? SystemMouseCursors.none : SystemMouseCursors.click,
        );
      }

      await show(true);
      await tester.pumpAndSettle();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(100, 100));
      for (var round = 0; round < 2; round++) {
        await check(_idle, hidden: true);
        tester.view.physicalSize = display * 0.75;
        await check(Duration.zero);
        await check(_idle);
        tester.view.physicalSize = display;
        await check(Duration.zero);
      }
      await check(_idle, hidden: true);
      await show(false);
      await check(Duration.zero);
      await check(_idle);
      await show(true);
      await check(const Duration(seconds: 2));
      await show(true); // Progress does not restart the countdown.
      await check(const Duration(seconds: 1), hidden: true);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await check(Duration.zero);
      await check(_idle);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await check(_idle, hidden: true);
      void viewFocus(ViewFocusState state) {
        tester.binding.handleViewFocusChanged(
          ViewFocusEvent(
            viewId: tester.view.viewId,
            state: state,
            direction: ViewFocusDirection.undefined,
          ),
        );
      }

      viewFocus(ViewFocusState.unfocused);
      await check(Duration.zero);
      await check(_idle);
      viewFocus(ViewFocusState.focused);
      focus.requestFocus();
      await tester.pumpAndSettle();
      await check(_idle, hidden: true);
      focus.unfocus();
      await tester.pumpAndSettle();
      await check(_idle);
      focus.requestFocus();
      await tester.pumpAndSettle();
      await check(_idle, hidden: true);

      for (final wait in [_idle, const Duration(seconds: 1)]) {
        await mouse.moveBy(const Offset(1, 0));
        await tester.pump(wait);
        await tester.pumpWidget(
          const GcApp(home: GcStatus(message: 'Library')),
        );
        await tester.pump(_idle);
        expect(
          tester.binding.mouseTracker.debugDeviceActiveCursor(1),
          SystemMouseCursors.basic,
        );
        await show(true);
        await tester.pumpAndSettle();
        await check(Duration.zero);
      }
      await mouse.removePointer();
    },
  );
}
