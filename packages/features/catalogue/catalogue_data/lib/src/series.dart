part of '../catalogue_data.dart';

TitleDetails _seriesDetails(
  Listing item,
  List<EpisodeRow> rows,
  TitleExtras? extras,
) => (
  summary: extras?.summary ?? item.summary,
  year: extras?.year ?? item.year,
  rating: extras?.rating ?? item.rating,
  duration: null,
  seasons: orderedSeasons([
    for (final row in rows)
      (
        id: (series: item.id, providerId: row.id),
        title: row.title,
        season: row.season,
        number: row.number,
        format: row.format,
        summary: row.summary,
      ),
  ]),
);

List<EpisodeRow> _parseEpisodes(
  Object? source,
  ListingId series,
  ProviderCredentials login,
) {
  if (source is! Map) throw ImportFailure.malformed;
  final mapper = XtreamMapper(Shelf.series, false, login);
  final details = source['info'];
  void check(Map<Object?, Object?> object) {
    if (object.containsKey('series_id') &&
        mapper.listingId(object['series_id']) != series.providerId)
      throw ImportFailure.malformed;
  }

  check(source);
  if (details is Map) check(details);
  final episodes = source['episodes'];
  final rows = <EpisodeRow>[];
  final seen = <String>{};
  int? ordinal(Object? raw) {
    if (raw == null || raw == '') return null;
    final n = int.tryParse(raw.toString());
    if (n == null || n < 0 || n > 999999) throw ImportFailure.malformed;
    return n;
  }

  String? field(Object? raw) {
    if (raw is! String) return null;
    final text = raw.trim();
    if (text.isEmpty ||
        text.length > 1024 ||
        login.containsCredential(text) ||
        RegExp(
          r'[\x00-\x1f]|://|//|[?&][^\s=]+=|(?:password|username|signature|token)\s*=',
          caseSensitive: false,
        ).hasMatch(text))
      return null;
    return text;
  }

  void add(Object? value, int? key) {
    if (value is! Map) throw ImportFailure.malformed;
    check(value);
    final id = mapper.listingId(value['id'] ?? value['episode_id']);
    if (!seen.add(id)) throw ImportFailure.malformed;
    final season = ordinal(value['season']);
    if (key != null && season != null && key != season)
      throw ImportFailure.malformed;
    final info = value['info'];
    if (info is Map) check(info);
    rows.add(
      EpisodeRow(
        id,
        field(value['title']) ?? field(value['name']) ?? 'Untitled episode',
        season: season ?? key,
        number: ordinal(value['episode_num'] ?? value['episode_number']),
        format: field(value['container_extension']),
        summary:
            field(info is Map ? info['plot'] ?? info['description'] : null) ??
            field(value['plot']),
      ),
    );
  }

  void batch(Object? items, int? key) {
    if (items is! List) throw ImportFailure.malformed;
    for (final item in items) {
      add(item, key);
    }
  }

  if (episodes is Map) {
    for (final entry in episodes.entries) {
      final number = ordinal(entry.key);
      if (number == null) throw ImportFailure.malformed;
      batch(entry.value, number);
    }
  } else if (episodes is List) {
    for (final (index, entry) in episodes.indexed) {
      if (entry is List) {
        for (final item in entry) {
          add(item, item is Map && item['season'] != null ? null : index);
        }
      } else if (entry is Map && entry.containsKey('episodes')) {
        check(entry);
        batch(
          entry['episodes'],
          ordinal(entry['season_number'] ?? entry['season']),
        );
      } else {
        add(entry, null);
      }
    }
  } else {
    throw ImportFailure.malformed;
  }
  return rows;
}
