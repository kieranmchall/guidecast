// Run from the workspace root with the pinned SDK and locked dependencies.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max, min;

import 'library_scale_diagnostics.dart';

Future<void> main() async {
  stdout.writeln('Running the synthetic AOT library benchmark');
  await _aot('apps/guidecast/test/library_scale_benchmark', (run) async {
    final report = await run(const ['--search-samples']);
    stdout.writeln('Synthetic AOT SQLite one-shot control');
    stdout.write(verifyReport(report));

    // Run separately on a fresh file. Do not pool samples or retry a miss.
    final cached = await run(const ['--cached-search-samples']);
    stdout.writeln('Synthetic AOT comparison with one pre-opened reader');
    stdout.write(verifyReport(cached, cached: true));

    final windows = await run(const ['--windows-search-samples']);
    stdout.writeln('Windows session reader including first request startup');
    stdout.write(verifyReport(windows, windows: true));
  });

  // Keep the original independent controls outside all three full workloads.
  await _aot('packages/shared/database/database_sqlite/test/close_comparison', (
    run,
  ) async {
    stdout.write(verifyComparison(await run(const [])));
  });
}

Future<void> _aot(
  String target,
  Future<void> Function(Future<String> Function(List<String>) run) check,
) async {
  final build = await (Directory('build')..createSync()).createTemp('scale_');
  try {
    final suffix = Platform.isWindows ? '.exe' : '';
    final sdk = File(Platform.resolvedExecutable).parent;
    await runChecked('${sdk.path}/dart$suffix', [
      'build',
      'cli',
      '--target=$target.dart',
      '--output=${build.absolute.path}',
      '--verbosity=error',
    ], const Duration(minutes: 3));
    final binary =
        '${build.absolute.path}/bundle/bin/${target.split('/').last}$suffix';
    await check((args) => runChecked(binary, args, const Duration(minutes: 5)));
  } finally {
    await build.delete(recursive: true);
  }
}

// The benchmark normally removes its database. Give the child its own temp
// root as well, so a timeout or crash cannot leave the database or WAL behind.
Future<String> runChecked(
  String binary,
  List<String> args,
  Duration budget,
) async {
  final scratch = await Directory.systemTemp.createTemp('guidecast_check_');
  try {
    final child = await Process.start(
      binary,
      args,
      environment: {
        for (final key in ['TEMP', 'TMP', 'TMPDIR']) key: scratch.path,
      },
    );
    final output = child.stdout.expand((chunk) => chunk).toList();
    final diagnostics = ScaleDiagnostics();
    final errors = diagnostics.read(child.stderr);
    var timedOut = false;
    final status = await child.exitCode.timeout(
      budget,
      onTimeout: () async {
        timedOut = true;
        child.kill(ProcessSignal.sigkill);
        return child.exitCode;
      },
    );
    await errors;
    final report = await output;
    diagnostics.check(args, status, timedOut: timedOut);
    try {
      return utf8.decode(report);
    } on FormatException {
      throw StateError('Invalid scale report encoding');
    }
  } finally {
    await scratch.delete(recursive: true);
  }
}

// Read progress separately from the strictly validated numeric report.
// Ignore unrelated stderr, including invalid UTF-8 and partial matches.
final class ScaleDiagnostics {
  var _phase = ScalePhase.start;
  var _cause = 'unknown';

  Future<void> read(Stream<List<int>> stderr) async {
    final lines = stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter());
    await for (final line in lines) {
      if (line.length > 64) continue;
      for (final phase in ScalePhase.values) {
        if (line == 'scale-phase ${phase.name}') _phase = phase;
      }
      for (final cause in scaleCauses) {
        if (line == 'scale-cause $cause') _cause = cause;
      }
    }
  }

  void check(List<String> args, int status, {required bool timedOut}) {
    if (!timedOut && status == 0) return;
    final operation = switch (args) {
      ['--cached-search-samples'] => 'cached',
      ['--windows-search-samples'] => 'windows',
      ['--search-samples'] => 'standard',
      [] => 'comparison',
      _ => 'build',
    };
    final reason = timedOut ? 'timeout' : 'exit cause=$_cause';
    throw StateError('Scale $operation phase=${_phase.name} $reason');
  }
}

