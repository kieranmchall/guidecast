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
    final report = await runChecked(
      binary,
      const [],
      const Duration(minutes: 5),
    );
    verifyReport(report);
    stdout.writeln('Synthetic AOT SQLite storage and use cases only');
    stdout.write(report);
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
// require the full fixture, both read series and actual refresh overlap here.
// Release only the expected numeric measurements into the CI log.
void verifyReport(String report) {
  const counts = [
    'live 20000',
    'movies 100000',
    'series 20000',
    'programmes 1000000',
  ];
  const timing = r'median=\d+\.\d+ p95=\d+\.\d+ max=\d+\.\d+ ms';
  const reads = [
    'Visible two-hour station window n=100 $timing',
    'First search page including access checks n=100 $timing',
  ];
  const expected = [
    r'Import [1-9]\d* ms',
    ...counts,
    r'SQLite bytes [1-9]\d*',
    'Reopen and read Home n=5 $timing',
    ...reads,
    r'Refresh [1-9]\d* ms',
    ...reads,
    'Search started during refresh n=([1-9][0-9]?|100) $timing',
    r'Snapshot invalidations [0-4]',
    ...counts,
    r'Process peak RSS bytes [1-9]\d*',
  ];
  final lines = const LineSplitter().convert(report);
  if (lines.length != expected.length ||
      !Iterable<int>.generate(expected.length)
          .every((i) => RegExp('^${expected[i]}\$').hasMatch(lines[i]))) {
    throw StateError('Missing or unexpected library scale evidence');
  }
}
