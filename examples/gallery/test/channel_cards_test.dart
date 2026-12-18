import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast_gallery/channel_cards.dart';

void main() {
  for (final tv in [false, true]) {
    testWidgets(
      'channel samples share edges and support horizontal focus tv=$tv',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          GcApp(tv: tv, home: const ChannelCardGallery()),
        );
        await tester.pumpAndSettle();
        final cards = find.byType(GcChannelCard);
        final first = tester.getRect(cards.first);
        for (final index in [1, 2]) {
          final next = tester.getRect(cards.at(index));
          expect(next.top, first.top);
          expect(next.bottom, first.bottom);
        }
        await tester.tap(find.text('Archive'));
        await tester.pumpAndSettle();
        expect(find.text('Selected Archive'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        for (var step = 0; step < 4; step++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pumpAndSettle();
        }
        expect(find.text('Planet').hitTestable(), findsOneWidget);
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pumpAndSettle();
        expect(find.text('Selected Planet'), findsOneWidget);
      },
    );
  }
}
