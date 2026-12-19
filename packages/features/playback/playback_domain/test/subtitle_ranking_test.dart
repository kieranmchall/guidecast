import 'package:playback_domain/subtitle_matching.dart';
import 'package:test/test.dart';

const _movie = SubtitleMedia.movie;
const _episode = SubtitleMedia.episode;
const _id = SubtitleId(SubtitleSource.imdb, 'a1');
const _otherSource = SubtitleId(SubtitleSource.tmdb, 'a1');
const _wrong = SubtitleId(SubtitleSource.imdb, 'a2');
const _series = SubtitleId(SubtitleSource.tmdb, 's1');

void main() {
  test('cleanup preserves distinctive names, years and unrecognised tags', () {
    expect(
      cleanSubtitleTitle(
        ' [Station]  Velo  4K9  [HD] [2160p]',
        feedLabel: 'station',
      ),
      'velo 4k9',
    );
    expect(
      cleanSubtitleTitle('Station | Velo 1983 [UHD]', feedLabel: 'Station'),
      'velo 1983',
    );
    expect(
      cleanSubtitleTitle('[Station] Velo [Cut B]'),
      '[station] velo [cut b]',
    );
    expect(cleanSubtitleTitle('HD Story 4K'), 'hd story 4k');
  });

  test(
    'the ranker enforces language, locale and media even for an exact ID',
    () {
      const query = SubtitleMetadata(
        _movie,
        'A',
        movieId: _id,
        language: 'pt-BR',
      );
      const files = [
        SubtitleMetadata(_movie, 'A', movieId: _id, language: 'pt'),
        SubtitleMetadata(_movie, 'A', movieId: _id, language: 'pt-PT'),
        SubtitleMetadata(_episode, 'A', episodeId: _id, language: 'pt-BR'),
        SubtitleMetadata(_movie, 'A', movieId: _id, language: 'PT-br'),
      ];
      final result = rankSubtitles(query, files).single;
      expect(result.sourceIndex, 3);
      expect(result.likely, isTrue);
    },
  );

  test(
    'wrong media fields, incomplete identity and malformed keys fail closed',
    () {
      const valid = SubtitleMetadata(_movie, 'A', language: 'en');
      for (final invalid in const [
        SubtitleMetadata(_movie, 'A', language: 'en', seriesId: _series),
        SubtitleMetadata(
          _episode,
          'A',
          language: 'en',
          movieId: _id,
          number: (1, 1),
        ),
        SubtitleMetadata(_episode, 'A', language: 'en', seriesId: _series),
        SubtitleMetadata(_episode, 'A', language: 'en', number: (-1, 2)),
        SubtitleMetadata(_episode, 'A', language: 'en', number: (1, 0)),
        SubtitleMetadata(_movie, 'A', language: ''),
        SubtitleMetadata(_movie, 'A', language: 'en', year: 0),
        SubtitleMetadata(
          _movie,
          'A',
          language: 'en',
          movieId: SubtitleId(SubtitleSource.imdb, ''),
        ),
        SubtitleMetadata(
          _movie,
          'A',
          language: 'en',
          movieId: SubtitleId(SubtitleSource.tmdb, 'x:y'),
        ),
      ]) {
        expect(rankSubtitles(invalid, [invalid, valid]), isEmpty);
        expect(rankSubtitles(valid, [invalid]), isEmpty);
      }
    },
  );

  test('a known conflicting identity cannot win on release and frame rate', () {
    const query = SubtitleMetadata(
      _movie,
      'A',
      language: 'en',
      movieId: _id,
      year: 2025,
      release: 'disc',
      framesPerSecond: 24,
    );
    const files = [
      SubtitleMetadata(
        _movie,
        'A',
        language: 'en',
        movieId: _wrong,
        year: 2025,
        release: 'disc',
        framesPerSecond: 24,
      ),
      SubtitleMetadata(
        _movie,
        'B',
        language: 'en',
        movieId: _id,
        year: 2025,
        release: 'disc',
        framesPerSecond: 24,
      ),
      SubtitleMetadata(
        _movie,
        'A',
        language: 'en',
        movieId: _id,
        year: 1985,
        release: 'disc',
        framesPerSecond: 24,
      ),
      SubtitleMetadata(
        _movie,
        'A',
        language: 'en',
        movieId: _otherSource,
        year: 2025,
        release: 'disc',
        framesPerSecond: 24,
      ),
    ];
    final result = rankSubtitles(query, files).single;
    expect(result.sourceIndex, 3);
    expect(result.stage, SubtitleStage.title);
    expect(result.review, SubtitleReview.unverifiedItem);
  });

  test('stronger identity takes precedence over a tempting title fallback', () {
    const query = SubtitleMetadata(
      _movie,
      'A',
      language: 'en',
      movieId: _id,
      release: 'web',
    );
    const files = [
      SubtitleMetadata(_movie, 'A', language: 'en', release: 'web'),
      SubtitleMetadata(
        _movie,
        'A',
        language: 'en',
        movieId: _id,
        release: 'disc',
      ),
    ];
    final match = rankSubtitles(query, files).single;
    expect(match.sourceIndex, 1);
    expect(match.stage, SubtitleStage.itemId);
    expect(match.review, SubtitleReview.release);
  });

  test('a known remake year outranks an unknown year with better timing', () {
    const query = SubtitleMetadata(
      _movie,
      'A',
      language: 'en',
      year: 2025,
      framesPerSecond: 24,
    );
    const files = [
      SubtitleMetadata(_movie, 'A', language: 'en', framesPerSecond: 24),
      SubtitleMetadata(_movie, 'A', language: 'en', year: 2025),
    ];
    final result = rankSubtitles(query, files);
    expect(result.map((match) => match.sourceIndex), [1, 0]);
    expect(result.any((match) => match.likely), isFalse);
  });

  test('missing or incompatible version clues prevent a likely label', () {
    const file = SubtitleMetadata(_movie, 'A', language: 'en', movieId: _id);
    for (final (query, reason) in const [
      (
        SubtitleMetadata(_movie, 'A', language: 'en', movieId: _id, year: 2025),
        SubtitleReview.unverifiedYear,
      ),
      (
        SubtitleMetadata(
          _movie,
          'A',
          language: 'en',
          movieId: _id,
          release: 'web',
        ),
        SubtitleReview.release,
      ),
      (
        SubtitleMetadata(
          _movie,
          'A',
          language: 'en',
          movieId: _id,
          framesPerSecond: 23.976,
        ),
        SubtitleReview.frameRate,
      ),
      (
        SubtitleMetadata(
          _movie,
          'A',
          language: 'en',
          movieId: _id,
          framesPerSecond: double.nan,
        ),
        SubtitleReview.frameRate,
      ),
      (
        SubtitleMetadata(
          _movie,
          'A',
          language: 'en',
          movieId: _id,
          framesPerSecond: 0,
        ),
        SubtitleReview.frameRate,
      ),
    ]) {
      expect(rankSubtitles(query, const [file]).single.review, reason);
    }
  });

  test(
    'fractional rate distinguishes variants, keeping all exact alternatives',
    () {
      const query = SubtitleMetadata(
        _movie,
        'A',
        language: 'en',
        movieId: _id,
        release: 'Web',
        framesPerSecond: 24000 / 1001,
      );
      const files = [
        SubtitleMetadata(
          _movie,
          'A',
          language: 'en',
          movieId: _id,
          release: 'web',
          framesPerSecond: 24,
        ),
        SubtitleMetadata(
          _movie,
          'A',
          language: 'en',
          movieId: _id,
          release: 'Web',
          framesPerSecond: 23.976,
        ),
        SubtitleMetadata(
          _movie,
          'A',
          language: 'en',
          movieId: _id,
          release: 'Disc',
          framesPerSecond: 23.976,
        ),
      ];
      final result = rankSubtitles(query, files);
      expect(result.map((entry) => entry.sourceIndex), [1, 0, 2]);
      expect(result.map((entry) => entry.review), [
        null,
        SubtitleReview.frameRate,
        SubtitleReview.release,
      ]);
      expect(result.clear, throwsUnsupportedError);
    },
  );

  test('indistinguishable cuts retain order and require explicit review', () {
    const query = SubtitleMetadata(_movie, 'A', language: 'en', movieId: _id);
    const captions = SubtitleMetadata(
      _movie,
      'A',
      language: 'en',
      movieId: _id,
      hearingImpaired: true,
    );
    for (final files in const [
      [captions, query, query],
      [query, captions, query],
    ]) {
      final result = rankSubtitles(query, files);
      expect(result.map((entry) => entry.sourceIndex), [0, 1, 2]);
      expect(
        result.every((entry) => entry.review == SubtitleReview.tie),
        isTrue,
      );
    }
  });

  test(
    'an exact episode cannot override a series, title or number conflict',
    () {
      const query = SubtitleMetadata(
        _episode,
        'A',
        language: 'en',
        seriesId: _series,
        episodeId: _id,
        number: (1, 2),
        episodeTitle: 'Last',
      );
      const files = [
        SubtitleMetadata(
          _episode,
          'A',
          language: 'en',
          episodeId: _id,
          number: (1, 1),
          episodeTitle: 'Last',
        ),
        SubtitleMetadata(
          _episode,
          'A',
          language: 'en',
          episodeId: _id,
          number: (1, 2),
          episodeTitle: 'First',
        ),
        SubtitleMetadata(
          _episode,
          'A',
          language: 'en',
          episodeId: _id,
          number: (1, 2),
          episodeTitle: 'Last',
          seriesId: SubtitleId(SubtitleSource.tmdb, 's2'),
        ),
        SubtitleMetadata(
          _episode,
          'A',
          language: 'en',
          episodeId: _id,
          number: (1, 2),
          episodeTitle: 'Last',
        ),
      ];
      final result = rankSubtitles(query, files).single;
      expect(result.sourceIndex, 3);
      expect(result.review, SubtitleReview.unverifiedSeries);
    },
  );

  test('series and number outrank text alone without confirming identity', () {
    const query = SubtitleMetadata(
      _episode,
      'A',
      language: 'en',
      seriesId: _series,
      number: (1, 1),
    );
    const files = [
      SubtitleMetadata(_episode, 'A', language: 'en', number: (1, 1)),
      query,
    ];
    final result = rankSubtitles(query, files).single;
    expect(result.sourceIndex, 1);
    expect(result.stage, SubtitleStage.seriesAndNumber);
    expect(result.likely, isFalse);
  });

  test('renumbered specials require agreement on series and episode title', () {
    const query = SubtitleMetadata(
      _episode,
      'A',
      language: 'en',
      seriesId: _series,
      number: (0, 1),
      episodeTitle: 'Special',
      episodeId: _id,
    );
    const files = [
      SubtitleMetadata(
        _episode,
        'A',
        language: 'en',
        number: (0, 2),
        episodeTitle: 'Special',
      ),
      SubtitleMetadata(
        _episode,
        'A',
        language: 'en',
        number: (0, 2),
        seriesId: _series,
        episodeTitle: '',
      ),
      SubtitleMetadata(
        _episode,
        'A',
        language: 'en',
        number: (1, 2),
        seriesId: _series,
        episodeTitle: 'Special',
      ),
      SubtitleMetadata(
        _episode,
        'A',
        language: 'en',
        number: (0, 2),
        seriesId: _series,
        episodeTitle: 'Special',
        episodeId: _wrong,
      ),
      SubtitleMetadata(
        _episode,
        'A',
        language: 'en',
        number: (0, 2),
        seriesId: _series,
        episodeTitle: 'SPECIAL',
        episodeId: _id,
      ),
    ];
    final result = rankSubtitles(query, files).single;
    expect(result.sourceIndex, 4);
    expect(result.stage, SubtitleStage.renumberedSpecial);
    expect(result.review, SubtitleReview.renumberedSpecial);
  });
}
