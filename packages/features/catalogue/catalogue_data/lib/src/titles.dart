part of '../catalogue_data.dart';

typedef _PosterKey = (ListingId, String, String);

final class _PosterLoad {
  _PosterLoad(this.item, this.path);
  final Listing item;
  final String path;
  _PosterKey get key => (item.id, item.title, path);
  var stage = PosterStage.original;
  bool recovering = false;
  String? refusedSource;
  final result = Completer<PosterResult?>();
  NetworkCall? call;
  int consumers = 0;
}

/// Artwork references stay in data. Neither endpoint nor login enters UI state.
final class XtreamTitles implements TitleRepository {
  XtreamTitles(
    this._db,
    this._network,
    this._vault,
    this._policy, {
    Future<PosterCause?> Function(PosterResult)? checkPoster,
  }) : _checkPoster = checkPoster {
    _changes = _db.changes.listen((change) {
      if (change == DatabaseChange.groups ||
          change == DatabaseChange.reset ||
          change == DatabaseChange.catalogue) {
        _generation++;
        if (change != DatabaseChange.groups)
          _references = Expando<(String?, ArtworkRejection?)>();
        _clearArt();
      }
    });
  }
  late final StreamSubscription<DatabaseChange> _changes;
  int _generation = 0;
  final _revoked = StreamController<void>.broadcast();
  final LocalDatabase _db;
  final NetworkClient _network;
  final CredentialVault _vault;
  final OriginPolicy _policy;
  final Future<PosterCause?> Function(PosterResult)? _checkPoster;
  // A long browse can evict the first page's paths while the UI still owns
  // those listings. Associate paths with their projections until released.
  var _references = Expando<(String?, ArtworkRejection?)>();
  // Cache eviction must never revoke another tile's pending read.
  final _art = <_PosterKey, PosterResult>{};
  // Remember fixed limits independently of the much smaller byte cache.
  // A recovered card can go straight to the smaller width after eviction.
  final _sizes =
      <_PosterKey, ({PosterStage stage, PosterCause cause, bool trySmaller})>{};
  final _loads = <_PosterKey, _PosterLoad>{};
  final _waiting = <_PosterLoad>{};
  int _loading = 0;
  static const _parallel = 8;
  static const _metadataLimit = 512 * 1024;
  static const _posterLimit = 512 * 1024;
  static final _tmdbPoster = RegExp(
    r'^/t/p/(original|w500|w780|w1280|w600_and_h900_bestv2)/'
    r'((?:[a-zA-Z0-9_-]|%20)+\.[a-zA-Z]{3,4})$',
  );
  final _active = <NetworkCall>{};
  bool _closed = false;
  void _remember(Listing item, ListingRow row) {
    if (row.artwork != null || row.artworkRejection != null) {
      _references[item] = (row.artwork, row.artworkRejection);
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

  PosterCause _posterCause(NetworkRefusal? reason) => switch (reason) {
    NetworkRefusal.redirectDisabled => PosterCause.redirect,
    NetworkRefusal.redirectLoop => PosterCause.redirectLoop,
    NetworkRefusal.redirectLimit => PosterCause.redirectLimit,
    NetworkRefusal.redirectDowngrade => PosterCause.redirectDowngrade,
    NetworkRefusal.redirectAmbiguous => PosterCause.redirectAmbiguous,
    NetworkRefusal.privateReference => PosterCause.privateReference,
    NetworkRefusal.nonPublicAddress => PosterCause.nonPublicAddress,
    NetworkRefusal.noAddress => PosterCause.noAddress,
    NetworkRefusal.posterOrigin => PosterCause.blockedOrigin,
    NetworkRefusal.invalidLiteral => PosterCause.invalidLiteral,
    NetworkRefusal.restrictedLiteral => PosterCause.restrictedLiteral,
    NetworkRefusal.posterPort => PosterCause.posterPort,
    NetworkRefusal.providerMismatch => PosterCause.providerMismatch,
    NetworkRefusal.redirectInvalidLiteral => PosterCause.redirectInvalidLiteral,
    NetworkRefusal.redirectRestrictedLiteral =>
      PosterCause.redirectRestrictedLiteral,
    NetworkRefusal.redirectPosterPort => PosterCause.redirectPosterPort,
    NetworkRefusal.redirectProviderMismatch =>
      PosterCause.redirectProviderMismatch,
    null => PosterCause.unsafe,
  };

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
        if (artwork != null) throw PosterCause.denied;
        throw ImportFailure.denied;
      }
      if (artwork != null &&
          (response.status == 429 ||
              response.status == 509 ||
              response.headers['retry-after'].isNotEmpty)) {
        throw PosterCause.backoff;
      }
      if (artwork != null &&
          (response.status == 404 || response.status == 410)) {
        throw PosterCause.missing;
      }
      if (response.status != 200) {
        if (artwork != null) throw PosterCause.response;
        throw ImportFailure.unreachable;
      }
      final limit = artwork == null ? _metadataLimit : _posterLimit;
      final result = BytesBuilder(copy: false);
      await for (final chunk in response.bytes) {
        if (result.length + chunk.length > limit) {
          if (artwork != null) throw PosterCause.oversized;
          throw ImportFailure.malformed;
        }
        result.add(chunk);
      }
      if (!visible(item)) throw ImportFailure.blocked;
      return result.takeBytes();
    } on NetworkFailure catch (failure) {
      if (artwork == null || failure != NetworkFailure.refused) rethrow;
      throw _posterCause(call.refusal);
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

  /// For byte-only consumers. Presentation keeps the full [loadPoster] result.
  Future<Uint8List?> poster(Listing item, {Future<void>? released}) async =>
      (await loadPoster(item, released: released))?.bytes;

  @override
  Future<PosterResult?> loadPoster(
    Listing item, {
    Future<void>? released,
  }) async {
    final reference = _references[item];
    if (reference == null || !visible(item)) return null;
    final (path, rejection) = reference;
    if (path == null) {
      return PosterResult.failed(PosterStage.original, switch (rejection) {
        ArtworkRejection.private => PosterCause.importPrivate,
        ArtworkRejection.invalid => PosterCause.importInvalid,
        null => PosterCause.unknown,
      });
    }
    final key = (item.id, item.title, path);
    final generation = _generation;
    final size = _sizes.remove(key);
    if (size != null) _sizes[key] = size;
    final cached = _art.remove(key);
    if (cached != null) _art[key] = cached;
    final failure = size != null && !size.trySmaller
        ? PosterResult.failed(size.stage, size.cause)
        : null;
    // Recheck access after the asynchronous handoff, including cache hits.
    final result = await (cached == null && failure == null
        ? _request(item, path, released)
        : Future.value(cached ?? failure));
    return generation == _generation && visible(item) ? result : null;
  }

  Future<PosterResult?> _request(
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
    _revoked.add(null);
    for (final load in _loads.values.toList()) {
      _cancel(load);
    }
    _art.clear();
    _sizes.clear();
  }

  void _drain() {
    while (_loading < _parallel && _waiting.isNotEmpty) {
      final next = _waiting.first;
      _waiting.remove(next);
      _loading++;
      unawaited(_load(next));
    }
  }

  Future<Uint8List> _readPoster(
    _PosterLoad load,
    ProviderCredentials login,
  ) async {
    final base = Uri.tryParse(login.server);
    if (base == null) throw PosterCause.vaultInvalid;
    final access = PosterAccess(
      provider: base,
      active: () => !load.result.isCompleted && visible(load.item),
      publicReference: ListingRow.publicPoster,
      containsCredential: login.containsCredential,
    );
    NetworkRequest checked(String path) {
      if (!ListingRow.publicPoster(path)) throw PosterCause.unsafe;
      if (login.containsCredential(path)) throw PosterCause.privateReference;
      try {
        final target = base.resolve(path);
        if (login.containsCredential(target.toString())) {
          throw PosterCause.privateReference;
        }
        final reason = _policy.posterRefusal(access, target);
        if (reason != null) {
          // Only a refusal here proves the original never left the device.
          // Never reconstruct a provider URL or disclose a redirect target.
          if (load.stage == PosterStage.original &&
              path == load.path &&
              !path.startsWith('/')) {
            load.refusedSource = _displaySource(path, target, load.item.title);
          }
          throw _posterCause(reason);
        }
        return NetworkRequest.anonymousArtwork(target, poster: access);
      } on FormatException {
        // Port parsing can also fail lazily during the policy check.
        throw PosterCause.invalidReference;
      }
    }

    Future<Uint8List> read(NetworkRequest request) async {
      if (load.result.isCompleted) throw NetworkFailure.cancelled;
      final bytes = await _read(load.item, request, artwork: load);
      final check = _checkPoster;
      if (bytes.isNotEmpty && check != null) {
        final failure = await check(PosterResult.loaded(load.stage, bytes));
        if (failure != null) throw failure;
      }
      return bytes;
    }

    // Validate the stored spelling even on a recovery hit. Never derive a
    // request from a redirect or treat the account server as an image CDN.
    final original = checked(load.path);
    final uri = original.uri;
    final match =
        uri.origin != base.origin && uri.origin == 'https://image.tmdb.org'
        ? _tmdbPoster.firstMatch(uri.path)
        : null;
    if (match == null) return read(original);
    NetworkRequest width(String size) =>
        checked(uri.replace(path: '/t/p/$size/${match[2]}').toString());

    Future<Uint8List> preferred() async {
      if (match[1] != 'w500') {
        load.stage = PosterStage.thumbnail;
        try {
          return await read(width('w500'));
        } on PosterCause catch (failure) {
          if (failure != PosterCause.missing || load.result.isCompleted)
            rethrow;
          load.stage = PosterStage.originalAfterMissing;
        }
      }
      return read(original);
    }

    final prior = _sizes[load.key];
    if (prior == null) {
      try {
        return await preferred();
      } on PosterCause catch (failure) {
        if (!failure.sizeLimit || load.result.isCompleted) rethrow;
        _rememberSize(load, failure, trySmaller: true);
      }
    }
    // One smaller rendition, never a larger original after a size refusal.
    final previous = _sizes[load.key]!;
    load.recovering = true;
    load.stage = PosterStage.thumbnail;
    try {
      return await read(width('w342'));
    } on PosterCause catch (failure) {
      if (failure != PosterCause.missing) rethrow;
      load.stage = previous.stage;
      throw previous.cause;
    }
  }

  // The static-image and credential checks above are necessary but arbitrary
  // directory names and opaque file identifiers can still be bearer tokens.
  // Preserve only known artwork words or the already visible title.
  static final _artWord = RegExp(
    r'^(?:art|artwork|images?|img|covers?|posters?|static|assets|thumbs?|'
    r'thumbnail|original|card|t|p|w[0-9]{2,4})$',
    caseSensitive: false,
  );
  static final _sensitive = RegExp(
    r'token|secret|private|pass|credential|session|auth|key|'
    r'signature|bearer|access|hmac|signed|jwt|cookie|login|user|nonce|'
    r'pwd|sid|otp|(?:^|[.-])(?:pin|uid|usr|sig|sess|sso)(?:[.0-9-]|$)',
    caseSensitive: false,
  );

  String? _displaySource(String path, Uri target, String title) {
    final host = target.host;
    if (_sensitive.hasMatch(host) ||
        !host.contains(':') &&
            host
                .split('.')
                .any(
                  (part) =>
                      part.isEmpty ||
                      part.length > 24 ||
                      RegExp(r'[0-9].*[a-z].*[0-9]|[a-z].*[0-9].*[a-z]')
                          .hasMatch(part),
                )) {
      return null;
    }
    final start = path.indexOf('/', path.indexOf('://') + 3);
    final parts = path.substring(start + 1).split('/');
    final file = parts.removeLast();
    final dot = file.lastIndexOf('.');
    final stem = file.substring(0, dot);
    final name =
        _artWord.hasMatch(stem) ||
            (!_sensitive.hasMatch(stem) && stem.replaceAll('%20', ' ') == title)
        ? stem
        : '…';
    return path.substring(0, start + 1) +
        [
          for (final part in parts) _artWord.hasMatch(part) ? part : '…',
          name + file.substring(dot),
        ].join('/');
  }

  bool _currentArtwork(Listing item, int generation) {
    if (generation != _generation || !visible(item)) return false;
    // Publication is synchronous, but the change stream may still be queued.
    // Compare the full reference in data, never the masked display text.
    final original = _references[item]?.$1;
    if (original == null) return false;
    try {
      final row = _db.search.listing(
        LibraryKey(_kind(item.id.shelf), item.id.providerId),
      );
      return row != null && row.title == item.title && row.artwork == original;
    } catch (_) {
      return false;
    }
  }

  bool _transient(PosterCause cause) => switch (cause) {
    PosterCause.offline ||
    PosterCause.timeout ||
    PosterCause.interrupted ||
    PosterCause.noAddress ||
    PosterCause.response => true,
    _ => false,
  };

  void _rememberSize(
    _PosterLoad load,
    PosterCause cause, {
    bool trySmaller = false,
  }) {
    _sizes[load.key] = (
      stage: load.stage,
      cause: cause,
      trySmaller: trySmaller,
    );
    if (_sizes.length > 256) _sizes.remove(_sizes.keys.first);
  }

  Future<void> _load(_PosterLoad load) async {
    PosterResult? result;
    try {
      final login = await _vault.read(VaultKey.login);
      if (load.result.isCompleted) return;
      final bytes = await _readPoster(load, login);
      result = bytes.isEmpty
          ? PosterResult.failed(load.stage, PosterCause.empty)
          : PosterResult.loaded(load.stage, bytes);
    } catch (error) {
      // Do not expose references, responses or account errors to the view.
      final cause = switch (error) {
        ImportFailure.blocked ||
        NetworkFailure.closed ||
        NetworkFailure.cancelled => null,
        PosterCause reason => reason,
        NetworkFailure.refused => PosterCause.unsafe,
        NetworkFailure.tls => PosterCause.tls,
        NetworkFailure.offline => PosterCause.offline,
        NetworkFailure.timeout => PosterCause.timeout,
        NetworkFailure.interrupted => PosterCause.interrupted,
        NetworkFailure.invalidResponse => PosterCause.invalidResponse,
        VaultFailure failure => switch (failure) {
          VaultFailure.missing => PosterCause.vaultMissing,
          VaultFailure.denied => PosterCause.vaultDenied,
          VaultFailure.inaccessible => PosterCause.vaultInaccessible,
          VaultFailure.invalid => PosterCause.vaultInvalid,
          VaultFailure.failed => PosterCause.vaultFailed,
          VaultFailure.cleanupRequired => PosterCause.vaultCleanupRequired,
          VaultFailure.closed => null,
        },
        _ => PosterCause.unknown,
      };
      if (cause != null) {
        final source = load.refusedSource;
        final generation = _generation;
        final item = load.item;
        result = PosterResult.failed(
          load.stage,
          cause,
          localAddress: source == null
              ? null
              : (
                  reveal: () =>
                      _currentArtwork(item, generation) ? source : null,
                  revoked: _revoked.stream,
                ),
        );
      }
    } finally {
      if (!load.result.isCompleted) {
        _loads.remove(load.key);
        if (result != null && result.bytes != null) {
          _art[load.key] = result;
          if (_art.length > 32) _art.remove(_art.keys.first);
        }
        // A refused or invalid smaller rendition is terminal too. A later
        // remount must not repeat the request or discard the precise cause.
        final failure = result?.failure;
        if (failure != null &&
            (failure.sizeLimit || load.recovering && !_transient(failure))) {
          _rememberSize(load, failure);
        }
        load.result.complete(result);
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
    unawaited(_revoked.close());
  }
}
