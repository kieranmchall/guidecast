import 'package:design_system/design_system.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast_gallery/posters.dart';

void main() {
  testWidgets('blocked poster shows details before the explicit local action', (
    tester,
  ) async {
    await tester.pumpWidget(const GcApp(tv: false, home: PosterGallery()));
    await tester.pumpAndSettle();
    await tester.longPress(
      find.byTooltip(
        'Poster uses a blocked web port. Contact your provider.\n(AR131)',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show URL'));
    await tester.pumpAndSettle();
    expect(
      find.bySemanticsLabel('Blocked poster URL shown on screen'),
      findsOneWidget,
    );
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Poster details'), findsNothing);
    expect(find.text('Details · Hold Enter'), findsOneWidget);
  });

  testWidgets('poster samples edit saved state in details', (tester) async {
    await tester.pumpWidget(const GcApp(home: PosterGallery()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Series'));
    await tester.pumpAndSettle();
    final title = find.text('Evening walk');
    expect(
      find.bySemanticsLabel('Evening walk\nNot in favourites'),
      findsOneWidget,
    );
    await tester.tap(title);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add to favourites'));
    await tester.pumpAndSettle();
    expect(
      find.bySemanticsLabel('Evening walk\nIn favourites'),
      findsOneWidget,
    );
  });
}
