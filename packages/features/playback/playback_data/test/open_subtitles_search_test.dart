import 'dart:convert';

import 'package:playback_data/open_subtitles_search.dart';
import 'package:playback_domain/subtitle_matching.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';

const _movie = SubtitleMetadata(
  SubtitleMedia.movie,
  'Luma',
  language: 'en',
  year: 2023,
  movieId: SubtitleId(SubtitleSource.tmdb, '15'),
  framesPerSecond: 24000 / 1001,
  release: 'Web',
);
const _episode = SubtitleMetadata(
  SubtitleMedia.episode,
  'Arc',
  language: 'en',
  number: (1, 2),
  episodeTitle: 'Dawn',
  seriesId: SubtitleId(SubtitleSource.tmdb, '21'),
  episodeId: SubtitleId(SubtitleSource.imdb, '12'),
);
const _film = {
  'feature_type': 'Movie',
  'title': 'Luma',
  'year': 2023,
  'imdb_id': 99,
  'tmdb_id': 15,
};
const _show = {
  'feature_type': 'Episode',
  'title': 'Dawn',
  'parent_title': 'Arc',
  'imdb_id': 12,
  'parent_imdb_id': 22,
  'parent_tmdb_id': 21,
  'season_number': 1,
  'episode_number': 2,
};
typedef _Json = Map<String, Object?>;
_Json _row(int id, {_Json detail = _film, _Json extra = const {}}) => {
  'type': 'subtitle',
  'attributes': {
    'language': 'en',
    'feature_details': detail,
    'files': [
      {'file_id': id, 'file_name': '/private/marker.srt'},
    ],
    'url': 'https://private.invalid/marker',
    'release': ' Web ',
    'fps': 23.976,
    'hearing_impaired': true,
    ...extra,
  },
};

