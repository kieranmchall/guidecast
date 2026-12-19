import 'dart:io';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Scrollable, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:navigation_presentation/navigation_presentation.dart';

import 'navigation_test.dart' show font;

const _up = LogicalKeyboardKey.arrowUp;
const _down = LogicalKeyboardKey.arrowDown;
const _left = LogicalKeyboardKey.arrowLeft;
const _right = LogicalKeyboardKey.arrowRight;

Future<void> _capture(WidgetTester tester, String name) async {
  final path = Platform.environment['GUIDECAST_EVIDENCE'];
  if (path == null) return;
  final shot = captureImage(tester.element(find.byType(GcApp)));
  await tester.runAsync(() async {
    final image = await shot;
    final bytes = await image.toByteData();
    image.dispose();
    await File('$path/$name.rgba.gz')
        .writeAsBytes(gzip.encode(bytes!.buffer.asUint8List()));
  });
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  for (final (name, tv, size, scale) in [
    ('tv', true, const Size(960, 540), 1.0),
    ('tv_large_text', true, const Size(960, 540), 1.5),
    ('tv_large', true, const Size(1280, 720), 1.0),
    ('desktop', false, const Size(1280, 720), 1.0),
  ]) {
    testWidgets('$name Settings returns to the header on a fresh Up', (
      tester,
    ) async {
      tester.view.devicePixelRatio = tv ? 2 : 1;
      tester.view.physicalSize = size * tester.view.devicePixelRatio;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      GcButton button(String label) =>
          GcButton(label: label, onPressed: () => fail('Activated $label'));
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: GuidecastNavigation(
            groupEditor: (_, _) => fail('Opened groups'),
            libraryProgress: const GcButton(
              label: 'Unavailable',
              onPressed: null,
            ),
            protection: GcPanel(
              title: 'Protection',
              child: GcForm(
                children: [
                  button('Set PIN'),
                  button('Lock groups'),
                  button('Reset library'),
                ],
              ),
            ),
            account: GcPanel(title: 'Account', child: button('Edit account')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final header = find.byType(GcNavigationBar);
      final settings = find.descendant(
        of: header,
        matching: find.text('Settings'),
      );
      final search = find.descendant(of: header, matching: find.text('Search'));
      final first = find.text('Manage groups');
      final viewport = find.byType(Scrollable).first;
      void focused(Finder text) {
        final node = FocusManager.instance.primaryFocus!;
        expect(
          node.rect.contains(tester.getCenter(text)),
          isTrue,
          reason: '$text',
        );
        final bounds = tester.getRect(viewport).inflate(0.01);
        expect(bounds.contains(node.rect.topLeft), isTrue, reason: '$text');
        expect(bounds.contains(node.rect.bottomRight), isTrue, reason: '$text');
      }

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      final select = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
      for (
        var i = 1;
        i < find.byType(GcNavigationItem).evaluate().length;
        i++
      ) {
        await press(_right);
      }
      focused(settings);
      await press(select);
      focused(first);
      final stacked =
          tester.getTopLeft(find.text('Edit account')).dy >
          tester.getBottomLeft(find.text('Reset library')).dy;
      expect(stacked, scale > 1);
      await press(_down);
      focused(find.text('Control hints off'));
      await press(_down);
      await press(_down);
      focused(find.text('Reset navigation'));
      await press(select);
      await press(_up);
      expect(find.text('Reset navigation?'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      focused(find.text('Reset navigation'));
      for (final label in ['Set PIN', 'Lock groups', 'Reset library']) {
        await press(_down);
        focused(find.text(label));
      }
      expect(
        tester.getTopLeft(header).dy,
        lessThan(tester.getTopLeft(viewport).dy),
      );
      await tester.sendKeyDownEvent(_up);
      await tester.pumpAndSettle();
      for (var i = 0; i < 8; i++) {
        await tester.sendKeyRepeatEvent(_up);
        await tester.pumpAndSettle();
      }
      focused(first);
      await tester.sendKeyUpEvent(_up);
      await tester.pumpAndSettle();
      focused(first);
      await press(_up);
      focused(settings);
      expect(
        tester.getTopLeft(header).dy,
        closeTo(tester.getTopLeft(viewport).dy, 0.01),
      );
      await _capture(tester, '${name}_settings_tab');
      await press(_down);
      focused(first);
      await _capture(tester, '${name}_settings_action');
      await press(_up);
      await press(_left);
      focused(search);
      await press(_right);
      focused(settings);
      await press(_left);
      await press(select);
      expect(tester.widget<GcPage>(find.byType(GcPage)).title, 'Search');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      focused(find.text('Home'));
    });
  }
}
