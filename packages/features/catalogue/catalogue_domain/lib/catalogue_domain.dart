import 'dart:typed_data';

part 'poster_bytes.dart';

enum Shelf { live, movies, series }

enum ImportFailure implements Exception {
  unreachable,
  denied,
  malformed,
  unexpectedEmpty,
  storage,
  blocked,
  cancelled,
}

/// Stable diagnostic values. No request, exception text or provider fields.
enum ImportStep {
  open('2'),
  login('3'),
  groups('4'),
  listings('5'),
  publish('6'),
  read('7');

  const ImportStep(this.digit);
  final String digit;
}

enum ImportCause {
  missing('01'),
  inaccessible('02'),
  denied('03'),
  invalidLogin('04'),
  secureStorage('05'),
  cleanup('06'),
  vaultClosed('07'),
  unauthorized('11'),
  forbidden('12'),
  provider('13'),
  malformed('14'),
  empty('15'),
  offline('21'),
  timeout('22'),
  interrupted('23'),
  tls('24'),
  refused('25'),
  invalidResponse('26'),
  cancelled('27'),
  clientClosed('28'),
  busy('31'),
  storage('32'),
  migration('33'),
  invalidData('34'),
  closed('35'),
  finished('36'),
  redirectDisabled('41'),
  redirectLoop('42'),
  redirectLimit('43'),
  redirectDowngrade('44'),
  redirectAmbiguous('45'),
  privateReference('46'),
  noAddress('47'),
  nonPublicAddress('48'),
  unknown('99');

  const ImportCause(this.digits);
  final String digits;
}

final class ImportIssue implements Exception {
  const ImportIssue(this.step, this.cause, this.failure);
  final ImportStep step;
  final ImportCause cause;
  final ImportFailure failure;
  String get code => 'LI${step.digit}${cause.digits}';
}

typedef ListingId = ({Shelf shelf, String providerId});

/// A display projection, never a playable address or provider payload.
final class Listing {
  const Listing(
    this.id,
    this.title, {
    this.summary,
    this.format,
    this.year,
    this.rating,
    this.groups = const [],
  });
  final ListingId id;
  final String title;
  final List<String> groups;
  final String? summary, format, year, rating;
  String? get subtitle {
    final parts = [
      if (year != null) year,
      if (rating != null) 'Rating $rating',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }
}

final class ListingPage {
  ListingPage(
    this.shelf,
    this.offset,
    this.total,
    Iterable<Listing> values, {
    this.lastSuccess,
    int? savedTotal,
  }) : savedTotal = savedTotal ?? total,
       items = List.unmodifiable(values);
  final Shelf shelf;
  final int offset;

  /// A missing snapshot differs from a successful empty publication.
  final int? total;

  /// Full published section size, independent of the current filter.
  final int? savedTotal;
  bool get publishedEmpty => savedTotal == 0;
  final DateTime? lastSuccess;
  String get updated {
    final date = lastSuccess?.toUtc();
    if (date == null)
      return total == null ? 'Never updated' : 'Update time unknown';
    return 'Updated ${date.toIso8601String().substring(0, 16).replaceFirst('T', ' ')} UTC';
  }

  final List<Listing> items;
  String get range => '${offset + 1}–${offset + items.length} of $total';
  bool get hasMore => offset + items.length < (total ?? 0);
  bool get hasPrevious => offset > 0;
}

abstract interface class CatalogueRepository {
  Stream<void> get changes;
  ListingPage read(Shelf shelf, int offset, int limit, {String? group});
  Stream<int> importSection(Shelf shelf);
  void cancel();
}

typedef EpisodeId = ({ListingId series, String providerId});
typedef Episode = ({
  EpisodeId id,
  String title,
  int? season,
  int? number,
  String? summary,
  String? format,
});
const specialSeason = 0;

typedef Season = ({int? number, List<Episode> episodes});

/// Numeric order with missing ordinals last. Ties keep provider order.
List<Season> orderedSeasons(List<Episode> source) {
  int compare(int? a, int? b) => a == b
      ? 0
      : a == null
      ? 1
      : b == null
      ? -1
      : a.compareTo(b);
  final indexed = source.indexed.toList()
    ..sort((a, b) {
      final season = compare(a.$2.season, b.$2.season);
      if (season != 0) return season;
      final episode = compare(a.$2.number, b.$2.number);
      return episode != 0 ? episode : a.$1.compareTo(b.$1);
    });
  final groups = <int?, List<Episode>>{};
  for (final (_, episode) in indexed) {
    (groups[episode.season] ??= []).add(episode);
  }
  return List.unmodifiable([
    for (final entry in groups.entries)
      (number: entry.key, episodes: List<Episode>.unmodifiable(entry.value)),
  ]);
}

typedef TitleDetails = ({
  List<Season>? seasons,
  String? summary,
  String? year,
  String? duration,
  String? rating,
});

/// The requested rendition, including the case where a missing thumbnail
/// led to a second, bounded request for the original.
enum PosterStage {
  original('AR1'),
  thumbnail('AR2'),
  originalAfterMissing('AR3');