void main() {
  final mapper = OpenSubtitlesSearchMapper();
  List<SubtitleFile> decode(
    List<int> bytes, {
    int status = 200,
    SubtitleMetadata query = _movie,
  }) => mapper.decode(
    status,
    bytes,
    query: query,
    echoes: SecretEchoCheck(['marker']),
  );
  List<SubtitleFile> files(
    List<_Json> rows, [
    SubtitleMetadata query = _movie,
  ]) => decode(utf8.encode(jsonEncode({'data': rows})), query: query);
  List<SubtitleMatch> rank(List<SubtitleFile> files, SubtitleMetadata query) =>
      rankSubtitles(query, [for (final file in files) file.metadata]);
  const malformed = SubtitleSearchProblem.malformed;

  test('exact file identity survives indistinguishable labels and ranking', () {
    final found = files([
      _row(1, extra: {'fps': 25}),
      _row(2, detail: {..._film, 'year': 1983}),
      _row(3, detail: {..._film, 'tmdb_id': 16}),
      _row(4, extra: {'language': 'fr'}),
      _row(
        5,
        extra: {
          'files': [
            {'file_id': 5},
            {'file_id': 6},
          ],
        },
      ),
    ]);
    final matches = rank(found, _movie);
    expect(matches.map((m) => mapper.fileId(found[m.sourceIndex])), [5, 6, 1]);
    expect(matches.map((m) => m.review), [
      SubtitleReview.tie,
      SubtitleReview.tie,
      SubtitleReview.frameRate,
    ]);
    final metadata = found.last.metadata;
    expect(metadata.movieId, _movie.movieId);
    expect(metadata.release, 'Web');
    expect(metadata.hearingImpaired, isTrue);
    expect(metadata.framesPerSecond, 23.976);
    expect(metadata.feedLabel, isNull);
    expect(metadata.alternate, isNull);
    expect(found.clear, throwsUnsupportedError);
    expect(
      () => mapper.fileId(SubtitleFile(metadata)),
      throwsA(SubtitleSearchProblem.stale),
    );
    expect(
      () => OpenSubtitlesSearchMapper().fileId(found.last),
      throwsA(SubtitleSearchProblem.stale),
    );
  });

  test('missing clues stay unknown and require review', () {
    final found = files([
      _row(
        1,
        detail: {'feature_type': 'Movie', 'title': 'Luma'},
        extra: {'release': null, 'fps': null, 'hearing_impaired': null},
      ),
    ]);
    final metadata = found.single.metadata;
    expect(metadata.year, isNull);
    expect(metadata.movieId, isNull);
    expect(metadata.release, isNull);
    expect(metadata.framesPerSecond, isNull);
    expect(metadata.hearingImpaired, isNull);
    expect(rank(found, _movie).single.review, SubtitleReview.unverifiedItem);
  });

  test(
    'an adjacent episode, different series or title cannot borrow an exact ID',
    () {
      final found = files([
        _row(1, detail: {..._show, 'episode_number': 1}),
        _row(2, detail: {..._show, 'parent_tmdb_id': 22}),
        _row(3, detail: {..._show, 'title': 'Night'}),
        _row(4, detail: _show),
      ], _episode);
      final match = rank(found, _episode).single;
      expect(match.sourceIndex, 3);
      expect(match.likely, isTrue);
      expect(found.last.metadata.seriesId, _episode.seriesId);
      expect(found.last.metadata.episodeId, _episode.episodeId);
      expect(found.last.metadata.movieId, isNull);
    },
  );

  test('zero fps cannot confirm the timing of an otherwise exact version', () {
    final found = files([
      _row(1, extra: {'fps': 0}),
    ]);
    expect(found.single.metadata.framesPerSecond, isNull);
    expect(rank(found, _movie).single.review, SubtitleReview.frameRate);
  });

  test('an unnumbered episode requires its own exact item query', () {
    const idOnly = SubtitleMetadata(
      SubtitleMedia.episode,
      'Arc',
      language: 'en',
      episodeId: SubtitleId(SubtitleSource.imdb, '12'),
    );
    final found = files([
      _row(
        1,
        detail: {..._show, 'season_number': null, 'episode_number': null},
      ),
      _row(2, detail: {..._show, 'imdb_id': 13}),
      _row(3),
    ], idOnly);
    expect(found.first.metadata.number, isNull);
    expect(rank(found, idOnly).single.sourceIndex, 0);
    expect(rank(found, _episode), isEmpty);
  });

  test('a renumbered special still requires review', () {
    const special = SubtitleMetadata(
      SubtitleMedia.episode,
      'Arc',
      language: 'en',
      number: (0, 1),
      seriesId: SubtitleId(SubtitleSource.tmdb, '21'),
      episodeTitle: 'Dawn',
    );
    final found = files([
      _row(1, detail: {..._show, 'season_number': 0, 'title': 'Night'}),
      _row(2, detail: {..._show, 'season_number': 0}),
    ], special);
    final match = rank(found, special).single;
    expect(match.sourceIndex, 1);
    expect(match.review, SubtitleReview.renumberedSpecial);
  });

  test('empty, malformed and failed replies are distinct and redacted', () {
    expect(files([]), isEmpty);
    for (final (status, problem, code) in [
      (401, SubtitleSearchProblem.expired, 'OS608'),
      (429, SubtitleSearchProblem.quota, 'OS609'),
      (408, SubtitleSearchProblem.timeout, 'OS612'),
      (504, SubtitleSearchProblem.timeout, 'OS612'),
      (403, SubtitleSearchProblem.forbidden, 'OS616'),
      (503, SubtitleSearchProblem.server, 'OS617'),
      (302, SubtitleSearchProblem.redirect, 'OS618'),
      (418, SubtitleSearchProblem.unknown, 'OS699'),
    ]) {
      expect(
        () => decode(utf8.encode('marker'), status: status),
        throwsA(problem),
      );
      expect(problem.code, code);
    }
    expect(malformed.code, 'OS611');
    for (final body in [
      [255],
      [-1],
      [256],
      utf8.encode('{"marker":'),
      utf8.encode('{}'),
      utf8.encode('{"data":[],"error":"marker"}'),
      utf8.encode('{"data":[],"total_count":1}'),
      utf8.encode(r'{"d\u0061ta":[1],"data":[]}'),
      utf8.encode(
        jsonEncode({
          'data': [_row(1)],
        }).replaceFirst('"file_id":1', r'"file_id":2,"file_\u0069d":1'),
      ),
    ]) {
      expect(() => decode(body), throwsA(malformed));
    }
  });

  test('malformed or private metadata rejects the whole page', () {
    for (final bad in [
      _row(1),
      _row(0),
      _row(2, detail: {..._film, 'episode_number': 1}),
      _row(2, detail: {..._show, 'season_number': null}),
      _row(2, detail: {..._show, 'parent_title': null}),
      _row(2, detail: {..._film, 'imdb_id': 'marker'}),
      _row(2, detail: {..._film, 'title': 'a' * 181}),
      _row(2, extra: {'files': []}),
      _row(
        2,
        extra: {
          'files': [
            {'file_id': 2.5},
          ],
        },
      ),
      _row(2, extra: {'hearing_impaired': 1}),
      _row(2, extra: {'fps': -1}),
      _row(2, extra: {'language': 'not a language'}),
      for (final value in [
        'https://private.invalid',
        'a/b',
        '<b>Text',
        '\u202e',
      ])
        _row(2, extra: {'release': value}),
    ]) {
      expect(() => files([_row(1), bad]), throwsA(malformed));
    }
    for (final text in ['marker', '%6darker']) {
      expect(
        () => files([
          _row(1),
          _row(2, extra: {'release': text}),
        ]),
        throwsA(SubtitleSearchProblem.searchPrivate),
      );
    }
    expect(SubtitleSearchProblem.searchPrivate.code, 'OS615');
  });

  test('numeric metadata cannot expose a private value after formatting', () {
    List<SubtitleFile> read(_Json row, String marker) => mapper.decode(
      200,
      utf8.encode(
        jsonEncode({
          'data': [row],
        }),
      ),
      query: _movie,
      echoes: SecretEchoCheck([marker]),
    );
    for (final (row, marker) in [
      (_row(1), '2023'),
      (_row(1, detail: {..._show, 'season_number': 12345}), '12345'),
      (_row(1, detail: {..._show, 'episode_number': 45678}), '45678'),
      (_row(1, detail: _show), '2'),
      (_row(1, extra: {'fps': 123.456}), '123.456'),
      (_row(1, extra: {'fps': 123.4559}), '123.456'),
      (_row(1, extra: {'fps': 123.39999}), '123.4'),
    ]) {
      expect(
        () => read(row, marker),
        throwsA(SubtitleSearchProblem.searchPrivate),
      );
    }
    expect(read(_row(1), '2'), hasLength(1));
  });

  test('bounds apply to bytes and total files, including multi-file rows', () {
    final body = utf8.encode('{"data":[]}');
    final page = [...body, ...List.filled(256 * 1024 - body.length, 32)];
    expect(decode(page), isEmpty);
    expect(() => decode([...page, 32]), throwsA(malformed));
    final batch = _row(
      1,
      extra: {
        'files': [
          for (var i = 1; i <= 100; i++) {'file_id': i},
        ],
      },
    );
    expect(files([batch]), hasLength(100));
    expect(() => files([batch, _row(101)]), throwsA(malformed));
  });
}
