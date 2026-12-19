import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart' show AppLifecycleState;

typedef WindowStep = ({Duration elapsed, AppLifecycleState state});

// Only disposable CI desktops or an explicit opt-in may open test windows.
bool get captureWindows =>
    Platform.isMacOS &&
    (Platform.environment['GITHUB_ACTIONS'] == 'true' &&
            Platform.environment['RUNNER_ENVIRONMENT'] == 'github-hosted' ||
        const bool.fromEnvironment('GUIDECAST_TEST_WINDOWS'));

// Mirror the pinned FlutterEngine.mm notifications in a one-window process.
// Key-window events are observations, never lifecycle commands. Preserve
// duplicate states so that Flutter itself handles coalescing and transitions.
List<WindowStep> windowSteps(List<String> records) {
  var active = true, visible = true, previous = 0;
  final steps = <WindowStep>[];
  if (records.length > 96) throw StateError('Incomplete window trace');
  for (final row in records) {
    final parts = row.split(' ');
    if (parts.length != 6 ||
        parts.skip(2).any((bit) => bit != '0' && bit != '1')) {
      throw StateError('Invalid window sample');
    }
    final ms = int.tryParse(parts.first);
    if (ms == null || ms < previous || ms > 20000) {
      throw StateError('Invalid window clock');
    }
    previous = ms;
    switch (parts[1]) {
      case 'before':
      case 'returned':
      case 'end':
      case 'key':
      case 'blur':
      case 'visibility':
      case 'entered':
      case 'exited':
        continue;
      case 'activate':
        active = true;
        visible = true; // The probe never minimizes or closes its window.
      case 'resign':
        active = false;
      case 'occlusion':
        visible = parts[4] == '1';
      default:
        throw StateError('Unknown window event');
    }
    steps.add((
      elapsed: Duration(milliseconds: ms),
      state: !visible
          ? AppLifecycleState.hidden
          : active
          ? AppLifecycleState.resumed
          : AppLifecycleState.inactive,
    ));
  }
  return steps;
}

Future<List<WindowStep>> captureWindowSteps() async {
  final folder = await Directory.systemTemp.createTemp('guidecast-window-');
  try {
    final exe = '${folder.path}/window';
    final build = await Process.run('/usr/bin/clang', [
      '-fobjc-arc',
      '-framework',
      'Cocoa',
      'test/visibility_macos.m',
      '-o',
      exe,
    ]);
    if (build.exitCode != 0) throw StateError('AppKit probe failed to compile');
    final process = await Process.start(exe, const []);
    final output = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .toList();
    final errors = process.stderr.drain<void>();
    final result = await process.exitCode.timeout(
      const Duration(seconds: 24),
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        throw StateError('AppKit probe timed out');
      },
    );
    final rows = await output;
    await errors;
    if (result == 77) {
      stdout.writeln('AppKit session unavailable. Native checks unverified.');
      return [];
    }
    if (result != 0 || rows.isEmpty || !rows.last.contains(' end ')) {
      throw StateError('Incomplete AppKit probe');
    }
    final steps = windowSteps(rows);
    // Only the bounded label, clock, active, key and visibility bits leave CI.
    for (final row in rows) {
      stdout.writeln('AppKit $row');
    }
    return steps;
  } finally {
    await folder.delete(recursive: true);
  }
}
