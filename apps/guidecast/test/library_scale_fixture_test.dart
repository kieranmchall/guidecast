import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'library_scale_fixture.dart';

void main() {
  test('release harness only accepts an opted-in completed seed', () {
    final root = Directory.systemTemp.createTempSync('guidecast_fixture_');
    addTearDown(() => root.deleteSync(recursive: true));
    const mode = 'synthetic-only';
    final unrelated = File('${root.path}/library.sqlite')
      ..writeAsStringSync('keep');
    expect(scaleFixture(root, mode), isNull);
    final seed = File('${root.path}/$scaleFileName')..createSync();
    expect(scaleFixture(root, mode), isNull);
    File('${root.path}/$scaleReadyName').createSync();
    expect(scaleFixture(root, null), isNull);
    expect(scaleFixture(root, 'other'), isNull);
    expect(scaleFixture(root, mode)?.path, seed.path);
    if (!Platform.isWindows) {
      final sidecar = Link('${seed.path}-wal')..createSync(unrelated.path);
      expect(scaleFixture(root, mode), isNull);
      sidecar.deleteSync();
      seed.deleteSync();
      Link(seed.path).createSync(unrelated.path);
      expect(scaleFixture(root, mode), isNull);
    }
    expect(unrelated.readAsStringSync(), 'keep');
  });
}
