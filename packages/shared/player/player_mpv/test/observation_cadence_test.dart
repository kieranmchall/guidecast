import 'package:player_mpv/src/engine.dart' show ObservationCadence;
import 'package:test/test.dart';

void main() {
  test('observes readiness once and every ten elapsed ticks', () {
    final cadence = ObservationCadence();
    expect(cadence.due(7), isTrue);
    expect(cadence.due(7), isFalse);
    expect(cadence.due(16), isFalse);
    expect(cadence.due(17), isTrue);
  });

  test(
    'late callbacks cannot starve observations or cause catch-up bursts',
    () {
      final cadence = ObservationCadence();
      final ticks = [1, 9, 11, 19, 21, 41, 42, 46, 52];
      expect(ticks.where(cadence.due), [1, 11, 21, 41, 52]);
      expect(ObservationCadence().due(1), isTrue);
    },
  );
}
