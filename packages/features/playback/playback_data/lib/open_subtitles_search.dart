import 'dart:convert';

import 'package:playback_domain/subtitle_matching.dart';
import 'package:vault_core/vault_core.dart';

import 'src/subtitle_privacy.dart';

/// Maps the synthetic OpenSubtitles search format used by the offline tests.
/// The service schema and its limits still require independent verification.
/// Accept one already received JSON page at a time. The transport must verify
/// origin and content type, bound the read, and honour cancellation itself.
/// Supply an echo check for all private request fields, including the grant.
///
/// Share this mapper only between the search and delivery callbacks of one
/// directory. The directory checks access and passes the original selected
/// file back to delivery. The weak keys keep no list of previous searches.
final class OpenSubtitlesSearchMapper {
  final _ids = Expando<int>();
  static const _maxBytes = 256 * 1024;
  static const _maxFiles = 100;

  int fileId(SubtitleFile original) =>
      _ids[original] ?? (throw SubtitleSearchProblem.stale);

  /// Ranking and explicit selection belong to the caller. A genuine empty
  /// page yields no candidates, which the lookup reports as OS607.
  List<SubtitleFile> decode(
    int status,
    List<int> bytes, {
    required SubtitleMetadata query,
    required SecretEchoCheck echoes,
  }) {
    if (status != 200) {
      throw switch (status) {
        >= 300 && < 400 => SubtitleSearchProblem.redirect,
        401 => SubtitleSearchProblem.expired,
        403 => SubtitleSearchProblem.forbidden,
        408 || 504 => SubtitleSearchProblem.timeout,
        429 => SubtitleSearchProblem.quota,
        >= 500 && < 600 => SubtitleSearchProblem.server,
        _ => SubtitleSearchProblem.unknown,
      };
    }
    try {
      if (bytes.length > _maxBytes ||
          bytes.any((byte) => byte < 0 || byte > 255)) {
        throw _malformed;
      }
      final page = _page(bytes);
      final rows = page['data'];
      if (rows is! List<Object?> || rows.length > _maxFiles) throw _malformed;
      final count = page['total_count'];
      if (page.containsKey('total_count') &&
          (count is! int ||
              count < rows.length ||
              rows.isEmpty && count != 0)) {
        throw _malformed;
      }

      final files = <SubtitleFile>[];
      final used = <int>{};
      for (final row in rows) {
        if (row is! _Object || row['type'] != 'subtitle') throw _malformed;
        final attributes = row['attributes'];
        if (attributes is! _Object) throw _malformed;
        final parts = attributes['files'];
        if (parts is! List<Object?> ||
            parts.isEmpty ||
            parts.length > _maxFiles - files.length) {
          throw _malformed;
        }
        final metadata = _metadata(attributes, query, echoes);
        checkSubtitleMetadata(metadata, echoes);
        for (final part in parts) {
          if (part is! _Object) throw _malformed;
          final id = _positive(part['file_id']);
          if (!used.add(id)) throw _malformed;
          final file = SubtitleFile(metadata);
          _ids[file] = id;
          files.add(file);
        }
      }
      return List.unmodifiable(files);
    } on SubtitleSearchProblem {
      rethrow;
    } catch (_) {
      // UTF-8 and JSON exceptions can contain fragments of the response.
      throw _malformed;
    }
  }
}

typedef _Object = Map<String, Object?>;
const _malformed = SubtitleSearchProblem.malformed;
const _fields = {'page', 'per_page', 'total_pages', 'total_count', 'data'};

_Object _page(List<int> bytes) {
  // The reviver sees every decoded key, but a map keeps only the last
  // occurrence. A difference catches duplicate keys at any nesting level,
  // including escaped spellings, without rejecting repeated keys across rows.
  var keys = 0, retained = 0;
  final page = jsonDecode(
    utf8.decode(bytes),
    reviver: (key, value) {
      if (key is String) keys++;
      if (value is _Object) retained += value.length;
      return value;
    },
  );
  if (keys != retained ||
      page is! _Object ||
      !page.keys.every(_fields.contains)) {
    throw _malformed;
  }
  return page;
}

int _positive(Object? value) {
  if (value is! int || value <= 0 || value > 9007199254740991) {
    throw _malformed;
  }
  return value;
}

SubtitleMetadata _metadata(
  _Object attributes,
  SubtitleMetadata query,
  SecretEchoCheck echoes,
) {
  String label(Object? value) {
    if (value is! String || value.length > 180) throw _malformed;
    if (echoes.containsCredential(value)) {
      throw SubtitleSearchProblem.searchPrivate;
    }
    final text = subtitleText(value);
    if (text.isEmpty) throw _malformed;
    return text;
  }

  final detail = attributes['feature_details'];
  if (detail is! _Object) throw _malformed;
  final media = switch (detail['feature_type']) {
    'Movie' => SubtitleMedia.movie,
    'Episode' => SubtitleMedia.episode,
    _ => throw _malformed,
  };
  final episode = media == SubtitleMedia.episode;
  final language = label(attributes['language']);
  if (!subtitleLanguage(language)) throw _malformed;
  final release = attributes['release'];
  final rate = attributes['fps'];
  if (rate != null &&
      (rate is! num || !rate.isFinite || rate < 0 || rate >= 1000)) {
    throw _malformed;
  }
  final captions = attributes['hearing_impaired'];
  if (captions != null && captions is! bool) throw _malformed;
  final year = detail['year'];
  if (year != null && (year is! int || year < 1 || year > 9999)) {
    throw _malformed;
  }

  // Prefer the same namespace as the query so a known conflict can never be
  // hidden behind an unrelated ID. Never infer missing identity from a query.
  SubtitleId? identifier(String prefix, SubtitleId? expected) {
    SubtitleId? read(SubtitleSource source) {
      final value = detail['$prefix${source.name}_id'];
      if (value == null) return null;
      return SubtitleId(source, label(_positive(value).toString()));
    }

    final imdb = read(SubtitleSource.imdb);
    final tmdb = read(SubtitleSource.tmdb);
    return expected?.source == SubtitleSource.tmdb
        ? tmdb ?? imdb
        : imdb ?? tmdb;
  }

  final item = identifier('', episode ? query.episodeId : query.movieId);
  final series = identifier('parent_', query.seriesId);
  final season = detail['season_number'];
  final number = detail['episode_number'];
  (int, int)? pair;
  if (episode) {
    if (season == null && number == null) {
      if (item == null) throw _malformed;
    } else {
      if (season is! int ||
          season < 0 ||
          season > 99999 ||
          number is! int ||
          number < 1 ||
          number > 99999) {
        throw _malformed;
      }
      pair = (season, number);
    }
  } else if (series != null ||
      detail['parent_title'] != null ||
      season != null ||
      number != null) {
    throw _malformed;
  }
  return SubtitleMetadata(
    media,
    label(detail[episode ? 'parent_title' : 'title']),
    language: language,
    year: episode ? null : year as int?,
    movieId: episode ? null : item,
    episodeId: episode ? item : null,
    seriesId: series,
    number: pair,
    episodeTitle: episode && detail['title'] != null
        ? label(detail['title'])
        : null,
    release: release == null || release == '' ? null : label(release),
    // A zero rate supplies no timing evidence for the ranker.
    framesPerSecond: rate == 0 ? null : (rate as num?)?.toDouble(),
    hearingImpaired: captions as bool?,
  );
}
