part of '../catalogue_data.dart';

/// Artwork references stay in data. Neither endpoint nor login enters UI state.
final class XtreamTitles implements TitleRepository {
  XtreamTitles(this._db, this._network, this._vault, this._policy);
  final LocalDatabase _db;
  final NetworkClient _network;
  final CredentialVault _vault;
  final OriginPolicy _policy;
  final _references = <(ListingId, String), String>{};
  final _art = <(ListingId, String), Future<Uint8List?>>{};
  final _active = <NetworkCall>{};
  bool _closed = false;
  void remember(Shelf shelf, List<ListingRow> rows) {
    for (final row in rows) {
      final key = ((shelf: shelf, providerId: row.id), row.title);
      if (_references.remove(key) != row.artwork) _art.remove(key);
      if (row.artwork case final path?) _references[key] = path;
      if (_references.length > 120) _references.remove(_references.keys.first);
    }
  }

  @override
  bool visible(Listing item) {
    try {
      if (_closed) return false;
      return switch (item.id.shelf) {
        Shelf.movies => _db.visibleMovie(item.id.providerId, item.title),
        Shelf.series => _db.visibleSeries(item.id.providerId, item.title),
        Shelf.live => false,
      };
    } catch (_) {
      return false;
    }
  }

  @override
  TitleDetails? cached(Listing item) {
    if (!visible(item)) return null;
    try {
      if (item.id.shelf == Shelf.series) {
        final rows = _db.seriesDetails(item.id.providerId, item.title);
        return rows == null
            ? null
            : _seriesDetails(item, rows.rows, rows.extras);
      }
      final v = _db.movieExtras(item.id.providerId, item.title);
      return v == null
          ? null
          : (
              seasons: null,
              summary: v.summary,
              year: v.year,
              duration: v.duration,
              rating: v.rating,
            );
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List> _read(Listing item, Uri uri) async {
    if (!visible(item)) throw ImportFailure.blocked;
    final call = _network.send(NetworkRequest(uri, allowRedirects: false));
    _active.add(call);
    try {
      final response = await call.response;
      if (response.status != 200) throw ImportFailure.unreachable;
      final result = BytesBuilder(copy: false);
      await for (final chunk in response.bytes) {
        if (result.length + chunk.length > 512 * 1024)
          throw ImportFailure.malformed;
        result.add(chunk);
      }
      if (!visible(item)) throw ImportFailure.blocked;
      return result.takeBytes();
    } finally {
      _active.remove(call);
      call.cancel();
    }
  }

  final _pending = <(ListingId, String), Future<TitleDetails>>{};

  @override
  Future<TitleDetails> refresh(Listing item) async {
    if (!visible(item)) throw ImportFailure.blocked;
    // Closing and reopening details must not allow an older request to
    // overwrite the latest saved result. Share only concurrent reads.
    final key = (item.id, item.title);
    final result = await (_pending[key] ??= _refresh(item).whenComplete(() {
      _pending.remove(key);
    }));
    if (!visible(item)) throw ImportFailure.blocked;
    return result;
  }

  Future<TitleDetails> _refresh(Listing item) async {
    if (!visible(item)) throw ImportFailure.blocked;
    try {
      final login = await _vault.read(VaultKey.login);
      final base = Uri.parse(login.server);
      final series = item.id.shelf == Shelf.series;
      final target = base.replace(
        path: base.path.replaceFirst(RegExp(r'/+$'), '') + '/player_api.php',
        queryParameters: {
          'username': login.username,
          'password': login.password,
          'action': series ? 'get_series_info' : 'get_vod_info',
          (series ? 'series_id' : 'vod_id'): item.id.providerId,
        },
      );
      if (!_policy.allowsForwarding(base, target)) throw ImportFailure.blocked;
      final body = jsonDecode(utf8.decode(await _read(item, target)));
      if (body is! Map || (!series && body['info'] is! Map))
        throw ImportFailure.malformed;
      final info = body['info'] is Map
          ? body['info'] as Map
          : const <String, Object?>{};
      String? field(String name) {
        final value = info[name];
        if (value is! String && value is! num) return null;
        final text = value.toString().trim();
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

      final prior = cached(item);
      if (series) {
        final rows = _parseEpisodes(body, item.id, login);
        if (!visible(item)) throw ImportFailure.blocked;
        if (rows.isEmpty && (prior?.seasons?.isNotEmpty ?? false))
          throw ImportFailure.unexpectedEmpty;
        final extras = TitleExtras(
          summary: field('plot') ?? field('description') ?? prior?.summary,
          year:
              field('year') ??
              field('releaseDate') ??
              field('releasedate') ??
              prior?.year,
          rating: field('rating') ?? prior?.rating,
        );
        _db.cacheEpisodes(item.id.providerId, item.title, rows, extras: extras);
        return _seriesDetails(item, rows, extras);
      }
      final metadata = body['movie_data'];
      for (final record in [body, info, if (metadata is Map) metadata]) {
        if (record.containsKey('stream_id') &&
            XtreamMapper(
                  Shelf.movies,
                  false,
                  login,
                ).listingId(record['stream_id']) !=
                item.id.providerId) {
          throw ImportFailure.malformed;
        }
      }
      final seconds = int.tryParse(field('duration_secs') ?? '');
      final runningTime =
          field('duration') ??
          (seconds != null && seconds > 0
              ? (seconds / Duration.secondsPerMinute).ceil().toString() + ' min'
              : null);
      final extras = TitleExtras(
        summary: field('plot') ?? field('description') ?? prior?.summary,
        duration: runningTime ?? prior?.duration,
        year: field('year') ?? field('releasedate') ?? prior?.year,
        rating: field('rating') ?? prior?.rating,
      );
      if ([
        extras.summary,
        extras.duration,
        extras.year,
        extras.rating,
      ].every((v) => v == null))
        throw ImportFailure.malformed;
      if (!visible(item)) throw ImportFailure.blocked;
      _db.cacheMovie(item.id.providerId, item.title, extras);
      return (
        seasons: null,
        summary: extras.summary,
        duration: extras.duration,
        year: extras.year,
        rating: extras.rating,
      );
    } catch (_) {
      throw ImportFailure.unreachable;
    }
  }

  @override
  Future<Uint8List?> poster(Listing item) async {
    final key = (item.id, item.title);
    final path = _references[key];
    if (path == null || !visible(item)) return null;
    final pending = _art[key] ??= _load(item, path);
    if (_art.length > 32) _art.remove(_art.keys.first);
    final bytes = await pending;
    return visible(item) && _references[key] == path ? bytes : null;
  }

  Future<Uint8List?> _load(Listing item, String path) async {
    try {
      final login = await _vault.read(VaultKey.login);
      final base = Uri.parse(login.server);
      final target = base.resolve(path);
      if (!ListingRow.publicArtwork(path) ||
          login.containsCredential(path) ||
          !_policy.allowsForwarding(base, target) ||
          _active.length >= 32)
        return null;
      return await _read(item, target);
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    _closed = true;
    for (final call in _active.toList()) {
      call.cancel();
    }
    _pending.clear();
    _art.clear();
    _references.clear();
  }
}
