// Run from the workspace root with the pinned SDK and locked dependencies.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main() async {
  final build = await (Directory('build')..createSync()).createTemp('scale_');
  try {
    final suffix = Platform.isWindows ? '.exe' : '';
    final sdk = File(Platform.resolvedExecutable).parent;
    stdout.writeln('Building the synthetic AOT library benchmark');
    await runChecked('${sdk.path}/dart$suffix', [
      'build',
      'cli',
      '--target=apps/guidecast/test/library_scale_benchmark.dart',
      '--output=${build.absolute.path}',
      '--verbosity=error',
    ], const Duration(minutes: 3));
    final binary =
        '${build.absolute.path}/bundle/bin/library_scale_benchmark$suffix';
    stdout.writeln('Running the synthetic AOT library benchmark');
    final report = await runChecked(binary, const [
      '--search-samples',
    ], const Duration(minutes: 5));
    final evidence = verifyReport(report);
    stdout.writeln('Synthetic AOT SQLite storage and use cases only');
    stdout.write(evidence);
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
