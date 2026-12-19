import 'dart:async';

import 'package:player_core/audio_focus.dart';
import 'package:test/test.dart';

void main() {
  test(
    'replacing a pending focus request abandons only the old token',
    () async {
      final old = Completer<bool>();
      final abandoned = <int>[];
      final first = AudioFocusLease(
        acquire: (_) => old.future,
        abandon: abandoned.add,
      );
      first.release();
      expect(await first.granted, isFalse);
      final next = AudioFocusLease(
        acquire: (_) async => true,
        abandon: abandoned.add,
      );
      expect(await next.granted, isTrue);
      expect(next.id, isNot(first.id));
      old.complete(true);
      await Future<void>.delayed(Duration.zero);
      first.release();
      expect(abandoned, [first.id]);
      next.release();
      expect(abandoned, [first.id, next.id]);
    },
  );

  test('absent and failed grants are redacted and abandoned once', () async {
    for (final request in <Future<bool?> Function(int)>[
      (_) async => null,
      (_) => throw StateError('private marker'),
      (_) async => false,
    ]) {
      final abandoned = <int>[];
      final lease = AudioFocusLease(acquire: request, abandon: abandoned.add);
      expect(await lease.granted, isFalse);
      lease.release();
      expect(abandoned, [lease.id]);
    }
  });
}
