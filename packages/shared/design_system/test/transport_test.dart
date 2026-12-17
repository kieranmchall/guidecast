import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'mouse activity and control taps stay separate from the picture',
    (tester) async {
      final events = <String>[];
      await tester.pumpWidget(
        GcApp(
          home: GcPlaybackInput(
            activity: (held) => events.add(held ? 'hold' : 'release'),
            child: GcVideoSlot(
              surface: (_) => const GcStatus(message: 'Picture'),
              label: 'Controls',
              onPressed: () => events.add('reveal'),
              fullScreen: true,
              controls: GcTransportBar(
                actions: [
                  GcButton(
                    label: 'Pause',
                    onPressed: () => events.add('pause'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final point = tester.getCenter(find.byType(GcVideoSlot));
      await mouse.addPointer(location: point);
      await mouse.down(point);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(events, ['hold', 'release', 'reveal']);
      events.clear();
      await mouse.down(tester.getCenter(find.text('Pause')));
      await mouse.up();
      await tester.pumpAndSettle();
      expect(events, ['hold', 'release', 'pause']);
      await mouse.removePointer();
    },
  );
}