  const PosterStage(this.prefix);
  final String prefix;
}

enum PosterCause implements Exception {
  missing('01'),
  oversized('02'),
  denied('03'),
  unsafe('04'),
  corrupt('05'),
  offline('06'),
  timeout('07'),
  interrupted('08'),
  tls('09'),
  response('10'),
  invalidResponse('11'),
  vaultInaccessible('12'),
  vaultMissing('13'),
  vaultDenied('14'),
  vaultInvalid('15'),
  vaultFailed('16'),
  vaultCleanupRequired('17'),
  empty('18'),
  invalidReference('19'),
  privateReference('20'),
  blockedOrigin('21'),
  redirect('22'),
  nonPublicAddress('23'),
  noAddress('24'),
  redirectLoop('25'),
  redirectLimit('26'),
  redirectDowngrade('27'),
  redirectAmbiguous('28'),
  invalidLiteral('29'),
  restrictedLiteral('30'),
  posterPort('31'),
  providerMismatch('32'),
  redirectInvalidLiteral('33'),
  redirectRestrictedLiteral('34'),
  redirectPosterPort('35'),
  redirectProviderMismatch('36'),
  importInvalid('37'),
  importPrivate('38'),
  unsupportedImage('39'),
  animatedImage('40'),
  dimensionLimit('41'),
  pixelLimit('42'),
  backoff('43'),
  unknown('99');

  const PosterCause(this.suffix);
  final String suffix;
  bool get sizeLimit =>
      this == oversized || this == dimensionLimit || this == pixelLimit;

  String code(PosterStage stage) => stage.prefix + suffix;
}

/// Keep the stage on successful transfers too. Decoding can still fail.
final class PosterResult {
  const PosterResult.loaded(this.stage, Uint8List this.bytes)
    : failure = null,
      localAddress = null;
  const PosterResult.failed(
    this.stage,
    PosterCause this.failure, {
    this.localAddress,
  }) : bytes = null;

  final PosterStage stage;
  final Uint8List? bytes;
  final PosterCause? failure;

  /// Only a direct, locally refused source can grant this viewer action.
  /// Neither the reference nor its display text is a diagnostic field.
  final ({String? Function() reveal, Stream<void> revoked})? localAddress;

  /// Validate the bounded transfer before exposing bytes to an image codec.
  PosterCause? get displayFailure =>
      bytes == null ? failure : _inspectPoster(bytes!);
}

abstract interface class TitleRepository {
  bool visible(Listing movie);
  TitleDetails? cached(Listing movie);
  Future<TitleDetails> refresh(Listing movie);

  /// Complete [released] when this tile leaves the grid. Other tiles can
  /// keep a shared read alive until their own demand ends.
  Future<PosterResult?> loadPoster(Listing movie, {Future<void>? released});
  void dispose();
}

/// Null means the finished row is missing. Only a matched row with no
/// successor confirms the end of a series.
typedef EpisodeWindow = ({Episode current, Episode? next});

/// Follow the same numeric order as the episode list, including its stable
/// tie-breaks. Unknown seasons and specials require an explicit selection.
EpisodeWindow? nextRegularEpisode(List<Season> seasons, EpisodeId finished) {
  if (finished.series.shelf != Shelf.series) return null;
  Episode? found;
  for (final season in seasons) {
    if ((season.number ?? specialSeason) <= specialSeason) continue;
    for (final episode in season.episodes) {
      if (episode.id.series != finished.series ||
          episode.season != season.number ||
          episode.number == 0)
        continue;
      if (found != null && episode.id != finished)
        return (current: found, next: episode);
      if (episode.id == finished) found = episode;
    }
  }
  return found == null ? null : (current: found, next: null);
}
