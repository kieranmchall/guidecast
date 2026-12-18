import 'package:playback_domain/subtitle_matching.dart';
import 'package:test/test.dart';

// Offline experiment for #141. IDs are invented and scoped to their source.
final class _Metadata {
  const _Metadata(
    this.title, {
    this.movieId,
    this.episodeId,
    this.alternate,
    this.year,
    this.series,
    this.number,
    this.episodeTitle,
    this.language = 'en',
    this.release,
    this.fps,
  });

  final String title, language;
  final String? movieId, episodeId, alternate, series, episodeTitle, release;
  final (int, int)? number;
  final int? year, fps;

  String? get id => episodeId ?? movieId;
  bool get isEpisode =>
      episodeId != null ||
      series != null ||
      number != null ||
      episodeTitle != null;

  SubtitleMetadata get metadata => SubtitleMetadata(
    isEpisode ? SubtitleMedia.episode : SubtitleMedia.movie,
    title,
    language: language,
    feedLabel: 'Feed',
    movieId: _source(movieId),
    episodeId: _source(episodeId),
    seriesId: _source(series),
    number: number,
    episodeTitle: episodeTitle,
    alternate: alternate,
    year: year,
    release: release,
    framesPerSecond: fps?.toDouble(),
  );

  static SubtitleId? _source(String? key) {
    if (key == null) return null;
    final parts = key.split(':');
    return SubtitleId(SubtitleSource.values.byName(parts.first), parts.last);
  }
}

const _original = _Metadata('Luma 7Q', movieId: 'imdb:m1', year: 1983);
const _remake = _Metadata('Luma 7Q', movieId: 'imdb:m2', year: 2023);
const _disc = _Metadata(
  'Kivo 9X',
  movieId: 'tmdb:m1',
  release: 'disc',
  fps: 24,
);
const _fast = _Metadata('Kivo 9X', movieId: 'tmdb:m1', release: 'web', fps: 25);
const _web = _Metadata('Kivo 9X', movieId: 'tmdb:m1', release: 'web', fps: 24);
const _french = _Metadata('Kivo 9X', movieId: 'tmdb:m1', language: 'fr');
const _series = 'tmdb:s1';
const _first = _Metadata(
  'Velo 4K9',
  series: _series,
  number: (1, 1),
  episodeId: 'imdb:e1',
  episodeTitle: 'Arc A7',
);
const _next = _Metadata(
  'Velo 4K9',
  series: _series,
  number: (1, 2),
  episodeId: 'imdb:e2',
  episodeTitle: 'Arc B7',
);
const _otherSpecial = _Metadata(
  'Velo 4K9',
  series: _series,
  number: (0, 1),
  episodeId: 'imdb:e4',
  episodeTitle: 'Arc Y7',
);
const _special = _Metadata(
  'Velo 4K9',
  series: _series,
  number: (0, 2),
  episodeId: 'imdb:e3',
  episodeTitle: 'Arc X7',
);

String _clean(String title) => cleanSubtitleTitle(title, feedLabel: 'Feed');

