/// Local identity and timing comparison. No match selects or applies a file.
/// The caller must present the alternatives and wait for an explicit choice.
library;

part 'src/subtitle_search.dart';

enum SubtitleMedia { movie, episode }

enum SubtitleSource { imdb, tmdb }

/// Editorial metadata only. An item ID and a series ID occupy separate fields.
final class SubtitleId {
  const SubtitleId(this.source, this.value);
  final SubtitleSource source;
  final String value;

  static final _identifier = RegExp(r'^[a-zA-Z0-9]+$');
  bool get _valid =>
      value.isNotEmpty && value.length <= 64 && _identifier.hasMatch(value);

  @override
  bool operator ==(Object other) =>
      other is SubtitleId && source == other.source && value == other.value;
  @override
  int get hashCode => Object.hash(source, value);
}

/// The title of a movie or series. Episode titles and numbers are separate.
/// Supply a feed label only when known, never infer it from arbitrary brackets.
final class SubtitleMetadata {
  const SubtitleMetadata(
    this.media,
    this.title, {
    required this.language,
    this.feedLabel,
    this.movieId,
    this.episodeId,
    this.seriesId,
    this.number,
    this.episodeTitle,
    this.alternate,
    this.year,
    this.release,
    this.framesPerSecond,
    this.hearingImpaired,
  });

  final SubtitleMedia media;
  final String title, language;
  final String? feedLabel, alternate, episodeTitle, release;
  final SubtitleId? movieId, episodeId, seriesId;

  /// Season and episode. Season zero is reserved for specials.
  final (int, int)? number;
  final int? year;
  final double? framesPerSecond;
  final bool? hearingImpaired;

  SubtitleId? get _item => episodeId ?? movieId;

  bool get _valid {
    if (movieId?._valid == false ||
        episodeId?._valid == false ||
        seriesId?._valid == false)
      return false;
    if (year case final value? when value < 1 || value > 9999) return false;
    if (number case (final season, final episode)
        when season < 0 || episode < 1)
      return false;
    return switch (media) {
      SubtitleMedia.movie =>
        episodeId == null &&
            seriesId == null &&
            number == null &&
            episodeTitle == null,
      SubtitleMedia.episode =>
        movieId == null && (episodeId != null || number != null),
    };
  }

  Set<String> get _names => {
    cleanSubtitleTitle(title, feedLabel: feedLabel),
    if (alternate case final name?)
      cleanSubtitleTitle(name, feedLabel: feedLabel),
  }..remove('');
}

final _spaces = RegExp(r'\s+');
final _quality = RegExp(
  r'(?: \[(?:hd|uhd|4k|720p|1080p|2160p)\])+$',
  caseSensitive: false,
);
final _language = RegExp(r'^[a-z]{2,3}(?:-[a-z0-9]{2,8})*$');

String _normal(String? text) =>
    (text ?? '').trim().toLowerCase().replaceAll(_spaces, ' ');

/// Only explicit feed prefixes and terminal, bracketed quality tags are
/// disposable. Preserve years, numerals within names and unrecognised tags.
String cleanSubtitleTitle(String title, {String? feedLabel}) {
  return subtitleSearchTitle(title, feedLabel: feedLabel).toLowerCase();
}

/// Keep the original capitalisation in the editable draft.
String subtitleSearchTitle(String title, {String? feedLabel}) {
  var name = title.trim().replaceAll(_spaces, ' ');
  final label = _normal(feedLabel);
  if (label.isNotEmpty) {
    for (final prefix in ['[$label]', '$label | ']) {
      if (name.toLowerCase().startsWith(prefix)) {
        name = name.substring(prefix.length).trimLeft();
        break;
      }
    }
  }
  return name.replaceFirst(_quality, '');
}

/// Stronger identity evidence outranks any release or timing clue.
enum SubtitleStage { itemId, seriesAndNumber, title, renumberedSpecial }

enum SubtitleReview {
  renumberedSpecial,
  unverifiedItem,
  unverifiedSeries,
  unverifiedYear,
  release,
  frameRate,
  tie,
  alternative,
}

final class SubtitleMatch {
  const SubtitleMatch._(this.sourceIndex, this.stage, this.review);

  /// Position in this exact input list, never a persistent file identifier.
  final int sourceIndex;
  final SubtitleStage stage;
  final SubtitleReview? review;

  /// A unique lead supported by an exact ID and every supplied version clue.
  /// Even this result requires user confirmation.
  bool get likely => review == null;
}

bool _conflict(SubtitleId? left, SubtitleId? right) =>
    left != null &&
    right != null &&
    left.source == right.source &&
    left != right;

