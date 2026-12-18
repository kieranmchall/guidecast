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

// A failed request can arrive with HTTP 200 and an empty episode collection.
// Prefer explicit access signals. Never infer denial from message text.
void _checkSeriesEnvelope(Map<Object?, Object?> source) {
  bool negative(Object? value) =>
      value == false ||
      value == 0 ||
      value is String &&
          const {'0', 'false'}.contains(value.trim().toLowerCase());
  const denied = {
    'banned',
    'disabled',
    'expired',
    'denied',
    'unauthorized',
    'forbidden',
  };
  var unavailable = false;
  void checkCode(Object? raw) {
    final code = switch (raw) {
      int n => n,
      String s when s.trim().length == 3 => int.tryParse(s.trim(), radix: 10),
      _ => null,
    };
    if (code == 401 || code == 403) throw ImportFailure.denied;
    if (code != null && code >= 400 && code < 600) unavailable = true;
  }

  void check(Map<Object?, Object?> fields) {
    final rawStatus = fields['status'];
    final status = rawStatus is String ? rawStatus.trim().toLowerCase() : null;
    if (negative(fields['auth']) || denied.contains(status)) {
      throw ImportFailure.denied;
    }
    checkCode(rawStatus);
    checkCode(fields['code']);
    checkCode(fields['error_code']);
    checkCode(fields['error']);
    if (status == 'error' ||
        status == 'failed' ||
        negative(rawStatus) ||
        negative(fields['success'])) {
      unavailable = true;
    }
  }

  check(source);
  final account = source['user_info'];
  if (account is Map) check(account);
  for (final error in [source['error'], source['errors']]) {
    for (final entry in error is List ? error : [error]) {
      if (entry is Map) {
        check(entry);
      } else {
        checkCode(entry);
      }
    }
  }

  bool flagged(Object? value) => switch (value) {
    null || false || 0 || '0' || '' => false,
    List<Object?> items => items.isNotEmpty,
    Map<Object?, Object?> entries => entries.isNotEmpty,
    _ => true,
  };
  if (unavailable || flagged(source['error']) || flagged(source['errors'])) {
    throw ImportFailure.unreachable;
  }
}

List<EpisodeRow> _parseEpisodes(
  Object? source,
  ListingId series,
  ProviderCredentials login,
) {
  if (source is! Map) throw ImportFailure.malformed;
  _checkSeriesEnvelope(source);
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