void main() {
  // All strategies receive the same candidate order. Only the tests see the target.
  const catalogue = [
    _original,
    _remake,
    _french,
    _disc,
    _fast,
    _web,
    _first,
    _next,
    _otherSpecial,
    _special,
  ];

  // Only the baselines receive a prefiltered list. The real ranker must
  // enforce language and media type itself on the mixed catalogue.
  final metadata = [for (final file in catalogue) file.metadata];
  ({List<_Metadata> files, bool likely}) stagedSearch(_Metadata query) {
    final matches = rankSubtitles(query.metadata, metadata);
    return (
      files: [for (final match in matches) catalogue[match.sourceIndex]],
      likely: matches.isNotEmpty && matches.first.likely,
    );
  }

  List<_Metadata> candidates(_Metadata query) => catalogue
      .where(
        (file) =>
            file.language == query.language &&
            file.isEpisode == query.isEpisode,
      )
      .toList();

  void compare(
    String name,
    _Metadata query,
    _Metadata target,
    (int, int, int, int, int) expected, {
    bool likely = false,
  }) {
    final files = candidates(query);
    final staged = stagedSearch(query);
    int rank(Iterable<_Metadata> results) {
      if (results.isEmpty) return 0;
      final index = results.toList().indexOf(target);
      return index < 0 ? -1 : index + 1;
    }

    final ranks = (
      rank(files.where((file) => file.title == query.title)),
      rank(files.where((file) => _clean(file.title) == _clean(query.title))),
      rank(files.where((file) => query.id != null && file.id == query.id)),
      rank(
        files.where(
          (file) =>
              query.series != null &&
              file.series == query.series &&
              file.number == query.number,
        ),
      ),
      rank(staged.files),
    );
    test('$name ranks $ranks, likely ${staged.likely}', () {
      expect(ranks, expected);
      expect(staged.likely, likely);
      if (query.isEpisode) expect(staged.files, [target]);
    });
  }

  compare(
    'remake by ID',
    const _Metadata('Luma 7Q', movieId: 'imdb:m2'),
    _remake,
    (2, 2, 1, 0, 1),
    likely: true,
  );
  compare(
    'noisy remake by year',
    const _Metadata('[Feed] Luma 7Q [4K]', year: 2023),
    _remake,
    (0, 2, 0, 0, 1),
  );
  compare(
    'alternate title',
    const _Metadata('Lumo 7Q', alternate: 'Luma 7Q', year: 1983),
    _original,
    (0, 0, 0, 0, 1),
  );
  compare('unknown year', const _Metadata('Luma 7Q'), _remake, (2, 2, 0, 0, 2));
  compare(
    'release and fps',
    const _Metadata('Kivo 9X', movieId: 'tmdb:m1', release: 'web', fps: 24),
    _web,
    (3, 3, 3, 0, 1),
    likely: true,
  );
  compare(
    'unresolved cut',
    const _Metadata('Kivo 9X', movieId: 'tmdb:m1'),
    _web,
    (3, 3, 3, 0, 3),
  );
  compare(
    'preferred language',
    const _Metadata('Kivo 9X', movieId: 'tmdb:m1', language: 'fr'),
    _french,
    (1, 1, 1, 0, 1),
    likely: true,
  );
  compare('episode ID only', const _Metadata('', episodeId: 'imdb:e2'), _next, (
    0,
    0,
    1,
    0,
    1,
  ), likely: true);
  compare(
    'series and number',
    const _Metadata('Velo 4K9', series: _series, number: (1, 2)),
    _next,
    (2, 2, 0, 1, 1),
  );
  compare(
    'renumbered special',
    const _Metadata(
      'Velo 4K9',
      series: _series,
      number: (0, 1),
      episodeTitle: 'Arc X7',
    ),
    _special,
    (4, 4, 0, -1, 1),
  );

  compare(
    'movie title contradicts exact ID',
    const _Metadata('Kivo 9X', movieId: 'imdb:m2', release: 'web', fps: 24),
    _web,
    (3, 3, -1, 0, 1),
  );
  compare(
    'movie ID from another source',
    const _Metadata('Luma 7Q', movieId: 'tmdb:m8', year: 2023),
    _remake,
    (2, 2, 0, 0, 1),
  );
  compare(
    'episode and series IDs from other sources',
    const _Metadata(
      'Velo 4K9',
      episodeId: 'tmdb:e1',
      series: 'imdb:s3',
      number: (1, 2),
      episodeTitle: 'Arc B7',
    ),
    _next,
    (2, 2, 0, 0, 1),
  );

  compare(
    'exact episode with unverified series ID',
    const _Metadata(
      'Velo 4K9',
      episodeId: 'imdb:e2',
      series: 'imdb:s3',
      number: (1, 2),
    ),
    _next,
    (2, 2, 1, 0, 1),
  );

  test('no fallback to a different episode, season, series or remake', () {
    for (final query in const [
      _Metadata('', movieId: 'imdb:m1', episodeId: 'imdb:e2'),
      _Metadata('Velo 4K9', series: _series, number: (1, 3)),
      _Metadata('Velo 4K9', series: _series, number: (2, 1)),
      _Metadata('Velo 4K9', series: 'tmdb:s2', number: (1, 1)),
      _Metadata(
        'Velo 4K9',
        series: _series,
        number: (1, 2),
        episodeId: 'imdb:e1',
      ),
      _Metadata(
        'Velo 4K9',
        series: _series,
        number: (1, 1),
        episodeTitle: 'Arc B7',
      ),
      _Metadata('Velo 4K9', series: _series),
      _Metadata('Luma 7Q', movieId: 'imdb:m1', year: 2023),
      _Metadata('Luma 7Q', movieId: 'imdb:m9', year: 2023),
      _Metadata('Vexa Q3', movieId: 'imdb:m2'),
      _Metadata('Luma 7Q', language: 'de'),
      _Metadata(''),
    ]) {
      final result = stagedSearch(query);
      expect(result.files, isEmpty);
      expect(result.likely, isFalse);
    }
  });
}
