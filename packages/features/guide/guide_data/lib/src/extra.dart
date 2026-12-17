part of '../guide_data.dart';

/// Validate a complete stream before changing the vault. A failed database
/// publication restores the previous address and rolls back its staging.
final class ExtraGuide implements ExtraGuideRepository {
  ExtraGuide(
    this._db,
    NetworkClient network,
    this._vault, {
    DateTime Function() now = DateTime.now,
  }) : _transfer = GuideTransfer(network),
       _now = now;
  final LocalDatabase _db;
  final CredentialVault _vault;
  final GuideTransfer _transfer;
  final DateTime Function() _now;
  bool _closed = false, _busy = false;
  static const _source = GuideSource.extra;

  @override
  DateTime? get saved {
    try {
      return _db.guideSuccess(_source);
    } on DatabaseFailure {
      throw GuideFailure.storage;
    }
  }

  @override
  Future<void> replace(String address) => _change(address: address);
  @override
  Future<void> refresh() => _change();
  @override
  Future<void> remove() => _change(remove: true);

  Future<GuideAddress?> _read() async {
    try {
      return await _vault.read(VaultKey.guide);
    } on VaultFailure catch (failure) {
      if (failure == VaultFailure.missing) return null;
      rethrow;
    }
  }

  Future<void> _store(GuideAddress? address) =>
      address == null ? _vault.delete(VaultKey.guide) : _vault.replace(address);

  Future<void> _change({String? address, bool remove = false}) async {
    if (_closed) throw GuideFailure.cancelled;
    if (_busy) throw GuideFailure.unavailable;
    _busy = true;
    BatchLoad<GuideEntry>? tx;
    try {
      final old = await _read();
      if (_closed) throw GuideFailure.cancelled;
      if (remove) {
        if (old != null) await _store(null);
        try {
          if (_closed) throw GuideFailure.cancelled;
          _db.removeExtraGuide();
        } catch (_) {
          if (old != null) await _store(old);
          rethrow;
        }
        return;
      }
      final raw = address ?? old?.url;
      if (raw == null || raw.length > 8192 || raw.trim() != raw)
        throw GuideFailure.invalid;
      final uri = Uri.tryParse(raw);
      if (uri == null || !OriginPolicy().allows(uri))
        throw GuideFailure.invalid;
      final candidate = GuideAddress(raw);
      final echoes = SecretEchoCheck({
        uri.host,
        ...uri.pathSegments.where((value) => value.isNotEmpty),
        ...uri.queryParametersAll.keys,
        for (final list in uri.queryParametersAll.values) ...list,
      });
      tx = _db.beginGuideLoad(_source);
      final check = _CheckedBatch(tx);
      await _transfer._fetch(uri, echoes, check);
      if (!check.valid) throw GuideFailure.invalid;
      if (_closed) throw GuideFailure.cancelled;
      final changed = address != null && address != old?.url;
      if (changed) await _store(candidate);
      try {
        if (_closed) throw GuideFailure.cancelled;
        await check.finish(success: _now().toUtc());
      } catch (_) {
        if (changed) await _store(old);
        rethrow;
      }
    } on GuideFailure {
      rethrow;
    } on FormatException {
      throw GuideFailure.invalid;
    } on VaultFailure {
      throw GuideFailure.storage;
    } on DatabaseFailure catch (error) {
      throw error == DatabaseFailure.invalid
          ? GuideFailure.invalid
          : GuideFailure.storage;
    } catch (_) {
      throw GuideFailure.storage;
    } finally {
      _busy = false;
      tx?.rollback();
    }
  }

  @override
  void cancel() {
    _closed = true;
    _transfer.cancel();
  }
}

final class _CheckedBatch implements BatchLoad<GuideEntry> {
  _CheckedBatch(this._tx);
  final BatchLoad<GuideEntry> _tx;
  // Track distinct IDs only. A programme can precede its station or a
  // later duplicate can invalidate what initially appeared to be a match.
  static const _maxIds = 100000;
  final _stations = <String, int>{};
  final _shows = <String>{};
  bool get valid => _shows.any((id) => _stations[id] == 1);
  @override
  Future<void> add(List<GuideEntry> rows) {
    for (final row in rows) {
      final id = row.channel;
      if (row is GuideStation) {
        _stations[id] = (_stations[id] ?? 0) + 1;
      } else {
        _shows.add(id);
      }
      if (_shows.length > _maxIds || _stations.length > _maxIds)
        throw GuideFailure.invalid;
    }
    return _tx.add(rows);
  }

  @override
  Future<void> finish({DateTime? success}) => _tx.finish(success: success);
  @override
  void rollback() => _tx.rollback();
}
