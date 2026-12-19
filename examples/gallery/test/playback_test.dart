import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast_gallery/playback.dart';

void main() {
  for (final tv in [false, true]) {
    testWidgets('playback gallery shows a seek and returns to Pause, tv=$tv', (
      tester,
    ) async {
      await tester.pumpWidget(GcApp(tv: tv, home: const PlaybackGallery()));
      await tester.pumpAndSettle();
      expect(find.text('42:15'), findsOneWidget);
      for (final key in [
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.arrowDown,
        tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
      ]) {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }
      expect(find.text('42:25'), findsOneWidget);
      expect(find.text('Resume'), findsOneWidget);
    });
  }
}
