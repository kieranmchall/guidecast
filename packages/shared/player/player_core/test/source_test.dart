import 'package:player_core/player_core.dart';
import 'package:test/test.dart';

void main() {
  test('source diagnostics are independent of the private address', () {
    final source = MediaSource(
      Uri.parse('https://example.invalid/?token=synthetic'),
      StreamFormat.hls,
    );
    expect(source.toString(), '[private media]');
  });
}
