import 'dart:convert';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:library_domain/search.dart';

import 'library_scale_benchmark.dart' show runWindowsSeries;
import 'library_scale_diagnostics.dart';
import 'windows_library_scale.dart';

String _report({bool cached = false}) {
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
  String snapshot(int ordinal, int attempt, int start) =>
      'Snapshot us $ordinal $attempt ${[1, 4, 10, cached ? 10 : 20, 31, 90031, 90038, cached ? 90038 : 90051, 90091].map((t) => start + t).join(' ')}';
  return [
    'Import 9123 ms',
    ...counts,
    'SQLite bytes 123456',
    'Reopen and read Home n=5 $typical',
    guide,
    '$queries $aggregate',
    'Search us 1 0 490000 10000',
    snapshot(1, 1, 0),
    'Search us 2 500000 499999 2',
    snapshot(2, 1, 500000),
    for (var i = 3; i <= 100; i++) ...[
      'Search us $i ${i * 600000} 99000 1000',
      snapshot(i, 1, i * 600000),
    ],
    'Refresh 2701 ms',
    guide,
    '$queries median=100.00 p95=100.00 max=2667.51 ms',
    'Search started during refresh n=2 median=100.00 p95=2667.51 max=2667.51 ms',
    'Snapshot invalidations 2',
    'Publications us 1 5 150000 500000 950000 1000000 2600000 2701000',
    'Writer us 1 none 1 2 4 5',
    'Writer us 2 passive 190040 190050 190080 190100 190100 490100 491000 492000',
    'Writer us 3 passive 960000 970000 975000 985000 985000 985000 989999 990000',
    'Writer us 4 passive 2600000 2610000 2610000 2610001 2610001 2650000 2650000 2690000',
    'Search us 1 0 99999 1',
    snapshot(1, 1, 0),
    'Search us 2 100000 800000 800000 1067500 10',
    snapshot(2, 1, 100000),
    snapshot(2, 2, 900000),
    snapshot(2, 3, 1700000),
    for (var i = 3; i <= 100; i++) ...[
      'Search us $i ${i * 1000000} 99000 1000',
      snapshot(i, 1, i * 1000000),
    ],
    'Post-refresh search series',
    guide,
    '$queries $typical',
    for (var i = 1; i <= 100; i++) ...[
      'Search us $i ${i * 100000} 99000 1000',
      snapshot(i, 1, i * 100000),
    ],
    if (cached)
      'Cached reader kib=16384 attempts=302 startup_us=570 shutdown_us=240',
    ...counts,
    'Process peak RSS bytes 1048576',
    '',
  ].join('\r\n');
}