SubtitleStage? _stage(
  SubtitleMetadata query,
  Set<String> names,
  SubtitleMetadata file,
) {
  if (query.media != file.media ||
      !file._valid ||
      _normal(query.language) != _normal(file.language) ||
      _conflict(query._item, file._item) ||
      _conflict(query.seriesId, file.seriesId))
    return null;
  if (query.year != null && file.year != null && query.year != file.year)
    return null;
  if (names.isNotEmpty && !file._names.any(names.contains)) return null;
  final exact = query._item != null && query._item == file._item;
  final series = query.seriesId != null && query.seriesId == file.seriesId;
  if (query.media == SubtitleMedia.episode) {
    final title = _normal(query.episodeTitle);
    if (title.isNotEmpty && title != _normal(file.episodeTitle)) return null;
    if (query.number == null) return exact ? SubtitleStage.itemId : null;
    if (query.number != file.number) {
      // Never bridge ordinary episodes or adjacent seasons. A renumbered
      // special requires a positive series ID and matching nonempty title.
      if (query.number?.$1 == 0 &&
          file.number?.$1 == 0 &&
          series &&
          title.isNotEmpty)
        return SubtitleStage.renumberedSpecial;
      return null;
    }
    if (!exact && series) return SubtitleStage.seriesAndNumber;
  }
  if (exact) return SubtitleStage.itemId;
  return names.isNotEmpty ? SubtitleStage.title : null;
}

/// Allow decimal display rounding (for example 23.976 and 24000/1001).
bool _sameRate(double? a, double? b) =>
    a != null &&
    b != null &&
    a.isFinite &&
    b.isFinite &&
    a > 0 &&
    b > 0 &&
    (a - b).abs() < 0.0005;

typedef _Candidate = ({
  int index,
  bool complete,
  int points,
  SubtitleReview? review,
});

_Candidate _score(
  SubtitleMetadata query,
  SubtitleMetadata file,
  int index,
  SubtitleStage stage,
) {
  final release = _normal(query.release);
  final sameRelease = release.isNotEmpty && release == _normal(file.release);
  final sameRate = _sameRate(query.framesPerSecond, file.framesPerSecond);

  SubtitleReview? caution() {
    if (stage == SubtitleStage.renumberedSpecial)
      return SubtitleReview.renumberedSpecial;
    if (stage != SubtitleStage.itemId) return SubtitleReview.unverifiedItem;
    if (query.seriesId != null && query.seriesId != file.seriesId)
      return SubtitleReview.unverifiedSeries;
    if (query.year != null && file.year == null)
      return SubtitleReview.unverifiedYear;
    if (release.isNotEmpty && !sameRelease) return SubtitleReview.release;
    if (query.framesPerSecond != null && !sameRate)
      return SubtitleReview.frameRate;
    return null;
  }

  // A release clue must not push a file with an unknown year or series
  // ahead of one with evidence for the supplied identity.
  final complete =
      (query.year == null || file.year != null) &&
      (query.seriesId == null || query.seriesId == file.seriesId);
  return (
    index: index,
    complete: complete,
    points: (sameRelease ? 1 : 0) + (sameRate ? 1 : 0),
    review: caution(),
  );
}

/// Keep only the strongest non-empty stage and prefer corroborated years
/// and series. Release and frame rate each earn one point. Preserve input
/// order within ties, including alternatives with identical metadata.
List<SubtitleMatch> rankSubtitles(
  SubtitleMetadata query,
  List<SubtitleMetadata> files,
) {
  final language = _normal(query.language);
  if (!query._valid || language.length > 35 || !_language.hasMatch(language))
    return const [];
  final names = query._names;
  SubtitleStage? best;
  final eligible = <_Candidate>[];
  for (final (index, file) in files.indexed) {
    final stage = _stage(query, names, file);
    if (stage == null) continue;
    if (best == null || stage.index < best.index) {
      eligible.clear();
      best = stage;
    }
    if (best == stage) eligible.add(_score(query, file, index, stage));
  }
  if (best == null) return const [];
  final ranked = [
    for (final complete in [true, false])
      for (final points in [2, 1, 0])
        ...eligible.where(
          (entry) => entry.complete == complete && entry.points == points,
        ),
  ];
  final tied =
      ranked.length > 1 &&
      ranked[0].complete == ranked[1].complete &&
      ranked[0].points == ranked[1].points;
  SubtitleReview? reason(_Candidate entry, int position) {
    if (entry.review != null) return entry.review;
    if (tied && entry.points == ranked.first.points) return SubtitleReview.tie;
    return position == 0 ? null : SubtitleReview.alternative;
  }

  return List.unmodifiable([
    for (final (position, entry) in ranked.indexed)
      SubtitleMatch._(entry.index, best, reason(entry, position)),
  ]);
}
