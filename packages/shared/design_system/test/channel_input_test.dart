import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show FocusNode;
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'channel keys belong to a focused picture, never a held menu gesture',
    (tester) async {
      final keys = <bool>[];
      final picture = FocusNode(), outside = FocusNode();
      addTearDown(picture.dispose);
      addTearDown(outside.dispose);
      Future<void> show(bool enabled) async {
        await tester.pumpWidget(
          GcApp(
            home: GcPage(
              title: 'TV',
              body: GcSectionsList(
                children: [
                  GcPlaybackInput(
                    activity: (_) {},
                    stepChannel: enabled ? keys.add : null,
                    child: GcButton(
                      label: 'Picture',
                      focusNode: picture,
                      onPressed: () {},
                    ),
                  ),
                  GcButton(
                    label: 'Settings',
                    focusNode: outside,
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          ),
        );
        picture.requestFocus();
        await tester.pumpAndSettle();
      }

      const down = LogicalKeyboardKey.arrowDown;
      await show(false);
      await tester.sendKeyDownEvent(down);
      await tester.pumpAndSettle();
      expect(outside.hasFocus, isTrue);
      await show(true);
      await tester.sendKeyRepeatEvent(down);
      await tester.sendKeyUpEvent(down);
      await tester.pumpAndSettle();
      expect(keys, isEmpty);
      picture.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(down);
      await tester.sendKeyRepeatEvent(down);
      await tester.sendKeyUpEvent(down);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      expect(keys, [true, true, false]);
      outside.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(down);
      expect(keys, [true, true, false]);
    },
  );
}