void main() {
  const cached = ['--cached-search-samples'];
  Matcher failsWith(String message) => throwsA(
    isA<StateError>().having((error) => error.message, 'message', message),
  );

  test('uses typed scale causes without inspecting raw exception text', () {
    expect(scaleCause(SearchFailure.finished), 'search-S106');
    expect(scaleCause(DatabaseFailure.busy), 'database-busy');
    expect(scaleCause(ScaleCheck.snapshotTimings), 'check-snapshotTimings');
    expect(scaleCause(const FileSystemException('MARKER')), 'filesystem');
    expect(scaleCause(StateError('database-busy MARKER')), 'unknown');
    expect(
      scaleCauses,
      hasLength(
        SearchFailure.values.length +
            DatabaseFailure.values.length +
            ScaleCheck.values.length +
            2,
      ),
    );
  });

  test('recognises precise and legacy scale page failures without raw text', () async {
    for (final (check, code) in [
      (ScaleCheck.searchPage, 'check-searchPage'),
      (ScaleCheck.searchMalformed, 'check-searchMalformed'),
      (ScaleCheck.searchPostRefreshTitle, 'check-searchPostRefreshTitle'),
      (ScaleCheck.searchAccessDenied, 'check-searchAccessDenied'),
      (ScaleCheck.searchReplacementRejected, 'check-searchReplacementRejected'),
    ]) {
      expect(scaleCause(check), code);
      final diagnostics = ScaleDiagnostics();
      await diagnostics.read(
        Stream.value(
          utf8.encode(
            'scale-phase refresh\nscale-cause $code\nscale-cause check-home MARKER\n',
          ),
        ),
      );
      expect(
        () => diagnostics.check(['--search-samples'], 1, timedOut: false),
        failsWith('Scale standard phase=refresh exit cause=$code'),
      );
    }
  });

  test('reports only exact phase and cause markers on a failed exit', () async {
    final diagnostics = ScaleDiagnostics();
    await diagnostics.read(
      Stream.fromIterable([
        utf8.encode('scale-phase baseline\r\nscale-phase ref'),
        utf8.encode('resh\r\nscale-cause search-S106\r\n'),
        [255, ...utf8.encode('MARKER\nscale-phase home MARKER\n')],
        utf8.encode('scale-cause database-busy MARKER\n'),
      ]),
    );
    diagnostics.check(cached, 0, timedOut: false);
    expect(
      () => diagnostics.check(cached, -1, timedOut: false),
      failsWith('Scale cached phase=refresh exit cause=search-S106'),
    );
    expect(
      () => diagnostics.check(cached, 0, timedOut: true),
      failsWith('Scale cached phase=refresh timeout'),
    );
  });

  test(
    'a crash without a recognised cause keeps its last known phase',
    () async {
      final diagnostics = ScaleDiagnostics();
      await diagnostics.read(
        Stream.value(
          utf8.encode('scale-phase readerShutdown\nscale-cause MARKER\n'),
        ),
      );
      expect(
        () => diagnostics.check(cached, 1, timedOut: false),
        failsWith('Scale cached phase=readerShutdown exit cause=unknown'),
      );
    },
  );

  test(
    'Windows cleanup preserves the failing phase unless release fails',
    () async {
      for (final seriesFails in [true, false]) {
        for (final releaseFails in [false, true]) {
          final markers = <String>[];
          var retired = false;
          void stage(ScalePhase phase) =>
              markers.add('scale-phase ${phase.name}');
          Object? failure;
          try {
            await runWindowsSeries(
              () async {
                stage(ScalePhase.refresh);
                if (seriesFails) throw SearchFailure.finished;
              },
              () async {
                await Future<void>.microtask(() => retired = true);
                if (releaseFails) throw DatabaseFailure.storage;
              },
              stage,
            );
          } catch (error) {
            failure = error;
            markers.add('scale-cause ${scaleCause(error)}');
          }
          expect(retired, isTrue);
          if (!seriesFails && !releaseFails) {
            expect(failure, isNull);
            expect(markers.last, 'scale-phase readerShutdown');
            continue;
          }
          final diagnostics = ScaleDiagnostics();
          await diagnostics.read(Stream.value(utf8.encode(markers.join('\n'))));
          expect(
            () => diagnostics.check(
              const ['--windows-search-samples'],
              1,
              timedOut: false,
            ),
            failsWith(
              releaseFails
                  ? 'Scale windows phase=readerShutdown exit cause=database-storage'
                  : 'Scale windows phase=refresh exit cause=search-S106',
            ),
          );
        }
      }
    },
  );

  const comparison = '''
100000 600000 900000 1
0 2
10 20 30 40 50 500050
500060 500070 500080 500090 500100 500125
1 1
5 10 12 15 30 45 500046
2 1
1 2 3 4 700000 700011
3 2
100 110 130 150
599900 599910 650000 650020
100000 400000 950000 0 2000
0 1
10 100 200 300 310 800310
1 2
25 30 31 32 33 34 35 36 37 38 39 40 51 52 53 54 55 60
399900 399910 399911 399912 399913 399914 399915 399916 399917 399918 399919 399920 419997 419998 419999 420000 420000 420006
100000 100 230 0 16384
0 3
1 2 3 4 32 40
40 41 42 43 45 56
70 80 81 82 99 111
1 1
5 8 10 11 12 13 14 15 16 17 18 28 59 60 62 65 66 69
''';
  test('compares independent readers and keeps END out of close time', () {
    final report = verifyComparison(comparison.replaceAll('\n', '\r\n'));
    expect(
      report,
      contains('Close comparison movies=100000 publication_us=600000 stale=1'),
    );
    expect(
      report,
      contains(
        'Close search n=2 started_before_publish=2 max_end_us=10 max_close_us=500000 peak_start_us=50',
      ),
    );
    expect(report, contains('Slow close file start_us=45 close_us=500001'));
    expect(
      report,
      contains(
        'Close memory n=1 started_before_publish=0 max_end_us=699996 max_close_us=11 peak_start_us=700000',
      ),
    );
    expect(report, contains('Slow close fresh start_us=310 close_us=800000'));
    expect('Slow close'.allMatches(report), hasLength(2));
  });

  test('accounts for the entire publication independently per reader', () {
    final report = verifyComparison(comparison);
    for (final role in ['search', 'file', 'memory']) {
      final rows = RegExp('Stage $role [a-z]+ during_us=([0-9]+)')
          .allMatches(report);
      expect(rows, hasLength(8));
      expect(rows.fold<int>(0, (n, m) => n + int.parse(m[1]!)), 600000);
    }
    expect(
      report,
      contains('Stage search initial during_us=10 max_us=10 peak_start_us=0'),
    );
    expect(
      report,
      contains(
        'Stage search close during_us=500025 max_us=500000 peak_start_us=50',
      ),
    );
    expect(
      report,
      contains(
        'Stage search tail during_us=99875 max_us=99875 peak_start_us=500125',
      ),
    );
    expect(
      report,
      contains(
        'Stage memory end during_us=599996 max_us=699996 peak_start_us=4',
      ),
    );
    expect(
      report,
      contains('Stage memory close during_us=0 max_us=11 peak_start_us=700000'),
    );
    expect(
      report,
      contains('Stage memory gap during_us=0 max_us=0 peak_start_us=0'),
    );
  });

  test('distinguishes a slow setup from gaps and a late final worker', () {
    final report = verifyComparison(
      comparison.replaceFirst(
        '1 1\n5 10 12 15 30 45 500046',
        '1 3\n5 10 12 15 30 45 65\n75 90 91 90000 90001 90003 90006\n'
            '650006 650021 650030 650040 650080 650100 800000',
      ),
    );
    expect(
      report,
      contains('Stage file open during_us=20 max_us=15 peak_start_us=75'),
    );
    expect(
      report,
      contains(
        'Stage file setup during_us=89915 max_us=89910 peak_start_us=90',
      ),
    );
    expect(
      report,
      contains('Stage file query during_us=16 max_us=40 peak_start_us=650040'),
    );
    expect(
      report,
      contains(
        'Stage file gap during_us=510004 max_us=560000 peak_start_us=90006',
      ),
    );
    expect(
      report,
      contains('Stage file tail during_us=0 max_us=0 peak_start_us=0'),
    );
  });

  test('compares BEGIN through END independently of open, setup and close', () {
    final report = verifyComparison(comparison);
    expect(
      report,
      contains(
        'Transaction file n=1 started_before_publish=1 during_us=33 max_us=33 peak_start_us=12',
      ),
    );
    expect(
      report,
      contains(
        'Transaction persistent n=2 started_before_publish=2 during_us=150 max_us=50120 peak_start_us=599900',
      ),
    );
    expect(
      report,
      contains('Stage file setup during_us=5 max_us=5 peak_start_us=10'),
    );
    expect(
      report,
      contains(
        'Stage persistent begin during_us=20 max_us=10 peak_start_us=100',
      ),
    );
    expect(
      report,
      contains(
        'Stage persistent query during_us=110 max_us=50090 peak_start_us=599910',
      ),
    );
    expect(
      report,
      contains('Stage persistent end during_us=20 max_us=20 peak_start_us=130'),
    );
    expect(report, isNot(contains('Close persistent')));
    final rows = RegExp('Stage persistent [a-z]+ during_us=([0-9]+)')
        .allMatches(report);
    expect(rows, hasLength(6));
    expect(rows.fold<int>(0, (n, m) => n + int.parse(m[1]!)), 600000);
  });

  test(
    'a file open can overlap publication while its transaction misses it',
    () {
      final report = verifyComparison(
        comparison.replaceFirst(
          '5 10 12 15 30 45 500046',
          '5 600000 600001 600002 600010 600016 600017',
        ),
      );
      expect(
        report,
        contains(
          'Transaction file n=1 started_before_publish=0 during_us=0 max_us=15 peak_start_us=600001',
        ),
      );
    },
  );

  test(
    'keeps fresh close and warm grant cleanup in separate worker totals',
    () {
      final report = verifyComparison(comparison);
      expect(
        report,
        contains(
          'Search comparison movies=100000 publication_us=400000 stale=0',
        ),
      );
      expect(
        report,
        contains(
          'Worker fresh n=1 started_before_publish=1 during_us=399990 max_us=800300 peak_start_us=10',
        ),
      );
      expect(
        report,
        contains(
          'Worker warm n=2 started_before_publish=2 during_us=135 max_us=20106 peak_start_us=399900',
        ),
      );
      expect(
        report,
        contains(
          'Stage warm setup during_us=15 max_us=10 peak_start_us=399900',
        ),
      );
      expect(
        report,
        contains(
          'Stage warm query during_us=115 max_us=20090 peak_start_us=399910',
        ),
      );
      expect(
        report,
        contains(
          'Stage warm release during_us=5 max_us=6 peak_start_us=420000',
        ),
      );
      expect(report, isNot(contains('Close warm')));
      for (final role in ['fresh', 'warm']) {
        final rows = RegExp('Stage $role [a-z]+ during_us=([0-9]+)')
            .allMatches(report);
        expect(rows, hasLength(role == 'warm' ? 6 : 8));
        expect(rows.fold<int>(0, (n, m) => n + int.parse(m[1]!)), 400000);
      }
    },
  );

  test('attributes protected work to statements and clips shared time to publication', () {
    final report = verifyComparison(comparison);
    expect(
      report,
      contains(
        'Search comparison movies=100000 publication_us=400000 stale=0 warm_cache_kib=2000',
      ),
    );
    expect(
      report,
      contains(
        'Query warm visibility prepare during_us=2 fresh_close_us=1 max_us=1 peak_start_us=30 peak_fresh_close_us=0 '
        'longest_query_us=1 longest_query_fresh_close_us=1',
      ),
    );
    expect(
      report,
      contains(
        'Query warm movies select during_us=91 fresh_close_us=80 max_us=20077 peak_start_us=399920 peak_fresh_close_us=80 '
        'longest_query_us=20077 longest_query_fresh_close_us=80',
      ),
    );
    expect(
      report,
      contains(
        'Query warm movies finish during_us=1 fresh_close_us=0 max_us=1 peak_start_us=51 peak_fresh_close_us=0',
      ),
    );
    for (final (name, query, shared, longest) in [
      ('warm', 115, 90, 20090),
      ('warm16', 58, 19, 58),
    ]) {
      final rows = RegExp(
        'Query $name [a-z]+ [a-z]+ during_us=([0-9]+) fresh_close_us=([0-9]+) '
        '.*longest_query_us=([0-9]+)',
      ).allMatches(report);
      expect(rows, hasLength(15));
      expect(rows.fold<int>(0, (n, m) => n + int.parse(m[1]!)), query);
      expect(rows.fold<int>(0, (n, m) => n + int.parse(m[2]!)), shared);
      expect(rows.fold<int>(0, (n, m) => n + int.parse(m[3]!)), longest);
    }
  });

  test('sums disjoint closes on the cache trial clock alone', () {
    final report = verifyComparison(comparison);
    expect(
      report,
      contains(
        'Cache comparison movies=100000 publication_us=100 stale=0 warm_cache_kib=16384',
      ),
    );
    expect(
      report,
      contains(
        'Query warm16 movies select during_us=31 fresh_close_us=19 max_us=31 peak_start_us=28 peak_fresh_close_us=19',
      ),
    );
    expect(
      report,
      contains('Stage fresh16 close during_us=20 max_us=12 peak_start_us=99'),
    );
    expect(
      report,
      contains('Stage warm16 query during_us=58 max_us=58 peak_start_us=8'),
    );
    expect(
      () => verifyComparison(
        comparison.substring(0, comparison.indexOf('100000 100 230')),
      ),
      throwsStateError,
    );
  });

  test('incomplete, mistimed or untrusted control rows fail closed', () {
    final second = comparison.indexOf('100000 400000');
    expect(
      () => verifyComparison(comparison.substring(0, second)),
      throwsStateError,
    );
    for (final (before, after) in [
      ('400000 950000 0', '400000 950000 2'),
      ('310 800310', '310 950001'),
      ('54 55 60', '54 55 54'),
      (
        '25 30 31 32 33 34 35 36 37 38 39 40 51 52 53 54 55 60',
        List.filled(18, 25).join(' '),
      ),
      ('25 30 31', '25 30'),
      ('399920 419997', '399920 399919'),
      ('399920 419997', '399920 420001'),
      ('399920 419997', '399920 private'),
      ('399920 419997', '399920 0000419997'),
      ('950000 0 2000', '950000 0 16384'),
      ('950000 0 2000', '950000 0 0'),
      ('230 0 16384', '230 0 2000'),
      ('230 0 16384', '230 0'),
      ('28 59 60', '28 59 58'),
      ('28 59 60', '28 59 60 60'),
      ('65 66 69', '65 66 private'),
      ('399900 399910', '59 399910'),
      ('420006', '950001'),
      ('420006', 'private'),
      ('420006', '420006\nunexpected'),
      ('100000 ', '10000 '),
      ('600000 900000', '0 900000'),
      ('600000 900000', '900001 900000'),
      ('900000 1', '900000 2'),
      ('\n0 2\n', '\n0 1\n'),
      ('\n1 1\n', '\n2 1\n'),
      ('\n2 1\n', '\n2 0\n'),
      ('\n2 1\n', '\n2 513\n'),
      ('10 20 30', '10 30 20'),
      ('500060 ', '500049 '),
      (
        '5 10 12 15 30 45 500046',
        '600000 600001 600002 600003 600004 600005 600006',
      ),
      ('700000 700011', '700000 900001'),
      ('700000 700011', '700011'),
      ('10 12 15', '10 9 15'),
      ('10 12 15', '10 16 15'),
      ('10 12 15', '10 15'),
      ('12 15 30 45', '45 45 45 45'),
      ('\n3 2\n', '\n2 2\n'),
      ('\n3 2\n', '\n3 0\n'),
      ('\n3 2\n', '\n3 513\n'),
      ('100 110 130 150', '100 110 130 120'),
      ('100 110 130 150', '100 100 100 100'),
      ('100 110 130 150', '100 110 130 150 160'),
      ('3 2\n100 110 130 150\n599900 599910 650000 650020\n', ''),
      ('3 2\n100 110 130 150\n599900 599910', '3 1\n600000 600001'),
      ('599900 599910', '149 599910'),
      ('650020', '900001'),
      ('650020', 'private'),
      ('650020', '650020\nunexpected'),
      ('700011', 'private'),
      ('700011', '700011\nunexpected'),
    ]) {
      final changed = comparison.replaceFirst(before, after);
      expect(changed, isNot(comparison));
      expect(() => verifyComparison(changed), throwsStateError, reason: before);
    }
  });

  test(
    'Windows session trial requires its own shutdown and all 300 inputs',
    () {
      final windows = _report(cached: true).replaceFirst(
        'Cached reader kib=16384 attempts=302 startup_us=570 shutdown_us=240',
        'Windows reader shutdown_us=210',
      );
      final result = verifyReport(windows, windows: true);
      expect(result, contains('Windows reader shutdown_us=210'));
      expect(
        result,
        contains('Windows storage search exceeded 500 ms during refresh'),
      );
      expect(result, contains('Searches over 500 ms baseline 1/100'));
      expect(result, contains('Searches over 500 ms refresh 1/100'));
      expect(result, contains('Searches over 500 ms post-refresh 0/100'));
      expect(() => verifyReport(windows), throwsStateError);
      expect(() => verifyReport(windows, cached: true), throwsStateError);
      for (final invalid in [
        _report(),
        _report(cached: true),
        windows.replaceFirst('shutdown_us=210', 'shutdown_us=0'),
        windows.replaceFirst('1 4 10 10 31', '1 4 10 20 31'),
        windows.replaceFirst('90038 90038', '90038 90051'),
        windows.replaceFirst('Search us 2 ', 'Search us 3 '),
      ]) {
        expect(invalid, isNot(windows));
        expect(() => verifyReport(invalid, windows: true), throwsStateError);
      }
    },
  );

  test('cached trial counts every original input and both retries', () {
    final cached = _report(cached: true);
    final result = verifyReport(cached, cached: true);
    expect(
      result,
      contains(
        'Cached reader kib=16384 attempts=302 startup_us=570 shutdown_us=240',
      ),
    );
    expect(result, contains('Searches over 500 ms baseline 1/100'));
    expect(result, contains('Searches over 500 ms refresh 1/100'));
    expect(result, contains('Searches over 500 ms post-refresh 0/100'));
    expect(
      result,
      contains(
        '::warning::Cached storage search exceeded 500 ms during refresh',
      ),
    );
    expect(result, contains('Slow snapshot refresh ordinal=2 attempt=3 '));
    expect(() => verifyReport(cached), throwsStateError);
    expect(() => verifyReport(_report(), cached: true), throwsStateError);
    for (final (before, after) in [
      ('kib=16384', 'kib=2000'),
      ('attempts=302', 'attempts=300'),
      ('startup_us=570', 'startup_us=0'),
      ('shutdown_us=240', 'shutdown_us=private'),
      ('shutdown_us=240', 'shutdown_us=0'),
      ('10 10 31', '10 20 31'),
      ('90038 90038', '90038 90051'),
    ]) {
      final changed = cached.replaceFirst(before, after);
      expect(changed, isNot(cached));
      expect(() => verifyReport(changed, cached: true), throwsStateError);
    }
  });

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
      expect(result, isNot(contains('Snapshot us ')));
      expect(
        result,
        contains(
          'Slow snapshot baseline ordinal=2 attempt=1 '
          'before_us=1 grants_us=3 dispatch_us=6 open_us=10 setup_us=11 '
          'query_us=90000 end_us=7 close_us=13 reply_us=40 after_us=409908',
        ),
      );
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
      for (var i = 1; i <= 3; i++) {
        expect(result, contains('Slow snapshot refresh ordinal=2 attempt=$i '));
      }
      expect(result, contains('Searches over 500 ms refresh 1/100'));
      expect(
        result,
        contains('::warning::Storage search exceeded 500 ms during refresh'),
      );
    },
  );

  test('isolates open, query and reply stalls across invalidations', () {
    final result = verifyReport(
      _report()
          .replaceFirst(
            '100020 100031 190031 190038 190051 190091',
            '700020 700031 790031 790038 790051 790091',
          )
          .replaceFirst(
            '990031 990038 990051 990091',
            '1590031 1590038 1590051 1590091',
          )
          .replaceFirst('1790091', '2390091'),
    );
    final attempts = result
        .split('\n')
        .where((line) => line.startsWith('Slow snapshot refresh'))
        .toList();
    expect(attempts, hasLength(3));
    expect(attempts[0], contains('open_us=600010'));
    expect(attempts[1], contains('query_us=690000'));
    expect(attempts[2], contains('reply_us=600040'));
    expect(result, contains('total_us=2667510'));
  });

  test('separates read transaction end from database close', () {
    final result = verifyReport(
      _report()
          .replaceFirst('190038 190051 190091', '790038 790051 790091')
          .replaceFirst('990051 990091', '1590051 1590091'),
    );
    final attempts = result
        .split('\n')
        .where((line) => line.startsWith('Slow snapshot refresh'))
        .toList();
    expect(attempts[0], contains('end_us=600007 close_us=13'));
    expect(attempts[1], contains('end_us=7 close_us=600013'));
    expect(result, contains('total_us=2667510'));
  });

  test('clips writer phases to the same close and post-reply intervals', () {
    for (final cached in [false, true]) {
      final result = verifyReport(_report(cached: cached), cached: cached);
      expect(result, contains('Writer 1 commit_us=1 close_us=1\n'));
      expect(
        result,
        contains(
          'Writer 2 commit_us=10 drain_us=20 passive_us=300000 close_us=1000\n',
        ),
      );
      expect(
        result,
        contains(
          'Writer 3 commit_us=10000 drain_us=10000 passive_us=0 close_us=1\n',
        ),
      );
      expect(result, isNot(contains('Writer us ')));
      const first = 'Writer overlap ordinal=2 attempt=1 writer=2';
      expect(
        result,
        cached
            ? isNot(contains('$first stage=commit'))
            : contains('$first stage=commit close_us=10 after_us=0'),
      );
      expect(result, contains('$first stage=drain close_us=0 after_us=9'));
      expect(
        result,
        contains('$first stage=passive close_us=0 after_us=300000'),
      );
      expect(result, contains('$first stage=close close_us=0 after_us=1000'));
      expect(
        result,
        contains(
          'Writer overlap ordinal=2 attempt=3 writer=4 stage=close close_us=0 after_us=40000',
        ),
      );
    }
  });

  test('accounts for post-refresh misses separately from overlap', () {
    final result = verifyReport(
      _report()
          .replaceFirst(
            'Search us 100 10000000 99000',
            'Search us 100 10000000 700000',
          )
          .replaceFirst(
            'n=100 median=100.00 p95=100.00 max=100.00 ms\r\nSearch us 1 100000',
            'n=100 median=100.00 p95=100.00 max=701.00 ms\r\nSearch us 1 100000',
          ),
    );
    expect(result, contains('Searches over 500 ms refresh 1/100'));
    expect(result, contains('Searches over 500 ms post-refresh 1/100'));
    expect(
      result,
      contains('Slow search post-refresh ordinal=100 class=4 concurrent=0'),
    );
  });

  test('a fully in-budget series has no warning', () {
    final result = verifyReport(_report().replaceFirst('499999 2', '499999 1'));
    expect(result, contains('Searches over 500 ms baseline 0/100'));
    expect(result, isNot(contains('exceeded 500 ms during baseline')));
  });

  test('rejects dropped, reordered, malformed or inconsistent timings before output', () {
    final report = _report();
    for (final (before, after) in [
      ('Writer us 1 none 1 2 4 5\r\n', ''),
      ('Writer us 1 none 1 2 4 5', 'Writer us 1 none 1 2 4 6'),
      ('Writer us 2 passive 190040', 'Writer us 2 passive 149999'),
      ('Writer us 3', 'Writer us 2'),
      ('Writer us 2 passive', 'Writer us 2 drain'),
      (
        '2 passive 190040 190050 190080 190100 190100 490100',
        '2 none 190040 190050',
      ),
      (
        '4 passive 2600000 2610000 2610000 2610001 2610001 2650000',
        '4 none 2600000 2610000',
      ),
      (
        '3 passive 960000 970000 975000 985000 985000 985000',
        '3 drain 960000 970000 975000 985000',
      ),
      ('190100 490100 ', ''),
      ('Writer us 2 passive', 'Writer us 2 private'),
      ('190100 490100 491000', '190100 490100 490099'),
      ('190100 490100', '190100 private'),
      ('190100 490100', '190100'),
      ('Search us 1 0 490000 10000\r\n', ''),
      ('Search us 2', 'Search us 3'),
      ('Snapshot us 1 1 1 4 10 20', 'Snapshot us 1 1 1 4 20'),
      ('Snapshot us 2 2', 'Snapshot us 2 1'),
      ('Snapshot us 2 3', 'Snapshot us 2 3 private'),
      ('Snapshot us 2 2 900001', 'Snapshot us 2 2 899999'),
      ('Snapshot us 2 2 900001 900004', 'Snapshot us 2 2 900008 900004'),
      ('990051 990091', '990051 1700001'),
      ('190038 190051', '190052 190051'),
      ('190038 190051', '190051'),
      ('Post-refresh search series', 'Refresh 1 ms'),
      ('Search us 100 10000000 99000 1000\r\n', ''),
      ('Search us 100 10000000 99000', 'Search us 100 10000000 90000 9000'),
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
