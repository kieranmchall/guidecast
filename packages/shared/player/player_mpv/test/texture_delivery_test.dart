import 'dart:io';

import 'package:test/test.dart';

void main() {
  if (!Platform.isMacOS) return;

  test('Mac texture delivery survives backpressure, resize and stop', () async {
    final directory = await Directory.systemTemp.createTemp(
      'guidecast-texture-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final executable = '${directory.path}/texture-probe';
    final build = await Process.run('clang', [
      '-fobjc-arc',
      '-UNDEBUG',
      for (final framework in [
        'AppKit',
        'CoreFoundation',
        'CoreVideo',
        'OpenGL',
        'IOSurface',
      ]) ...['-framework', framework],
      '-I/opt/homebrew/include',
      '-I/usr/local/include',
      '-L/opt/homebrew/lib',
      '-L/usr/local/lib',
      'test/texture_delivery.m',
      '-lmpv',
      '-o',
      executable,
    ]);
    expect(build.exitCode, 0, reason: 'Compile the Mac texture probe');
    final probe = await Process.start(executable, const []);
    addTearDown(() => probe.kill());
    expect(
      await probe.exitCode.timeout(const Duration(seconds: 20)),
      0,
      reason:
          'Require bounded delivery, accurate consumption and safe teardown',
    );
  });
}
