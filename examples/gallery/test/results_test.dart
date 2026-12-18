import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast_gallery/results.dart';

void main() {
  for (final tv in [false, true]) {
    testWidgets(
      'gallery posters reveal and activate matches both ways, TV=$tv',
      (tester) async {
        await tester.pumpWidget(GcApp(tv: tv, home: const ResultsGallery()));
        await tester.pumpAndSettle();
        final first = find.widgetWithText(GcPosterCard, 'Lake House');
        expect(tester.widget<GcPosterCard>(first).focusNode!.hasFocus, isTrue);
        final row = tester.widget<GcResultRow>(find.byType(GcResultRow));
        expect(
          find.byType(GcPosterCard).evaluate().length,
          lessThan(row.feed.count),
        );
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        for (var i = 1; i < row.feed.count; i++) {
          await press(LogicalKeyboardKey.arrowRight);
        }
        expect(find.text('Beyond the Lake').hitTestable(), findsOneWidget);
        await press(tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter);
        expect(find.text('Selected Beyond the Lake'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        for (var i = 1; i < row.feed.count; i++) {
          await press(LogicalKeyboardKey.arrowLeft);
        }
        expect(first.hitTestable(), findsOneWidget);
        expect(tester.widget<GcPosterCard>(first).focusNode!.hasFocus, isTrue);
      },
    );
  }
}
