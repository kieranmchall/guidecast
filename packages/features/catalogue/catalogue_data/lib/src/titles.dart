part of '../catalogue_data.dart';

typedef _PosterKey = (ListingId, String, String);

final class _PosterLoad {
  _PosterLoad(this.item, this.path);
  final Listing item;
  final String path;
  _PosterKey get key => (item.id, item.title, path);
  final result = Completer<Uint8List?>();
  NetworkCall? call;
  int consumers = 0;
}

/// Artwork references stay in data. Neither endpoint nor login enters UI state.
final class XtreamTitles implements TitleRepository {
  XtreamTitles(this._db, this._network, this._vault, this._policy) {
    _changes = _db.changes.listen((change) {
      if (change == DatabaseChange.groups ||
          change == DatabaseChange.reset ||
          change == DatabaseChange.catalogue) {
        _generation++;
        if (change != DatabaseChange.groups) _references = Expando<String>();
        _clearArt();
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
  // Cache eviction must never revoke another tile's pending read.
  final _art = <_PosterKey, Uint8List>{};
  final _loads = <_PosterKey, _PosterLoad>{};
  final _waiting = <_PosterLoad>{};
  int _loading = 0;
  static const _parallel = 8;
  final _active = <NetworkCall>{};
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
    _PosterLoad? artwork,
  }) async {
    if (!visible(item)) throw ImportFailure.blocked;
    final call = _network.send(request);
    artwork?.call = call;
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
      artwork?.call = null;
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
  Future<Uint8List?> poster(Listing item, {Future<void>? released}) async {
    final path = _references[item];
    if (path == null || !visible(item)) return null;
    final key = (item.id, item.title, path);
    final generation = _generation;
    final cached = _art.remove(key);
    if (cached != null) _art[key] = cached;
    // Recheck access after the asynchronous handoff, including cache hits.
    final bytes = await (cached == null
        ? _request(item, path, released)
        : Future.value(cached));
    return generation == _generation && visible(item) ? bytes : null;
  }

  Future<Uint8List?> _request(
    Listing item,
    String path,
    Future<void>? released,
  ) {
    final key = (item.id, item.title, path);
    final load = _loads.putIfAbsent(key, () {
      final next = _PosterLoad(item, path);
      _waiting.add(next);
      return next;
    });
    load.consumers++;
    _drain();
    if (released == null) return load.result.future;
    return Future.any([
      load.result.future,
      released.then((_) {
        if (--load.consumers == 0 && !load.result.isCompleted) _cancel(load);
        return null;
      }),
    ]);
  }

  void _cancel(_PosterLoad load) {
    _waiting.remove(load);
    _loads.remove(load.key);
    load.result.complete(null);
    load.call?.cancel();
  }

  void _clearArt() {
    for (final load in _loads.values.toList()) {
      _cancel(load);
    }
    _art.clear();
  }

  void _drain() {
    while (_loading < _parallel && _waiting.isNotEmpty) {
      final next = _waiting.first;
      _waiting.remove(next);
      _loading++;
      unawaited(_load(next));
    }
  }

  Future<void> _load(_PosterLoad load) async {
    Uint8List? bytes;
    try {
      final login = await _vault.read(VaultKey.login);
      final base = Uri.parse(login.server);
      final path = load.path;
      final target = base.resolve(path);
      if (load.result.isCompleted ||
          !ListingRow.publicArtwork(path) ||
          login.containsCredential(path) ||
          login.containsCredential(target.toString()))
        return;
      final request = _policy.artwork(base, target);
      bytes = await _read(load.item, request, artwork: load);
    } catch (_) {
      // A failed poster keeps the fallback. Do not requeue it.
    } finally {
      if (!load.result.isCompleted) {
        _loads.remove(load.key);
        if (bytes != null && bytes.isNotEmpty) {
          _art[load.key] = bytes;
          if (_art.length > 32) _art.remove(_art.keys.first);
        }
        load.result.complete(bytes);
      }
      _loading--;
      _drain();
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
    _clearArt();
  }
}
