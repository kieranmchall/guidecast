import 'dart:io';

import 'package:player_mpv/media_controls.dart';
import 'package:test/test.dart';

void main() {
  if (!Platform.isMacOS) {
    test('no host registration on unsupported platforms', () {
      expect(
        connectMediaControls((
          playback: (_) => fail('unexpected playback'),
          seek: (_, _) => fail('unexpected seek'),
          skip: (_) => fail('unexpected skip'),
        )),
        isNull,
      );
    });
    return;
  }

  test('all production Mac symbols link without acquiring media keys', () {
    checkMediaControlLinkage();
  });

  test(
    'Mac remote transport registers, switches capability and releases',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'guidecast-remote-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/remote-probe';
      final build = await Process.run('clang', [
        '-fobjc-arc',
        '-framework',
        'AppKit',
        '-framework',
        'MediaPlayer',
        'test/media_controls.m',
        '-o',
        path,
      ]);
      expect(
        build.exitCode,
        0,
        reason: 'Compile the MediaPlayer synthetic probe',
      );
      final result = await Process.run(path, const []);
      expect(
        result.exitCode,
        0,
        reason: 'Require exact remote commands and cleanup',
      );
    },
  );
}
