import 'package:flutter_test/flutter_test.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/src/engine.dart'
    show OutputFailure, OutputRecovery, OutputRetry;

void main() {
  testWidgets(
    'software recovery requires a fresh frame, even with audio or redraws',
    (tester) async {
      var expired = 0;
      final recovery = OutputRecovery(() => expired++);
      expect(recovery.present(fresh: false), isFalse);
      expect(recovery.present(fresh: true), isTrue);
      recovery.begin(paused: false);
      expect(recovery.present(fresh: false), isFalse);
      expect(recovery.waiting, isTrue);
      await tester.pump(OutputRecovery.limit);
      expect(expired, 1);
      recovery.cancel();
      recovery.begin(paused: true);
      await tester.pump(OutputRecovery.limit);
      expect(expired, 1);
      recovery.pause(false);
      expect(recovery.present(fresh: true), isTrue);
      expect(recovery.present(fresh: false), isTrue);
      expect(recovery.waiting, isFalse);
      await tester.pump(OutputRecovery.limit);
      expect(expired, 1);
      recovery.begin(paused: false);
      recovery.cancel();
      await tester.pump(OutputRecovery.limit);
      expect(expired, 1);
    },
  );

  testWidgets('pauses suspend a single active recovery budget', (tester) async {
    var expired = 0;
    final recovery = OutputRecovery(
      () => expired++,
      activeTime: tester.binding.clock.stopwatch(),
    );
    addTearDown(recovery.cancel);
    recovery.begin(paused: false);
    for (var i = 0; i < 2; i++) {
      await tester.pump(const Duration(seconds: 1));
      recovery.pause(true);
      await tester.pump(const Duration(seconds: 10));
      expect(expired, 0);
      expect(recovery.present(fresh: false), isFalse);
      recovery.pause(false);
    }
    await tester.pump(const Duration(milliseconds: 999));
    recovery.pause(false);
    expect(expired, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(expired, 1);

    recovery.begin(paused: true);
    recovery.pause(false);
    await tester.pump(const Duration(seconds: 2));
    expect(recovery.present(fresh: true), isTrue);
    await tester.pump(OutputRecovery.limit);
    expect(expired, 1);
  });

  test('one explicit recovery cannot escape its selection', () {
    final retry = OutputRetry(), first = Object(), second = Object();
    expect(retry.take(first), 0);
    retry.arm(first, VideoOutput.renderFailed);
    expect(retry.take(first), VideoOutput.renderFailed.nativeValue);
    expect(retry.take(first), 0);
    retry.arm(first, VideoOutput.surfaceUnavailable);
    expect(retry.take(second), 0);
    expect(retry.take(first), 0);
    retry.arm(null, VideoOutput.noGraphicsContext);
    expect(retry.take(null), 0);
    expect(VideoOutput.noGraphicsContext.failure, PlayerFailure.videoContext);
    expect(VideoOutput.surfaceUnavailable.failure, PlayerFailure.videoSurface);
    expect(VideoOutput.renderFailed.failure, PlayerFailure.videoDraw);
    expect(VideoOutput.unknown.failure, PlayerFailure.videoOutput);
  });

  test('renderer fallback causes have distinct stable diagnostics', () {
    expect(VideoOutput.gpu.code, isNull);
    expect(VideoOutput.noRegistry.code, 'VIDEO-REGISTRY');
    expect(VideoOutput.noGraphicsContext.code, 'VIDEO-CONTEXT');
    expect(VideoOutput.registrationFailed.code, 'VIDEO-TEXTURE');
    expect(VideoOutput.rendererUnavailable.code, 'VIDEO-RENDERER');
    expect(VideoOutput.surfaceUnavailable.code, 'VIDEO-SURFACE');
    expect(VideoOutput.renderFailed.code, 'VIDEO-DRAW');
    expect(
      VideoOutput.values.map((v) => v.nativeValue).toSet(),
      hasLength(VideoOutput.values.length),
    );
  });
}
