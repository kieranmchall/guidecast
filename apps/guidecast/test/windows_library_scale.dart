// Run from the workspace root with the pinned SDK and locked dependencies.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;

Future<void> main() async {
  stdout.writeln('Running the synthetic AOT library benchmark');
  final report = await _aot(
    'apps/guidecast/test/library_scale_benchmark',
    const ['--search-samples'],
  );
  stdout.writeln('Synthetic AOT SQLite storage and use cases only');
  stdout.write(verifyReport(report));

  // Build and run separately so controls cannot compete with the 300 searches.
  final comparison = await _aot(
    'packages/shared/database/database_sqlite/test/close_comparison',
    const [],
  );
  stdout.write(verifyComparison(comparison));
}

Future<String> _aot(String target, List<String> arguments) async {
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
    return await runChecked(binary, arguments, const Duration(minutes: 5));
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
    final output = child.stdout.transform(utf8.decoder).join();
    final errors = child.stderr.drain<void>();
    final status = await child.exitCode.timeout(
      budget,
      onTimeout: () async {
        child.kill(ProcessSignal.sigkill);
        await child.exitCode;
        return -1;
      },
    );
    await errors;
    final report = await output;
    if (status != 0) {
      throw StateError('Scale check failed or exceeded its budget');
    }
    return report;
  } finally {
    await scratch.delete(recursive: true);
  }
}

// The shared benchmark checks content, ordering, access and refresh. Also
// require the full fixture, all three read series and actual refresh overlap here.
// Release only the expected numeric measurements into the CI log.
String verifyReport(String report) {
  final output = StringBuffer();
  final lines = const LineSplitter().convert(report).iterator;
  Never reject() =>
      throw StateError('Missing or unexpected library scale evidence');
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
    var published = 0;
    if (refresh) {
      final marks = take(
        r'Publications us (\d{1,9}(?: \d{1,9}){7})',
      )[1]!.split(' ').map(int.parse);
      for (final mark in marks) {
        if (mark == 0 || mark < published || mark ~/ 1000 > refreshMs) reject();
        published = mark;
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
        if (total > 500000) {
          output.writeln(
            'Slow snapshot $phase ordinal=${i + 1} attempt=${j + 1} '
            'before_us=${stages[0]} grants_us=${stages[1]} dispatch_us=${stages[2]} '
            'open_us=${stages[3]} setup_us=${stages[4]} query_us=${stages[5]} '
            'end_us=${stages[6]} close_us=${stages[7]} '
            'reply_us=${stages[8]} after_us=${stages[9]}',
          );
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
      output.writeln('::warning::Storage search exceeded 500 ms during $phase');
    }
  }

  take(r'Import [1-9]\d* ms');
  counts();
  take(r'SQLite bytes [1-9]\d*');
  take('Reopen and read Home n=5 $timing');
  series('baseline');
  series('refresh');
  series('post-refresh');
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
  if (lines.moveNext()) throw StateError('Unexpected comparison evidence');
  return controls + searches;
}

String _publication(Iterator<String> lines, {required bool searches}) {
  Never reject() => throw StateError('Invalid SQLite comparison');
  List<int> row(int fields) {
    if (!lines.moveNext() || lines.current.length > 80) reject();
    final parts = lines.current.split(' ');
    if (parts.length != fields ||
        parts.any((n) => !RegExp(r'^\d{1,9}$').hasMatch(n)))
      reject();
    return parts.map(int.parse).toList();
  }

  final [size, publication, end, stale] = row(4);
  if (size != 100000 || publication == 0 || end < publication || stale > 1)
    reject();
  final label = searches ? 'Search' : 'Close';
  final output = StringBuffer()
    ..writeln(
      '$label comparison movies=$size publication_us=$publication stale=$stale',
    );
  final roles = searches
      ? const ['fresh', 'warm']
      : const ['search', 'file', 'memory', 'persistent'];
  for (final (role, name) in roles.indexed) {
    final [tag, count] = row(2);
    if (tag != role || count < 1 || count > 512) reject();
    final persistent = name == 'persistent';
    final stages = switch (name) {
      'persistent' => const ['begin', 'query', 'end'],
      'warm' => const ['setup', 'query', 'release'],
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
        'persistent' || 'warm' => 4,
        _ => 6,
      });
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
      if (persistent || name == 'warm') continue;
      final [_, _, _, _, ended, closed] = marks;
      if (ended < publication) overlap++;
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
  bool _seen = false;

  void add(int from, int to, int publication) {
    during += min(to, publication) - min(from, publication);
    if (!_seen || to - from > peak) {
      _seen = true;
      peak = to - from;
      start = from;
    }
  }
}
