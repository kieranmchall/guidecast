import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_presentation/playback_presentation.dart';

final class _Refusal implements OnDemandSession {
  _Refusal(this.phase);
  final OnDemandPhase phase;
  int attempts = 0;
  @override
  Stream<OnDemandProgress> play(OnDemandTarget item, bool Function() allowed) {
    attempts++;
    return Stream.value((
      information: null,
      phase: phase,
      position: Duration.zero,
      seek: false,
    ));
  }

  @override
  void pause(bool value) => fail('unexpected pause');
  @override
  void seek(Duration position) => fail('unexpected seek');
  @override
  void stop() {}
}

void main() {
  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform on-demand failures focus Retry only for recoverable errors',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Library',
              body: GcButton(label: 'Play', onPressed: () {}),
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final entry in {
          OnDemandPhase.redirectBlocked: 'Playback blocked by security policy.',
          OnDemandPhase.rejected: 'Provider login rejected.',
          OnDemandPhase.refused: 'Server refused playback.',
          OnDemandPhase.denied: tv
              ? 'Access to this episode is restricted.'
              : 'Access to this movie is restricted.',
          OnDemandPhase.unsupported: 'Unsupported video format.',
          OnDemandPhase.videoDraw:
              'Video output failed (VIDEO-DRAW). Retry playback or exit.',
          OnDemandPhase.cancelled: 'Playback stopped.',
        }.entries) {
          final session = _Refusal(entry.key);
          final closed = showOnDemand(
            tester.element(find.text('Play')),
            WatchOnDemand(session),
            OnDemandTarget(
              '42',
              'Fixture',
              format: 'mp4',
              episode: tv
                  ? (id: '2', title: 'Part', number: 1, season: 1)
                  : null,
            ),
            (_) => const GcStatus(message: 'No picture'),
            () => true,
          );
          await tester.pumpAndSettle();
          expect(find.text(entry.value), findsOneWidget);
          final recoverable = entry.key == OnDemandPhase.videoDraw;
          expect(
            find.text('Retry'),
            recoverable ? findsOneWidget : findsNothing,
          );
          expect(session.attempts, 1);
          expect(find.text('Replay'), findsNothing);
          expect(find.text('Exit playback'), findsOneWidget);
          await tester.sendKeyEvent(
            tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
          );
          await tester.pumpAndSettle();
          if (recoverable) {
            expect(session.attempts, 2);
            await tester.tap(find.text('Exit playback'));
            await tester.pumpAndSettle();
          }
          await closed;
          expect(find.text('Play'), findsOneWidget);
          expect(session.attempts, recoverable ? 2 : 1);
        }
      },
    );
  }
}
