import 'package:account_domain/subtitles.dart';
import 'package:test/test.dart';

void main() {
  test('temporary input stays bounded and redacted', () {
    for (final draft in [
      const SubtitleLogin(' ', 'demo'),
      const SubtitleLogin('demo', ''),
      SubtitleLogin('a' * 513, 'demo'),
      SubtitleLogin('demo', 'b' * 4097),
    ]) {
      expect(draft.valid, isFalse);
      expect(draft.toString(), '[redacted]');
    }
    const draft = SubtitleLogin('demo', 'synthetic');
    expect(draft.valid, isTrue);
    expect(draft.toString(), '[redacted]');
  });

  test(
    'subtitle diagnostics are bounded and distinct by operation and cause',
    () {
      final results = <String>{};
      for (final step in SubtitleStep.values) {
        for (final cause in SubtitleCause.values) {
          final failure = SubtitleFailure(step, cause);
          expect(failure.toString(), failure.code);
          expect(failure.code, matches(RegExp(r'^OS[1-5][0-9]{2}$')));
          expect(results.add(failure.code), isTrue);
        }
      }
    },
  );
}
