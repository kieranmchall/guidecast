part of '../catalogue_data.dart';

/// Artwork references stay in data. Neither endpoint nor login enters UI state.
final class XtreamMovies implements MovieRepository {
  XtreamMovies(this._db, this._network, this._vault, this._policy);
  final LocalDatabase _db;
  final NetworkClient _network;
  final CredentialVault _vault;
  final OriginPolicy _policy;
  final _references = <(String, String), String>{};
  final _art = <(String, String), Future<Uint8List?>>{};
  final _active = <NetworkCall>{};
  bool _closed = false;
  void remember(List<ListingRow> rows) {
    for (final row in rows) {
      final key = (row.id, row.title);
      if (_references.remove(key) != row.artwork) _art.remove(key);
      if (row.artwork case final path?) _references[key] = path;
      if (_references.length > 120) _references.remove(_references.keys.first);
    }
  }

  @override
  bool visible(Listing movie) {
    try {
      return !_closed &&
          movie.id.shelf == Shelf.movies &&
          _db.visibleMovie(movie.id.providerId, movie.title);
    } catch (_) {
      return false;
    }
  }

  @override
  MovieDetails? cached(Listing movie) {
    if (!visible(movie)) return null;
    try {
      final v = _db.movieExtras(movie.id.providerId, movie.title);
      return v == null
          ? null
          : (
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

  @override
  Future<MovieDetails> refresh(Listing movie) async {
    if (!visible(movie)) throw ImportFailure.blocked;
    try {
      final login = await _vault.read(VaultKey.login);
      final base = Uri.parse(login.server);
      final target = base.replace(
        path: base.path.replaceFirst(RegExp(r'/+$'), '') + '/player_api.php',
        queryParameters: {
          'username': login.username,
          'password': login.password,
          'action': 'get_vod_info',
          'vod_id': movie.id.providerId,
        },
      );
      if (!_policy.allowsForwarding(base, target)) throw ImportFailure.blocked;
      final body = jsonDecode(utf8.decode(await _read(movie, target)));
      if (body is! Map || body['info'] is! Map) throw ImportFailure.malformed;
      final info = body['info'] as Map;
      final metadata = body['movie_data'];
      for (final record in [body, info, if (metadata is Map) metadata]) {
        if (record.containsKey('stream_id') &&
            XtreamMapper(
                  Shelf.movies,
                  false,
                  login,
                ).listingId(record['stream_id']) !=
                movie.id.providerId) {
          throw ImportFailure.malformed;
        }
      }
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

      final prior = cached(movie);
      final seconds = int.tryParse(field('duration_secs') ?? '');
      final runningTime =
          field('duration') ??
          (seconds != null && seconds > 0
              ? (seconds / Duration.secondsPerMinute).ceil().toString() + ' min'
              : null);
      final extras = MovieExtras(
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
      if (!visible(movie)) throw ImportFailure.blocked;
      _db.cacheMovie(movie.id.providerId, movie.title, extras);
      return (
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
  Future<Uint8List?> poster(Listing movie) async {
    final key = (movie.id.providerId, movie.title);
    final path = _references[key];
    if (path == null || !visible(movie)) return null;
    final pending = _art[key] ??= _load(movie, path);
    if (_art.length > 32) _art.remove(_art.keys.first);
    final bytes = await pending;
    return visible(movie) && _references[key] == path ? bytes : null;
  }

  Future<Uint8List?> _load(Listing movie, String path) async {
    try {
      final login = await _vault.read(VaultKey.login);
      final base = Uri.parse(login.server);
      final target = base.resolve(path);
      if (!ListingRow.publicArtwork(path) ||
          login.containsCredential(path) ||
          !_policy.allowsForwarding(base, target) ||
          _active.length >= 32)
        return null;
      return await _read(movie, target);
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
    _art.clear();
    _references.clear();
  }
}
