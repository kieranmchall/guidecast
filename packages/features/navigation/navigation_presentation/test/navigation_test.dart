import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:navigation_presentation/navigation_presentation.dart';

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
    final activate = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
    final back = tv ? LogicalKeyboardKey.goBack : LogicalKeyboardKey.escape;
    Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
      if (key == LogicalKeyboardKey.goBack) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.sendKeyEvent(key);
      }
      await tester.pumpAndSettle();
    }

    Future<void> open(WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(GcApp(tv: tv, home: const GuidecastNavigation()));
      await tester.pumpAndSettle();
    }

    testWidgets(
      '$platform sections stay reachable from the header and Back at Home bubbles',
      (tester) async {
        await open(tester);
        for (final label in [
          'Live TV',
          'Movies',
          'Series',
          'Search',
          'Settings',
        ]) {
          await tester.tap(find.text(label).first);
          await tester.pumpAndSettle();
          expect(tester.widget<GcPage>(find.byType(GcPage)).title, label);
          await key(tester, back);
          expect(tester.widget<GcPage>(find.byType(GcPage)).title, 'Explore');
        }
        expect(await tester.binding.handlePopRoute(), isFalse);
      },
    );

    testWidgets('$platform keeps focus visible after hints move the controls', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(540, 480);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      await tester.pumpAndSettle();
      final margin = tv ? 48 : 24;
      void visible(Finder target) {
        expect(
          tester.widget<GcButton>(target).focusNode!.hasPrimaryFocus,
          isTrue,
        );
        final rect = tester.getRect(target);
        expect(rect.top, greaterThanOrEqualTo(margin - 0.01));
        expect(rect.bottom, lessThanOrEqualTo(480 - margin + 0.01));
      }

      final buttons = find.byType(GcButton);
      visible(buttons.first);
      await key(tester, activate);
      expect(find.text('Control hints on'), findsOneWidget);
      visible(buttons.first);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, activate);
      expect(find.text('Reset navigation?'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, activate);
      expect(find.text('Control hints off'), findsOneWidget);
      visible(buttons.at(2));
    });
    testWidgets(
      '$platform restores the dialog opener after resize under a modal',
      (tester) async {
        await open(tester);
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        await key(tester, activate);
        await key(tester, LogicalKeyboardKey.arrowDown);
        await key(tester, LogicalKeyboardKey.arrowDown);
        await key(tester, activate);
        expect(find.text('Reset navigation?'), findsOneWidget);
        tester.view.physicalSize = const Size(540, 480);
        tester.platformDispatcher.textScaleFactorTestValue = 1.5;
        await tester.pumpAndSettle();
        await key(tester, back);
        final target = find.byType(GcButton).at(2);
        final margin = tv ? 48 : 24;
        expect(
          tester.widget<GcButton>(target).focusNode!.hasPrimaryFocus,
          isTrue,
        );
        expect(tester.getRect(target).top, greaterThanOrEqualTo(margin - 0.01));
        expect(
          tester.getRect(target).bottom,
          lessThanOrEqualTo(480 - margin + 0.01),
        );
        await key(tester, activate);
        expect(find.text('Reset navigation?'), findsOneWidget);
      },
    );
    for (final large in [false, true]) {
      testWidgets('$platform large=$large captures, focus and return', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = large ? 1.5 : 1;
        await open(tester);
        expect(
          tester
              .widget<GcNavigationItem>(find.byType(GcNavigationItem).first)
              .focusNode!
              .hasFocus,
          isTrue,
        );
        for (var i = 0; i < 6; i++) {
          await key(tester, LogicalKeyboardKey.tab);
        }
        final tile = find.byType(GcTile).first;
        expect(tester.widget<GcTile>(tile).focusNode!.hasFocus, isTrue);
        final margin = tv ? 48 : 24;
        expect(tester.getTopLeft(tile).dx, margin);
        final name = large ? '${platform}_large' : platform;
        await expectLater(
          find.byType(GcApp),
          matchesGoldenFile('goldens/$name.png'),
        );
        await key(tester, activate);
        expect(find.text('No channels in your library yet.'), findsOneWidget);
        await key(tester, back);
        expect(tester.widget<GcTile>(tile).focusNode!.hasFocus, isTrue);
        tester.view.physicalSize = const Size(540, 480);
        await tester.pumpAndSettle();
        expect(tester.widget<GcTile>(tile).focusNode!.hasFocus, isTrue);
        expect(tester.getRect(tile).top, greaterThanOrEqualTo(margin));
        expect(tester.getRect(tile).bottom, lessThanOrEqualTo(480 - margin));
      });
    }
    testWidgets('$platform directional controls, modal and full-screen exit', (
      tester,
    ) async {
      await open(tester);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(
        tester.widget<GcTile>(find.byType(GcTile).first).focusNode!.hasFocus,
        isTrue,
      );
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, activate);
      expect(find.text('Exit full screen'), findsOneWidget);
      await expectLater(
        find.byType(GcApp),
        matchesGoldenFile('goldens/${platform}_full.png'),
      );
      await key(tester, back);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, activate);
      expect(find.text('Control hints off'), findsOneWidget);
      await key(tester, activate);
      expect(find.text('Control hints on'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, activate);
      expect(find.text('Reset navigation?'), findsOneWidget);
      await expectLater(
        find.byType(GcApp),
        matchesGoldenFile('goldens/${platform}_dialog.png'),
      );
      await key(tester, back);
      expect(find.text('Reset navigation?'), findsNothing);
      expect(find.text('Control hints on'), findsOneWidget);
      await key(tester, activate);
      expect(find.text('Reset navigation?'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, activate);
      expect(find.text('Control hints off'), findsOneWidget);
      await key(tester, back);
      expect(
        tester.widget<GcTile>(find.byType(GcTile).last).focusNode!.hasFocus,
        isTrue,
      );
    });
  }
}
