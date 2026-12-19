import 'package:playback_domain/playback_domain.dart';
import 'package:test/test.dart';

void main() {
  test('only a whole year or a valid release date supplies a movie year', () {
    expect(movieReleaseYear('1982'), 1982);
    expect(movieReleaseYear('2024-02-29'), 2024);
    for (final bad in [
      null,
      '',
      '0',
      '0000',
      '0123',
      '202',
      '12345',
      ' 2024',
      '2024\n',
      '2023-02-29',
      '2024-04-31',
      '2024-00-01',
      '2024-13-01',
      '2024-01-00',
      '2024-1-01',
      '2024/01/02',
      '2024-01-01T12:00Z',
      '2024 [HD]',
      'note 2024',
      '2024?token',
      '2024/path',
    ]) {
      expect(movieReleaseYear(bad), isNull);
    }
  });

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
