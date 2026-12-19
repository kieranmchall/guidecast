import 'package:player_core/player_core.dart';
import 'package:player_mpv/src/subtitle_identity.dart';
import 'package:test/test.dart';

void main() {
  test('unknown and weak representations cannot match across sessions', () {
    for (final tags in <List<String>?>[
      null,
      [],
      [''],
      ['""'],
      ['version'],
      ['W/"version"'],
      ['"a"', '"b"'],
      ['"a"b"'],
      ['"a b"'],
      ['"${'a' * 257}"'],
    ]) {
      expect(EmbeddedSubtitles.identify(StreamFormat.mp4, 30, tags), isNull);
    }
    const tags = ['"stable"'];
    expect(EmbeddedSubtitles.identify(StreamFormat.mp4, -1, tags), isNull);
    expect(EmbeddedSubtitles.identify(StreamFormat.hls, 30, tags), isNull);
  });

  test('stable file and track are both required for the same opaque key', () {
    const original = ['"private-fixture"'];
    final file = EmbeddedSubtitles.identify(StreamFormat.mp4, 30, original)!;
    expect(file.confirm(StreamFormat.mp4, 30, original), same(file));
    for (final later in <List<String>?>[
      null,
      ['W/"private-fixture"'],
      ['"replacement"'],
      ['"private-fixture"', '"replacement"'],
    ]) {
      expect(file.confirm(StreamFormat.mp4, 30, later), isNull);
    }
    expect(file.confirm(StreamFormat.mp4, 31, original), isNull);
    final key = file.fingerprint(1)!;
    final digest = 'b' * 64;
    final attached = file.fingerprint(1, external: digest);
    expect(attached, isNot(key));
    expect(file.fingerprint(2, external: digest), attached);
    expect(file.fingerprint(1, external: 'c' * 64), isNot(attached));
    expect(key, matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(file.fingerprint(null), isNull);
    expect(file.fingerprint(0), isNull);
    expect(file.fingerprint(2), isNot(key));
    expect(
      EmbeddedSubtitles.identify(
        StreamFormat.mp4,
        30,
        original,
      )!.fingerprint(1),
      key,
    );
    for (final other in [
      EmbeddedSubtitles.identify(StreamFormat.mp4, 30, ['"alternate"']),
      EmbeddedSubtitles.identify(StreamFormat.mp4, 31, original),
      EmbeddedSubtitles.identify(StreamFormat.mkv, 30, original),
    ]) {
      expect(other!.fingerprint(1), isNot(key));
      expect(other.fingerprint(1, external: digest), isNot(attached));
    }
  });
}
