import 'package:playback_domain/playback_domain.dart';
import 'package:test/test.dart';

void main() {
  test('only supported containers and canonical IDs can play', () {
    for (final ext in ['mp4', 'MKV', ' MP4 ']) {
      expect(OnDemandTarget('42', 'Title', format: ext).supported, isTrue);
    }
    for (final ext in [null, '', 'ts', 'mp4/extra', 'mkv?param']) {
      expect(OnDemandTarget('42', 'Title', format: ext).supported, isFalse);
    }
    expect(
      const OnDemandTarget('..', 'Title', format: 'mp4').supported,
      isFalse,
    );
  });
}
