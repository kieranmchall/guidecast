import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_presentation/playback_presentation.dart';

void main() {
  test('episode information names both titles without exposing IDs', () {
    const episode = OnDemandTarget(
      'cache_A',
      'Synthetic show',
      format: 'mp4',
      episode: (id: '101', title: 'The journey', season: 2, number: 5),
    );
    expect(
      episode.identity,
      'Synthetic show · Season 2 · Episode 5 · The journey',
    );
    expect(
      const PlaybackInformation(1, 'A', fps: 23.976).format,
      'Codec unavailable · Resolution unavailable · 23.976 fps',
    );
  });

  for (final tv in [false, true]) {
    testWidgets(
      'live identity follows the selected tune and stays independent of controls on $tv',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final calls = <String>[];
        Future<void> render(PlaybackInformation? info) async {
          await tester.pumpWidget(
            GcApp(
              tv: tv,
              home: PlaybackOverlay(
                information: info,
                surface: (_) => const GcStatus(message: 'Controlled picture'),
                exit: () => calls.add('exit'),
                controls: (focus) => [
                  GcButton(
                    label: 'Choose track',
                    focusNode: focus,
                    onPressed: () => calls.add('track'),
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        const waiting = PlaybackInformation(1, 'North');
        await render(waiting);
        final frame = tester.element(find.text('Controlled picture'));
        expect(find.text('North'), findsOneWidget);
        expect(
          find.text(
            'Codec unavailable · Resolution unavailable · Frame rate unavailable',
          ),
          findsOneWidget,
        );
        expect(find.text('Choose track'), findsNothing);
        const first = PlaybackInformation(
          1,
          'North',
          codec: 'MPEG-2',
          width: 640,
          height: 480,
          fps: 30000 / 1001,
        );
        await render(first);
        expect(find.text('MPEG-2 · 640 × 480 · 29.97 fps'), findsOneWidget);
        await press(LogicalKeyboardKey.escape);
        expect(find.text('North'), findsNothing);
        await press(tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter);
        expect(find.text('North'), findsOneWidget);
        expect(find.text('Choose track'), findsOneWidget);
        const hd = PlaybackInformation(
          1,
          'North',
          codec: 'HEVC',
          width: 1920,
          height: 1080,
          fps: 60000 / 1001,
        );
        await render(hd);
        expect(find.text('HEVC · 1920 × 1080 · 59.94 fps'), findsOneWidget);
        tester.view.physicalSize = const Size(960, 540);
        await tester.pumpAndSettle();
        expect(find.text('HEVC · 1920 × 1080 · 59.94 fps'), findsOneWidget);
        await render(const PlaybackInformation(2, 'South'));
        expect(find.text('North'), findsNothing);
        expect(find.textContaining('1920'), findsNothing);
        expect(find.text('South'), findsOneWidget);
        await tester.pump(GcVideoSlot.inactivity);
        await tester.pumpAndSettle();
        expect(find.text('South'), findsNothing);
        await tester.tap(find.byType(GcVideoSlot));
        await tester.pumpAndSettle();
        expect(find.text('Choose track'), findsOneWidget);
        expect(find.text('South'), findsOneWidget);
        await render(null);
        expect(find.text('South'), findsNothing);
        expect(find.text('Choose track'), findsNothing);
        expect(tester.element(find.text('Controlled picture')), same(frame));
        expect(calls, isEmpty);
        await press(LogicalKeyboardKey.escape);
        expect(calls, ['exit']);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      },
    );
  }
}
