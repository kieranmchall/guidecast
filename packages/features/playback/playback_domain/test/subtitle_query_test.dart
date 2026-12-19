import 'package:playback_domain/subtitle_matching.dart';
import 'package:test/test.dart';

const id = SubtitleId(SubtitleSource.tmdb, 'M7');
const movie = SubtitleMetadata(
  SubtitleMedia.movie,
  'Arc 9X',
  language: 'en',
  movieId: id,
  year: 2024,
  alternate: 'Echo',
  release: 'Cut 3',
);
const episode = SubtitleMetadata(
  SubtitleMedia.episode,
  'Luma',
  language: 'fr',
  seriesId: id,
  episodeId: SubtitleId(SubtitleSource.tmdb, 'E2'),
  episodeTitle: 'Echo',
  number: (0, 2),
);
void main() {
  test('never forward links, paths, control characters or invalid inputs', () {
    for (final value in [
      'file:clip',
      'folder/clip',
      'clip?key=9',
      'clip\n7',
      'x' * 181,
      'www.invalid',
      '<tag>',
    ]) {
      expect(subtitleText(value), isEmpty);
      expect(
        () => subtitleQuery(initial: movie, title: value, language: 'en'),
        throwsA(SubtitleSearchProblem.title),
      );
    }
    expect(
      () => subtitleQuery(initial: movie, title: 'Arc', language: 'en 3'),
      throwsA(SubtitleSearchProblem.language),
    );
    expect(
      () => subtitleQuery(
        initial: movie,
        title: 'Arc',
        language: 'en',
        year: '-1',
      ),
      throwsA(SubtitleSearchProblem.year),
    );
    expect(
      () => subtitleQuery(
        initial: episode,
        title: 'Luma',
        language: 'en',
        episode: '2',
      ),
      throwsA(SubtitleSearchProblem.episode),
    );
  });
  test(
    'correcting a remake year or movie title clears all old identity hints',
    () {
      for (final (title, year) in [('Arc 9X', '1982'), ('Echo', '2024')]) {
        final q = subtitleQuery(
          initial: movie,
          title: title,
          language: ' pt-BR ',
          year: year,
        );
        expect(q.language, 'pt-br');
        expect(q.movieId, isNull);
        expect(q.alternate, isNull);
        expect(q.release, isNull);
      }
    },
  );
  test(
    'corrected special uses the series identity but never the old episode ID',
    () {
      final q = subtitleQuery(
        initial: episode,
        title: 'Luma',
        language: 'fr',
        season: '0',
        episode: '3',
        episodeTitle: 'Echo',
      );
      expect(q.seriesId, id);
      expect(q.number, (0, 3));
      expect(q.episodeId, isNull);
    },
  );
}
