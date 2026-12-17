import 'package:protection_domain/protection_domain.dart';
import 'package:test/test.dart';

void main() {
  test('four ASCII digits including leading zeroes', () {
    expect(validPin('0001'), isTrue);
    for (final value in ['', '123', '12345', '12.3', '１２３４', '1234\n']) {
      expect(validPin(value), isFalse);
    }
  });
  test('every membership must be open', () {
    expect(allOpen([]), isTrue);
    expect(allOpen([Access.unlocked, Access.unprotected]), isTrue);
    expect(allOpen([Access.unlocked, Access.locked]), isFalse);
  });
  test('progressive delay starts on third rejection and is bounded', () {
    final now = DateTime.utc(2026);
    expect(failedAttempt(1, now).retryAfter, isNull);
    expect(failedAttempt(2, now).retryAfter!.difference(now).inSeconds, 30);
    expect(failedAttempt(3, now).retryAfter!.difference(now).inSeconds, 60);
    expect(failedAttempt(100, now).retryAfter!.difference(now).inMinutes, 16);
  });
}
