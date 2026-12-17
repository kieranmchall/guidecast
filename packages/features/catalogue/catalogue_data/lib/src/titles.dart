part of '../catalogue_data.dart';

/// Artwork references stay in data. Neither endpoint nor login enters UI state.
final class XtreamTitles implements TitleRepository {
  XtreamTitles(this._db, this._network, this._vault, this._policy) {
    _changes = _db.changes.listen((change) {
      if (change == DatabaseChange.groups ||
          change == DatabaseChange.reset ||
          change == DatabaseChange.catalogue) {
        _generation++;
        if (change != DatabaseChange.groups) _references = Expando<String>();
        for (final call in _images.toList()) {
          call.cancel();
        }
        _art.clear();
      }
    });
  }
  late final StreamSubscription<DatabaseChange> _changes;
  int _generation = 0;
  final LocalDatabase _db;
  final NetworkClient _network;
  final CredentialVault _vault;
  final OriginPolicy _policy;
  // A long browse can evict the first page's paths while the UI still owns
  // those listings. Associate paths with their projections until released.
  var _references = Expando<String>();
  final _art = <(ListingId, String, String), Future<Uint8List?>>{};
  final _active = <NetworkCall>{};
  final _images = <NetworkCall>{};
  bool _closed = false;
  void _remember(Listing item, String? path) {
    if (path != null) _references[item] = path;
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

  Future<Uint8List> _read(
    Listing item,
    NetworkRequest request, {
    bool artwork = false,
  }) async {
    if (!visible(item)) throw ImportFailure.blocked;
    if (artwork && _images.length >= 32) {
      final oldest = _images.first;
      _images.remove(oldest);
      oldest.cancel();
    }
    final call = _network.send(request);
    if (artwork) _images.add(call);
    _active.add(call);
    try {
      final response = await call.response;
      if (response.status == 401 || response.status == 403) {
        throw ImportFailure.denied;
      }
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
      _images.remove(call);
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
      final body = jsonDecode(
        utf8.decode(
          await _read(item, NetworkRequest(target, allowRedirects: false)),
        ),
      );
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
    } catch (error) {
      throw _importFailure(error);
    }
  }

  @override
  Future<Uint8List?> poster(Listing item) async {
    final path = _references[item];
    if (path == null || !visible(item)) return null;
    final key = (item.id, item.title, path);
    final generation = _generation;
    final pending = _art.remove(key) ?? _load(item, path, generation);
    _art[key] = pending;
    if (_art.length > 32) _art.remove(_art.keys.first);
    final bytes = await pending;
    if (bytes == null && identical(_art[key], pending)) _art.remove(key);
    return generation == _generation && visible(item) ? bytes : null;
  }

  Future<Uint8List?> _load(Listing item, String path, int generation) async {
    try {
      final login = await _vault.read(VaultKey.login);
      final base = Uri.parse(login.server);
      final target = base.resolve(path);
      if (generation != _generation ||
          !ListingRow.publicArtwork(path) ||
          login.containsCredential(path) ||
          login.containsCredential(target.toString()))
        return null;
      final request = _policy.artwork(base, target);
      return await _read(item, request, artwork: true);
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    _closed = true;
    _changes.cancel();
    for (final call in _active.toList()) {
      call.cancel();
    }
    _pending.clear();
    _art.clear();
    _images.clear();
  }
}
