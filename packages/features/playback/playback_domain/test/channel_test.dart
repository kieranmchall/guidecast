import 'package:playback_domain/playback_domain.dart';
import 'package:test/test.dart';

void main() {
  test('only a local identity can select a live channel', () {
    expect(LiveChannel('channel_1').id, 'channel_1');
    for (final id in ['', '..', '../1', '1?token=2', '1%2f2', 'a' * 129]) {
      expect(() => LiveChannel(id), throwsFormatException);
    }
  });
}
