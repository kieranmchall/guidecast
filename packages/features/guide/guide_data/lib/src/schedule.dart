part of '../guide_data.dart';

/// Read only the requested rows. Artwork is optional and never delays
/// schedule reads. No address or provider response is exposed to the UI.
final class LocalSchedule implements ScheduleSource {
  LocalSchedule(
    this._db,
    this._guide,
    this._network,
    this._vault,
    this._policy, {
    this.onlyChannel,
    this.target,
  });

  /// Search destinations show one authorised channel without fetching logos.
  final String? onlyChannel;
  final ({String title, DateTime start, LibrarySlot slot})? target;
  final LocalDatabase _db;
  final GuideRepository _guide;
  final NetworkClient _network;
  final CredentialVault _vault;
  final OriginPolicy _policy;
  final _references = <String, String>{};
  final _loading = <String, NetworkCall>{};
  final _cache = <String, Uint8List?>{};
  final _pending = <String, Completer<NetworkRequest?>>{};
  bool _reading = false;
  @override
  GuideFailure? readFailure;
  static const _maxBytes = 256 * 1024;
  @override
  Stream<void> get changes => _db.changes.map<void>((event) {
    if (event != DatabaseChange.guide && event != DatabaseChange.favourites)
      cancelLogos();
  });

  @override
  bool hasEarlier(String id, DateTime before) {
    // XMLTV has four-digit years. Include timezone and correction offsets
    // around year zero. Use the same restricted, mapped read as the grid.
    try {
      return _guide.read(id, DateTime.utc(-1), before).isNotEmpty;
    } on GuideFailure {
      return false;
    }
  }

  @override
  List<GuideChannel> readWindow(
    String? group,
    int offset,
    int limit,
    DateTime from,
    DateTime until,
  ) {
    try {
      readFailure = null;
      final id = onlyChannel;
      final rows = id == null
          ? _db.listings(
              LibraryPage(
                LibraryKind.live,
                group: group,
                offset: offset,
                limit: limit,
              ),
            )
          : <ListingRow>[
              if (offset == 0 && limit > 0)
                if (_db.search.listing(LibraryKey(LibraryKind.live, id))
                    case final row?)
                  row,
            ];
      final current = {for (final row in rows) row.id: row.artwork};
      // A catalogue refresh can replace or remove an image without
      // changing the channel ID. Cancel before exposing the new window.
      final ids = _references.keys
          .where((id) => current[id] == _references[id])
          .toSet();
      _references.removeWhere((id, _) => !ids.contains(id));
      for (final id in _pending.keys.toList()) {
        if (!ids.contains(id)) _discard(id);
      }
      _cache.removeWhere((id, _) => !ids.contains(id));
      for (final id in _loading.keys.toList()) {
        if (!ids.contains(id)) _loading.remove(id)?.cancel();
      }
      final videos = _db.channelVideos({for (final row in rows) row.id});
      final channels = <GuideChannel>[];
      for (final row in rows) {
        if (row.artwork case final String reference) {
          if (ListingRow.publicArtwork(reference))
            _references[row.id] = reference;
        }
        List<Programme> shows;
        try {
          shows = _guide.read(row.id, from, until);
        } on GuideFailure catch (error) {
          readFailure ??= error;
          shows = const [];
        }
        // The ordinary window is capped. Dense feeds can fill it with
        // earlier rows that overlap the selected instant. Resolve at most
        // one additional slot, verified against the current station and
        // offset on every read. Never fall through to a different show.
        final match = target;
        if (id != null && match != null) {
          final (:title, :start, :slot) = match;
          if (!_db.search.contains(id, title, start, slot)) return const [];
          final stop = start.add(slot.until.difference(slot.from));
          if (start.isBefore(until) && stop.isAfter(from)) {
            // Preserve the cached synopsis when present. Give the exact
            // match precedence over equal starts without displacing a later
            // programme when the viewer moves along the timeline.
            bool exact(Programme show) =>
                show.start == start && show.stop == stop && show.title == title;
            final selected = shows.where(exact).firstOrNull;
            shows = [
              selected ?? Programme(title, start, stop),
              for (final show in shows)
                if (!exact(show)) show,
            ];
          }
        }
        channels.add((
          id: row.id,
          label: row.title,
          quality: _summary(videos[row.id]),
          slots: scheduleSlots(from, until, shows),
        ));
      }
      return List.unmodifiable(channels);
    } catch (error) {
      throw _readError(error);
    }
  }

