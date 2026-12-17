part of '../guide_data.dart';

/// Read only the requested rows. Artwork is optional and never delays
/// schedule reads. No address or provider response is exposed to the UI.
final class LocalSchedule implements ScheduleSource {
  LocalSchedule(
    this._db,
    this._guide,
    this._network,
    this._vault,
    this._policy,
  );
  final LocalDatabase _db;
  final GuideRepository _guide;
  final NetworkClient _network;
  final CredentialVault _vault;
  final OriginPolicy _policy;
  final _references = <String, String>{};
  final _loading = <String, NetworkCall>{};
  final _cache = <String, Uint8List?>{};
  final _pending = <String, Object>{};
  static const _maxBytes = 256 * 1024;
  @override
  Stream<void> get changes => _db.changes
      .where((e) => e != DatabaseChange.favourites)
      .map<void>((event) {
        if (event != DatabaseChange.guide) cancelLogos();
      });

  @override
  List<GuideChannel> readWindow(
    String? group,
    int offset,
    int limit,
    DateTime from,
    DateTime until,
  ) {
    try {
      final rows = _db.listings(
        LibraryPage(
          LibraryKind.live,
          group: group,
          offset: offset,
          limit: limit,
        ),
      );
      final current = {for (final row in rows) row.id: row.artwork};
      // A catalogue refresh can replace or remove an image without
      // changing the channel ID. Cancel before exposing the new window.
      final ids = _references.keys
          .where((id) => current[id] == _references[id])
          .toSet();
      _references.removeWhere((id, _) => !ids.contains(id));
      _pending.removeWhere((id, _) => !ids.contains(id));
      _cache.removeWhere((id, _) => !ids.contains(id));
      for (final id in _loading.keys.toList()) {
        if (!ids.contains(id)) _loading.remove(id)?.cancel();
      }
      final channels = <GuideChannel>[];
      for (final row in rows) {
        if (row.artwork case final String reference) {
          if (ListingRow.publicArtwork(reference))
            _references[row.id] = reference;
        }
        List<Programme> shows;
        try {
          shows = _guide.read(row.id, from, until);
        } on GuideFailure {
          shows = const [];
        }
        channels.add((
          id: row.id,
          label: row.title,
          slots: scheduleSlots(from, until, shows),
        ));
      }
      return List.unmodifiable(channels);
    } on DatabaseFailure {
      throw GuideFailure.storage;
    }
  }

  @override
  Future<Uint8List?> logo(String id) async {
    bool allowed() => _db.canAccessListing(LibraryKey(LibraryKind.live, id));
    if (!allowed()) return null;
    final reference = _references[id];
    if (reference == null || _cache.containsKey(id)) return _cache[id];
    // Reserve the row before reading the vault. Leaving and re-entering
    // the same window can restore an identical reference in the meantime.
    final token = _pending[id] = Object();
    _loading.remove(id)?.cancel();
    NetworkCall? call;
    Uint8List? image;
    try {
      final login = await _vault.read(VaultKey.login);
      if (_pending[id] != token ||
          _references[id] != reference ||
          !allowed() ||
          login.containsCredential(reference))
        return null;
      final base = Uri.parse(login.server);
      final target = base.resolve(reference);
      if (!_policy.allowsForwarding(base, target) ||
          login.containsCredential(target.toString()))
        return null;
      call = _loading[id] = _network.send(NetworkRequest(target));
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
    _pending.clear();
    for (final call in _loading.values) {
      call.cancel();
    }
    _loading.clear();
    _cache.clear();
    _references.clear();
  }
}
