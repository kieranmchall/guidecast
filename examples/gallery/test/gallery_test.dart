import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast_gallery/main.dart';

Future<ByteData> font(String name) async {
  final file = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
  );
  return ByteData.sublistView(await file.readAsBytes());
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

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    for (final resize in [true, false]) {
      testWidgets(
        'focused $platform action remains visible after ${resize ? 'resize' : 'text scaling'}',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = tv
              ? const Size(1280, 720)
              : const Size(1024, 768);
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pumpWidget(GcApp(tv: tv, home: const Gallery()));
          await tester.pumpAndSettle();
          for (var i = 0; i < 4; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pumpAndSettle();
          }
          if (resize) {
            tester.view.physicalSize = const Size(540, 500);
          } else {
            tester.platformDispatcher.textScaleFactorTestValue = 1.5;
          }
          await tester.pumpAndSettle();
          final button = find.byType(GcButton).at(1);
          final rect = tester.getRect(button);
          final margin = tv ? 48 : 24;
          expect(rect.top, greaterThanOrEqualTo(margin));
          expect(
            rect.bottom,
            lessThanOrEqualTo(tester.view.physicalSize.height - margin),
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
          await tester.pumpAndSettle();
          expect(tester.widget<GcButton>(button).selected, isFalse);
        },
      );
    }
    for (final large in [false, true]) {
      final name = large ? '${platform}_large' : platform;
      testWidgets('gallery $name', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        tester.platformDispatcher.textScaleFactorTestValue = large ? 1.5 : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(GcApp(tv: tv, home: const Gallery()));
        // Move off the editable field to avoid a blinking caret in snapshots.
        for (var i = 0; i < 3; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        await tester.pumpAndSettle();
        final margin = tv ? 48 : 24;
        expect(tester.getTopLeft(find.text('Guidecast')).dx, margin);
        expect(tester.getTopLeft(find.byType(GcPanel).first).dx, margin);
        expect(tester.getTopLeft(find.byType(GcForm).first).dx, margin + 16);
        expect(
          tester.getTopLeft(find.byType(GcTextField).last).dy -
              tester.getBottomLeft(find.byType(GcTextField).first).dy,
          8,
        );
        await expectLater(
          find.byType(GcApp),
          matchesGoldenFile('goldens/$name.png'),
        );
      });
    }
  }

  testWidgets('remote, keyboard and pointer activate the same actions', (
    tester,
  ) async {
    await tester.pumpWidget(const GcApp(tv: true, home: Gallery()));
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Cancel'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Cancel'), findsNothing);
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    expect(find.text('Cancel'), findsOneWidget);
    await tester.tap(find.text('Review connection'));
    await tester.pumpAndSettle();
    expect(find.text('Connect without encryption?'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Connect without encryption?'), findsNothing);
  });
}