// The shared benchmark checks content, ordering, access and refresh. Also
// require the full fixture, all three read series and actual refresh overlap here.
// Release only the expected numeric measurements into the CI log.
String verifyReport(
  String report, {
  bool cached = false,
  bool windows = false,
}) {
  var attempts = 0;
  final output = StringBuffer();
  final lines = const LineSplitter().convert(report).iterator;
  Never reject() =>
      throw StateError('Missing or unexpected library scale evidence');
  if (cached && windows) reject();
  RegExpMatch take(String pattern, {bool show = true}) {
    if (!lines.moveNext() || lines.current.length > 180) reject();
    final match = RegExp('^$pattern\$').firstMatch(lines.current);
    if (match == null) reject();
    if (show) output.writeln(lines.current);
    return match;
  }

  void counts() {
    take('live 20000');
    take('movies 100000');
    take('series 20000');
    take('programmes 1000000');
  }

  const timing = r'median=\d+\.\d+ p95=\d+\.\d+ max=\d+\.\d+ ms';
  void series(String phase) {
    final refresh = phase == 'refresh';
    if (phase == 'post-refresh') take('Post-refresh search series');
    final refreshMs = refresh
        ? int.parse(take(r'Refresh ([1-9]\d{0,8}) ms')[1]!)
        : 0;
    take('Visible two-hour station window n=100 $timing');
    final summary = take(
      'First search page including access checks n=100 ($timing)',
    );
    final overlap = refresh
        ? take('Search started during refresh n=([1-9][0-9]?|100) ($timing)')
        : null;
    final concurrent = overlap == null ? 0 : int.parse(overlap[1]!);
    final invalidations = refresh
        ? int.parse(take(r'Snapshot invalidations ([0-4])')[1]!)
        : 0;
    final writers = <(int, String, int, int)>[];
    var published = 0;
    if (refresh) {
      final marks = take(
        r'Publications us (\d{1,9}(?: \d{1,9}){7})',
      )[1]!.split(' ').map(int.parse).toList();
      for (final mark in marks) {
        if (mark == 0 || mark < published || mark ~/ 1000 > refreshMs) reject();
        published = mark;
      }
      // The pinned engine must defer the large movie and guide checkpoints.
      // Even an expired drain must include the PASSIVE attempt.
      for (var i = 0; i < 4; i++) {
        final row = take(
          'Writer us ${i + 1} (none|passive) '
          r'(\d{1,9}(?: \d{1,9}){3}(?: \d{1,9} \d{1,9}){0,2})',
          show: false,
        );
        if ((i == 1 || i == 3) && row[1] != 'passive') reject();
        final times = row[2]!.split(' ').map(int.parse).toList();
        final stages = [
          'commit',
          if (row[1] == 'passive') ...['drain', 'passive'],
          'close',
        ];
        if (times.length != 2 * stages.length) reject();
        var previous = marks[2 * i];
        output.write('Writer ${i + 1}');
        for (final (j, stage) in stages.indexed) {
          final from = times[2 * j], until = times[2 * j + 1];
          if (from < previous || until < from || until > marks[2 * i + 1])
            reject();
          writers.add((i + 1, stage, from, until));
          output.write(' ${stage}_us=${until - from}');
          previous = until;
        }
        output.writeln();
      }
    }

    // The summary rounds to hundredths of a millisecond. Test the threshold
    // against each complete, unrounded input, including every discarded read.
    final samples = <int>[];
    var misses = 0, retries = 0, end = 0;
    for (var i = 0; i < 100; i++) {
      final sample = take(r'Search us (\d{1,9}(?: \d{1,9}){3,7})', show: false);
      final values = sample[1]!.split(' ').map(int.parse).toList();
      final start = values[1];
      if (values.first != i + 1 ||
          start < end ||
          (i < concurrent ? start > published : start < published))
        reject();
      final reads = values.sublist(2, values.length - 1);
      retries += reads.length - 1;
      attempts += reads.length;
      final checks = values.last;
      final total = reads.reduce((a, b) => a + b) + checks;
      end = start + total;
      samples.add(total);
      if (total > 500000) {
        misses++;
        output.writeln(
          'Slow search $phase ordinal=${i + 1} class=${i % 5} '
          'concurrent=${i < concurrent ? 1 : 0} start_us=$start '
          'reads_us=${reads.join(",")} checks_us=$checks total_us=$total',
        );
      }
      // Each attempt has its own complete set of ordered, nested marks.
      // Keep caller-side time outside the worker visible too.
      var from = start;
      for (var j = 0; j < reads.length; j++) {
        final to = from + reads[j];
        final row = take(
          r'Snapshot us (\d{1,3}) ([1-5]) (\d{1,9}(?: \d{1,9}){8})',
          show: false,
        );
        if (int.parse(row[1]!) != i + 1 || int.parse(row[2]!) != j + 1)
          reject();
        final boundaries = [from, ...row[3]!.split(' ').map(int.parse), to];
        final stages = [
          for (var k = 1; k < boundaries.length; k++)
            boundaries[k] - boundaries[k - 1],
        ];
        if (stages.any((value) => value < 0)) reject();
        // Both persistent readers use a transaction per input. The Windows
        // worker starts during the first dispatch, before its first BEGIN.
        if ((cached || windows) && (stages[3] != 0 || stages[7] != 0)) reject();
        if (total > 500000) {
          output.writeln(
            'Slow snapshot $phase ordinal=${i + 1} attempt=${j + 1} '
            'before_us=${stages[0]} grants_us=${stages[1]} dispatch_us=${stages[2]} '
            'open_us=${stages[3]} setup_us=${stages[4]} query_us=${stages[5]} '
            'end_us=${stages[6]} close_us=${stages[7]} '
            'reply_us=${stages[8]} after_us=${stages[9]}',
          );
          for (final (writer, stage, start, end) in writers) {
            int overlap(int k) =>
                max(0, min(end, boundaries[k + 1]) - max(start, boundaries[k]));
            final close = overlap(7), after = overlap(9);
            if (close == 0 && after == 0) continue;
            output.writeln(
              'Writer overlap ordinal=${i + 1} attempt=${j + 1} '
              'writer=$writer stage=$stage close_us=$close after_us=$after',
            );
          }
        }
        from = to;
      }
    }
    if (retries != invalidations ||
        _summary(samples) != summary[1] ||
        (overlap != null && _summary(samples.take(concurrent)) != overlap[2])) {
      reject();
    }
    output.writeln('Searches over 500 ms $phase $misses/100');
    if (misses > 0) {
      final label = windows
          ? 'Windows storage'
          : cached
          ? 'Cached storage'
          : 'Storage';
      output.writeln('::warning::$label search exceeded 500 ms during $phase');
    }
  }

  take(r'Import [1-9]\d* ms');
  counts();
  take(r'SQLite bytes [1-9]\d*');
  take('Reopen and read Home n=5 $timing');
  series('baseline');
  series('refresh');
  series('post-refresh');
  if (cached) {
    take(
      'Cached reader kib=16384 attempts=$attempts '
      r'startup_us=[1-9]\d{0,8} shutdown_us=[1-9]\d{0,8}',
    );
  }
  if (windows) take(r'Windows reader shutdown_us=[1-9]\d{0,8}');
  counts();
  take(r'Process peak RSS bytes [1-9]\d*');
  if (lines.moveNext()) reject();
  return output.toString();
}

