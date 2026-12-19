import 'dart:convert';

import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:vault_core/vault_core.dart';

/// Converts only the known listing fields. Never retain the original object.
final class XtreamMapper {
  const XtreamMapper(this.shelf, this.categories, this._login);
  final Shelf shelf;
  final bool categories;
  final ProviderCredentials _login;

  String listingId(Object? raw) {
    if (raw is int && raw >= 0) return raw.toString();
    if (raw is! String) throw ImportFailure.malformed;
    final text = raw.trim();
    if (RegExp(r'^[0-9]+$').hasMatch(text))
      return text.replaceFirst(RegExp(r'^0+(?=[0-9])'), '');
    if (_login.containsCredential(text)) throw ImportFailure.malformed;
    return text;
  }

  static final _separator = RegExp(r' +// +');
  static final _address = RegExp(r'^(?:[a-zA-Z][a-zA-Z0-9+.-]*:)?//');

  String? _artwork(Object? value) {
    final validate = shelf == Shelf.live
        ? ListingRow.publicArtwork
        : ListingRow.publicPoster;
    if (value is! String || value.isEmpty || _login.containsCredential(value))
      return null;
    if (validate(value)) return value;
    // Root-relative and absolute paths retain their original semantics.
    // Check bare paths before resolving to avoid normalising away traversal.
    if (value.startsWith('/') || !validate('/$value')) return null;
    final base = Uri.parse(_login.server);
    final path = '${base.path.replaceFirst(RegExp(r'/+$'), '')}/$value';
    return validate(path) && !_login.containsCredential(path) ? path : null;
  }

  LibraryRow parse(String source) {
    try {
      final json = jsonDecode(source);
      if (json is! Map<String, dynamic>) throw ImportFailure.malformed;
      String? field(String name, {bool title = false}) {
        final value = json[name];
        if (value is! String && value is! num) return null;
        final raw = value.toString().trim();
        if (raw.length > 1024 || _login.containsCredential(raw)) return null;
        // Some providers separate the channel and programme with " // ".
        final text = title && raw.contains(' // ')
            ? raw.replaceAll(_separator, ' / ')
            : raw;
        if (text.isEmpty ||
            (text != raw && _login.containsCredential(text)) ||
            RegExp(
              r'[\x00-\x1f]|://|//|[?&][^\s=]+=|(?:password|username|signature|token)\s*=',
              caseSensitive: false,
            ).hasMatch(text))
          return null;
        return text;
      }

      if (categories) {
        final id = listingId(json['category_id']);
        return GroupRow(id, field('category_name') ?? 'Group $id');
      }
      final id = listingId(
        json[shelf == Shelf.series ? 'series_id' : 'stream_id'],
      );
      final groups = <String>{};
      final primary = json['category_id'];
      if (primary != null && primary != '') groups.add(listingId(primary));
      final multiple = json['category_ids'];
      if (multiple is List) {
        for (final value in multiple) {
          groups.add(listingId(value));
        }
      }
      final art = json[shelf == Shelf.series ? 'cover' : 'stream_icon'];
      final path = _artwork(art);
      final rejected =
          shelf != Shelf.live && path == null && art != null && art != '';
      final title = field('name', title: true) ?? field('title', title: true);
      if (title == null) {
        // Reject missing names and standalone addresses. Keep the identity of
        // a blank, oversized or redacted label without retaining its content.
        final name = json['name'] ?? json['title'];
        if (name is! String || _address.hasMatch(name.trim())) {
          throw ImportFailure.malformed;
        }
      }
      return ListingRow(
        id,
        title ?? 'Listing $id',
        groups: groups,
        artwork: path,
        artworkRejection: !rejected
            ? null
            : art is String && _login.containsCredential(art)
            ? ArtworkRejection.private
            : ArtworkRejection.invalid,
        summary: field('plot') ?? field('genre'),
        rating: field('rating') ?? field('rating_5based'),
        // A metadata correction is not a new addition to the library.
        added: field('added'),
        year: field('year') ?? field('releaseDate') ?? field('release_date'),
        format: field('container_extension'),
        guideId: field('epg_channel_id'),
      );
    } catch (_) {
      throw ImportFailure.malformed;
    }
  }
}

enum _Step { start, first, required, separator, done }

/// Incremental outer JSON array framing. The normal JSON decoder validates
/// each complete object. Only a bounded unfinished record crosses chunks.
final class ArrayDecoder {
  ArrayDecoder(this.mapper);
  final XtreamMapper mapper;
  _Step _step = _Step.start;
  String _pending = '';
  static const _recordLimit = 1024 * 1024;

  bool get complete => _step == _Step.done;

  List<LibraryRow> accept(String chunk) {
    final text = _pending + chunk;
    _pending = '';
    final rows = <LibraryRow>[];
    var depth = 0;
    var start = 0;
    var quoted = false;
    var escaped = false;
    for (var i = 0; i < text.length; i++) {
      final c = text[i];
      if (depth > 0) {
        if (i - start > _recordLimit) throw ImportFailure.malformed;
        if (quoted) {
          if (escaped) {
            escaped = false;
          } else if (c == '\\') {
            escaped = true;
          } else if (c == '"') {
            quoted = false;
          }
        } else if (c == '"') {
          quoted = true;
        } else if (c == '{') {
          depth++;
        } else if (c == '}' && --depth == 0) {
          rows.add(mapper.parse(text.substring(start, i + 1)));
          _step = _Step.separator;
        }
        continue;
      }
      if (' \n\r\t'.contains(c)) continue;
      switch ((_step, c)) {
        case (_Step.start, '['):
          _step = _Step.first;
        case (_Step.first || _Step.required, '{'):
          depth = 1;
          start = i;
        case (_Step.first || _Step.separator, ']'):
          _step = _Step.done;
        case (_Step.separator, ','):
          _step = _Step.required;
        default:
          throw ImportFailure.malformed;
      }
    }
    if (depth > 0) _pending = text.substring(start);
    return rows;
  }
}