  static String? _summary(ChannelVideo? video) {
    if (video == null) return null;
    final details = [
      if (video.codec case final codec?) codec.label,
      if (video.width != null && video.height != null)
        '${video.width}×${video.height}',
      if (video.fps case final fps?)
        '${fps.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '')} fps',
    ];
    return details.isEmpty ? null : details.join(' · ');
  }

  void _discard(String id) {
    final pending = _pending.remove(id);
    if (pending != null && !pending.isCompleted) pending.complete(null);
  }

  NetworkRequest? _request(String id, ProviderCredentials login) {
    final reference = _references[id];
    if (reference == null || login.containsCredential(reference)) return null;
    final base = Uri.parse(login.server);
    final target = base.resolve(reference);
    if (login.containsCredential(target.toString())) return null;
    return _policy.artwork(base, target);
  }

  // Native vault calls are serial. Snapshot only the current window, then
  // coalesce all movement during a read into the next batch. Never retain
  // account values or let a new request use a read that predates it.
  Future<void> _resolveLogos() async {
    _reading = true;
    try {
      while (true) {
        final waiting = _pending.entries
            .where((e) => !e.value.isCompleted)
            .toList();
        if (waiting.isEmpty) return;
        ProviderCredentials? login;
        try {
          login = await _vault.read(VaultKey.login);
        } catch (_) {
          // A missing or inaccessible login leaves the fallback in place.
        }
        for (final entry in waiting) {
          if (_pending[entry.key] != entry.value) continue;
          NetworkRequest? request;
          try {
            if (login != null) request = _request(entry.key, login);
          } catch (_) {
            // One malformed reference cannot break the rest of the batch.
          }
          entry.value.complete(request);
        }
      }
    } finally {
      _reading = false;
    }
  }

  @override
  Future<Uint8List?> logo(String id) async {
    if (onlyChannel != null) return null;
    bool allowed() => _db.canAccessListing(LibraryKey(LibraryKind.live, id));
    if (!allowed()) return null;
    final reference = _references[id];
    if (reference == null || _cache.containsKey(id)) return _cache[id];
    // Reserve the row before reading the vault. Leaving and re-entering
    // the same window can restore an identical reference in the meantime.
    _discard(id);
    final token = _pending[id] = Completer<NetworkRequest?>();
    _loading.remove(id)?.cancel();
    NetworkCall? call;
    Uint8List? image;
    try {
      if (!_reading) unawaited(_resolveLogos());
      final request = await token.future;
      if (request == null ||
          _pending[id] != token ||
          _references[id] != reference ||
          !allowed())
        return null;
      call = _loading[id] = _network.send(request);
      final response = await call.response;
      if (response.status != 200) return null;
      final bytes = BytesBuilder(copy: false);
      await for (final part in response.bytes) {
        if (bytes.length + part.length > _maxBytes) return null;
        bytes.add(part);
      }
      if (bytes.isNotEmpty &&
          _pending[id] == token &&
          _loading[id] == call &&
          _references[id] == reference &&
          allowed()) {
        image = bytes.takeBytes();
        return image;
      }
    } catch (_) {
      // No diagnostics for untrusted image payloads.
    } finally {
      if (_pending[id] == token) _pending.remove(id);
      if (call != null && _loading[id] == call) {
        _loading.remove(id);
        _cache[id] = image;
      }
      call?.cancel();
    }
    return null;
  }

  @override
  void cancelLogos() {
    for (final id in _pending.keys.toList()) {
      _discard(id);
    }
    for (final call in _loading.values) {
      call.cancel();
    }
    _loading.clear();
    _cache.clear();
    _references.clear();
  }
}
