import 'package:design_system/design_system.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast_gallery/posters.dart';

void main() {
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
