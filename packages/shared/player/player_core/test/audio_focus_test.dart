import 'dart:async';

import 'package:player_core/audio_focus.dart';
import 'package:test/test.dart';

void main() {
  test(
    'replacing a pending focus request abandons only the old token',
    () async {
      final old = Completer<AudioFocusDecision>();
      final abandoned = <int>[];
      final first = AudioFocusLease(
        acquire: (_) => old.future,
        abandon: abandoned.add,
      );
      first.release();
      expect(await first.decision, AudioFocusDecision.cancelled);
      final next = AudioFocusLease(
        acquire: (_) async => AudioFocusDecision.granted,
        abandon: abandoned.add,
      );
      expect(await next.decision, AudioFocusDecision.granted);
      expect(next.id, isNot(first.id));
      old.complete(AudioFocusDecision.granted);
      await Future<void>.delayed(Duration.zero);
      first.release();
      expect(abandoned, [first.id]);
      next.release();
      expect(abandoned, [first.id, next.id]);
    },
  );

  test('failed requests retain a safe decision and abandon once', () async {
    for (final expected in AudioFocusDecision.values.where(
      (d) => d.failure != null,
    )) {
      final abandoned = <int>[];
      final lease = AudioFocusLease(
        acquire: (_) async {
          if (expected == AudioFocusDecision.channelFailure)
            throw StateError('private marker');
          return expected;
        },
        abandon: abandoned.add,
      );
      expect(await lease.decision, expected);
      lease.release();
      expect(abandoned, [lease.id]);
    }
  });
}
