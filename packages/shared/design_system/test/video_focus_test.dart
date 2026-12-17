import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _patches = [
  Colors.black,
  Colors.grey,
  Colors.white,
  Colors.red,
  Colors.green,
  Colors.blue,
];

Future<Uint32List> _pixels(WidgetTester tester) async {
  final shot = captureImage(tester.element(find.byType(GcApp)));
  return (await tester.runAsync(() async {
    final image = await shot;
    try {
      return (await image.toByteData())!.buffer.asUint32List();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  for (final tv in [false, true]) {
    testWidgets('picture input paints only the focus edge (tv=$tv)', (
      tester,
    ) async {
      const width = 960;
      const height = 540;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(960, 540);
      addTearDown(tester.view.reset);
      final focus = FocusNode();
      addTearDown(focus.dispose);
      final card = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final patch in _patches)
            Expanded(child: ColoredBox(color: patch)),
        ],
      );
      await tester.pumpWidget(GcApp(tv: tv, home: card));
      await tester.pumpAndSettle();
      final reference = await _pixels(tester);
      expect(reference.toSet(), hasLength(_patches.length));
      final changed = <String, int>{};
      Future<void> compare(String stage) async {
        final frame = await _pixels(tester);
        // Exclude only the narrow perimeter where the focus ring is drawn.
        var differences = 0;
        for (var y = 8; y < height - 8; y++) {
          for (var x = 8; x < width - 8; x++) {
            final pixel = y * width + x;
            if (frame[pixel] != reference[pixel]) differences++;
          }
        }
        if (differences != 0) changed[stage] = differences;
      }

      var activations = 0;
      Future<void> show(bool full) async {
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcVideoSlot(
              surface: (_) => card,
              fullScreen: full,
              focusNode: focus,
              label: 'Show controls',
              onPressed: () => activations++,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(false);
      final original = tester.element(find.byWidget(card));
      await compare('preview');
      await show(true);
      expect(tester.element(find.byWidget(card)), same(original));
      expect(focus.hasFocus, isTrue);
      expect(find.bySemanticsLabel('Show controls'), findsOneWidget);
      await compare('entered');
      focus.unfocus();
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isFalse);
      await compare('unfocused');
      focus.requestFocus();
      await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      await compare('refocused');
      final focused = await _pixels(tester);
      expect(focused[width ~/ 2], isNot(reference[width ~/ 2]));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final point = tester.getCenter(find.byWidget(card));
      await mouse.addPointer(location: point);
      await mouse.moveTo(point);
      await tester.pumpAndSettle();
      await compare('hover');
      await mouse.down(point);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(activations, 0);
      await compare('held');
      await mouse.up();
      await tester.pump();
      expect(activations, 1);
      await compare('released');
      await mouse.removePointer();
      await tester.pumpAndSettle();
      await compare('pointer left');
      await tester.sendKeyEvent(
        tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
      );
      await tester.pumpAndSettle();
      expect(activations, 2);
      await compare('keyboard');
      expect(
        changed,
        isEmpty,
        reason: 'Every patch must retain the source pixels',
      );
    });
  }
}