// Reconcile all inputs against each nearest-rank aggregate before publishing.
String _summary(Iterable<int> values) {
  final sorted = values.toList()..sort();
  String ms(double p) =>
      (sorted[(sorted.length * p).ceil() - 1] / 1000).toStringAsFixed(2);
  return 'median=${ms(0.5)} p95=${ms(0.95)} max=${ms(1)} ms';
}

// Each comparison has a separate disposable file and publication clock.
// All readers must enter their publication but may finish after it.
String verifyComparison(String report) {
  final lines = const LineSplitter().convert(report).iterator;
  final controls = _publication(lines, searches: false);
  final searches = _publication(lines, searches: true);
  final cached = _publication(lines, searches: true, cached: true);
  if (lines.moveNext()) throw StateError('Unexpected comparison evidence');
  return controls + searches + cached;
}

String _publication(
  Iterator<String> lines, {
  required bool searches,
  bool cached = false,
}) {
  Never reject() => throw StateError('Invalid SQLite comparison');
  List<int> row(int fields) {
    if (!lines.moveNext() || lines.current.length >= 10 * fields) reject();
    final parts = lines.current.split(' ');
    if (parts.length != fields ||
        parts.any((n) => !RegExp(r'^\d{1,9}$').hasMatch(n)))
      reject();
    return parts.map(int.parse).toList();
  }

  final [size, publication, end, stale, ...settings] = row(searches ? 5 : 4);
  if (searches) {
    final kib = settings.single;
    if (cached ? kib != 16384 : kib == 0 || kib >= 16384) reject();
  }
  if (size != 100000 || publication == 0 || end < publication || stale > 1)
    reject();
  final label = cached
      ? 'Cache'
      : searches
      ? 'Search'
      : 'Close';
  final output = StringBuffer()
    ..writeln(
      '$label comparison movies=$size publication_us=$publication stale=$stale'
      '${searches ? ' warm_cache_kib=${settings.single}' : ''}',
    );
  final closes = <(int, int)>[];
  final roles = cached
      ? const ['fresh16', 'warm16']
      : searches
      ? const ['fresh', 'warm']
      : const ['search', 'file', 'memory', 'persistent'];
  for (final (role, name) in roles.indexed) {
    final [tag, count] = row(2);
    if (tag != role || count < 1 || count > 512) reject();
    final persistent = name == 'persistent';
    final warm = searches && role == 1;
    final phases = {
      if (warm)
        for (final section in [
          'visibility',
          'channels',
          'programmes',
          'movies',
          'series',
        ])
          for (final phase in ['prepare', 'select', 'finish'])
            '$section $phase': _StageTime(),
    };
    final longestQuery = <(int, int)>[];
    final stages = switch (name) {
      'persistent' => const ['begin', 'query', 'end'],
      'warm' || 'warm16' => const ['setup', 'query', 'release'],
      _ => const ['open', 'setup', 'query', 'end', 'close'],
    };
    final worker = _StageTime();
    var entered = 0;
    final transaction = _StageTime();
    var began = 0;
    final times = {
      for (final key in ['initial', ...stages, 'gap', 'tail'])
        key: _StageTime(),
    };
    var last = 0, overlap = 0;
    for (var i = 0; i < count; i++) {
      final marks = row(switch (name) {
        'file' => 7,
        'persistent' => 4,
        'warm' || 'warm16' => 3 + phases.length,
        _ => 6,
      });
      if (warm) {
        // The fifteen nested intervals partition query. Fresh closes are
        // ordered, disjoint and already clipped to this publication.
        // Phase maxima may come from different reads. Retain the breakdown
        // of one actual longest query, with the same first-tie rule as Stage.
        final duration = marks[marks.length - 2] - marks[1];
        final longest = i == 0 || duration > times['query']!.peak;
        if (longest) longestQuery.clear();
        var index = 1;
        for (final phase in phases.values) {
          final from = marks[index];
          final to = marks[++index];
          if (to < from) reject();
          var shared = 0;
          for (final (start, stop) in closes) {
            if (start >= to) break;
            shared += max(0, min(stop, to) - max(start, from));
          }
          if (longest) longestQuery.add((to - from, shared));
          phase.add(from, to, publication, shared: shared);
        }
        // Preserve the original setup, query and release boundaries.
        marks.removeRange(2, index);
      }
      if (persistent || name == 'file') {
        // Retain the original file setup interval including BEGIN. Its extra
        // timestamp separately isolates BEGIN through END for both readers.
        final begin = persistent ? marks.first : marks.removeAt(2);
        if (!persistent && (begin < marks[1] || begin > marks[2])) reject();
        final end = persistent ? marks.last : marks[4];
        if (begin >= end) reject();
        if (begin < publication) began++;
        transaction.add(begin, end, publication);
      }
      if (marks.first >= publication && (i == 0 || i != count - 1)) reject();
      for (final (index, mark) in marks.indexed) {
        if (mark < last || mark > end) reject();
        final key = index == 0
            ? (i == 0 ? 'initial' : 'gap')
            : stages[index - 1];
        times[key]!.add(last, mark, publication);
        last = mark;
      }
      if (marks.first == marks.last) reject();
      if (searches) {
        worker.add(marks.first, marks.last, publication);
        if (marks.first < publication) entered++;
      }
      if (persistent || warm) continue;
      final [_, _, _, _, ended, closed] = marks;
      if (ended < publication) {
        overlap++;
        if (searches) closes.add((ended, min(closed, publication)));
      }
      if (closed - ended > 500000) {
        output.writeln(
          'Slow close $name start_us=$ended close_us=${closed - ended}',
        );
      }
    }
    if (last < publication) times['tail']!.add(last, publication, publication);
    if (times.values.fold<int>(0, (sum, t) => sum + t.during) != publication)
      reject();
    if (persistent || name == 'file') {
      output.writeln(
        'Transaction $name n=$count started_before_publish=$began '
        'during_us=${transaction.during} max_us=${transaction.peak} '
        'peak_start_us=${transaction.start}',
      );
    }
    if (searches) {
      output.writeln(
        'Worker $name n=$count started_before_publish=$entered '
        'during_us=${worker.during} max_us=${worker.peak} '
        'peak_start_us=${worker.start}',
      );
    }
    if (times['close'] case final close?) {
      output.writeln(
        'Close $name n=$count started_before_publish=$overlap '
        'max_end_us=${times['end']!.peak} max_close_us=${close.peak} peak_start_us=${close.start}',
      );
    }
    if (warm) {
      if (phases.values.fold<int>(0, (sum, t) => sum + t.during) !=
          times['query']!.during)
        reject();
      var index = 0;
      phases.forEach((phase, time) {
        final (duration, overlap) = longestQuery[index++];
        output.writeln(
          'Query $name $phase during_us=${time.during} fresh_close_us=${time.sharedTotal} '
          'max_us=${time.peak} peak_start_us=${time.start} peak_fresh_close_us=${time.sharedPeak} '
          'longest_query_us=$duration longest_query_fresh_close_us=$overlap',
        );
      });
    }
    times.forEach((stage, time) {
      output.writeln(
        'Stage $name $stage during_us=${time.during} '
        'max_us=${time.peak} peak_start_us=${time.start}',
      );
    });
  }
  return output.toString();
}

// A worker can finish after publication. Keep its entire peak duration but
// count only the intersection with the publication in the time breakdown.
class _StageTime {
  int during = 0, peak = 0, start = 0;
  int sharedTotal = 0, sharedPeak = 0;
  bool _seen = false;

  void add(int from, int to, int publication, {int shared = 0}) {
    sharedTotal += shared;
    during += min(to, publication) - min(from, publication);
    if (!_seen || to - from > peak) {
      _seen = true;
      peak = to - from;
      start = from;
      sharedPeak = shared;
    }
  }
}
