import 'package:guide_domain/guide_domain.dart';
import 'package:test/test.dart';

void main() {
  test(
    'renders local wall time, rejects empty intervals and floating dates',
    () {
      final a = DateTime(2026, 2, 12, 9, 5).toUtc();
      final b = DateTime(2026, 2, 12, 11).toUtc();
      expect(Programme('News', a, b).localTime, '09:05 – 11:00');
      expect(() => Programme('News', a, a), throwsA(GuideFailure.invalid));
      expect(
        () => Programme('News', a.toLocal(), b),
        throwsA(GuideFailure.invalid),
      );
    },
  );
}
