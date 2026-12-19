import 'dart:io';

import 'package:player_mpv/playback_activity.dart';
import 'package:test/test.dart';

void main() {
  if (!Platform.isMacOS) {
    test('other platforms do not load a Mac idle activity', () {
      expect(preventIdleSleep(), isNull);
    });
    return;
  }
  test(
    'the Mac player exports both idle activity symbols',
    checkActivityLinkage,
  );
  test('the Mac bridge owns and releases only the two idle requests', () async {
    final root = await Directory.systemTemp.createTemp('guidecast_activity_');
    addTearDown(() => root.delete(recursive: true));
    final exe = '${root.path}/activity';
    final build = await Process.run('clang', [
      '-fobjc-arc',
      '-UNDEBUG',
      '-framework',
      'Foundation',
      'test/playback_activity.m',
      '-o',
      exe,
    ]);
    expect(build.exitCode, 0, reason: 'Compile the synthetic activity probe');
    final result = await Process.run(exe, const []);
    expect(result.exitCode, 0, reason: 'Check idle options and ownership');
  });
}
