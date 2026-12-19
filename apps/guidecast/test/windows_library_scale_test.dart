import 'package:flutter_test/flutter_test.dart';

import 'windows_library_scale.dart';

String _report() {
  const counts = [
    'live 20000',
    'movies 100000',
    'series 20000',
    'programmes 1000000',
  ];
  const typical = 'median=100.00 p95=100.00 max=100.00 ms';
  const queries = 'First search page including access checks n=100';
  const guide = 'Visible two-hour station window n=100 $typical';
  const aggregate = 'median=100.00 p95=100.00 max=500.00 ms';
  return [
    'Import 9123 ms',
    ...counts,
    'SQLite bytes 123456',
    'Reopen and read Home n=5 $typical',
    guide,
    '$queries $aggregate',
    'Search us 1 0 490000 10000',
    'Search us 2 500000 499999 2',
    for (var i = 3; i <= 100; i++) 'Search us $i ${i * 600000} 99000 1000',
    'Refresh 2701 ms',
    guide,
    '$queries median=100.00 p95=100.00 max=2667.51 ms',
    'Search started during refresh n=2 median=100.00 p95=2667.51 max=2667.51 ms',
    'Snapshot invalidations 2',
    'Publications us 1 5 150000 500000 950000 1000000 2600000 2701000',
    'Search us 1 0 99999 1',
    'Search us 2 100000 800000 800000 1067500 10',
    for (var i = 3; i <= 100; i++) 'Search us $i ${i * 1000000} 99000 1000',
    ...counts,
    'Process peak RSS bytes 1048576',
    '',
  ].join('\r\n');
}

void main() {
  test(
    '500 ms is allowed but the next microsecond is a miss even if rounded away',
    () {
      final result = verifyReport(_report());
      expect(result, contains('Searches over 500 ms baseline 1/100'));
      expect(
        result,
        contains(
          'Slow search baseline ordinal=2 class=1 concurrent=0 start_us=500000 reads_us=499999 checks_us=2 total_us=500001',
        ),
      );
      expect(result, isNot(contains('Search us ')));
    },
  );

  test(
    'preserves every stale attempt and the final access checks for one input',
    () {
      final result = verifyReport(_report());
      expect(
        result,
        contains(
          'Slow search refresh ordinal=2 class=1 concurrent=1 start_us=100000 reads_us=800000,800000,1067500 checks_us=10 total_us=2667510',
        ),
      );
      expect(result, contains('Searches over 500 ms refresh 1/100'));
      expect(
        result,
        contains('::warning::Storage search exceeded 500 ms during refresh'),
      );
    },
  );

  test('a fully in-budget series has no warning', () {
    final result = verifyReport(_report().replaceFirst('499999 2', '499999 1'));
    expect(result, contains('Searches over 500 ms baseline 0/100'));
    expect(result, isNot(contains('exceeded 500 ms during baseline')));
  });

  test('rejects dropped, reordered, malformed or inconsistent timings before output', () {
    final report = _report();
    for (final (before, after) in [
      ('Search us 1 0 490000 10000\r\n', ''),
      ('Search us 2', 'Search us 3'),
      ('500000 499999 2', '499999 499999 2'),
      ('100000 800000', '100000 800000 private'),
      ('invalidations 2', 'invalidations 1'),
      ('800000 800000', '100000 800000'),
      ('2701000', '500000'),
      ('2600000 2701000', '2600000'),
      ('n=2 median', 'n=3 median'),
      ('2701000', '2801000'),
      ('n=2 median', 'n=0 median'),
      ('Refresh 2701 ms', 'Refresh 2 ms'),
      ('p95=2667.51', 'p95=0.12'),
      ('max=2667.51', 'max=5.00'),
      ('live 20000', 'live 1'),
      ('bytes 1048576', 'bytes 1048576\r\nunexpected'),
    ]) {
      final changed = report.replaceFirst(before, after);
      expect(changed, isNot(report));
      expect(() => verifyReport(changed), throwsStateError, reason: before);
    }
  });
}
