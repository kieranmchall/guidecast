part of '../playback_data.dart';

/// Optional private storage for one library. Install only with explicit
/// permission to retain confirmed downloads across launches. All methods
/// operate on a preloaded, bounded snapshot (at most four 256 KiB files).
/// The host provides private storage and flushes changes outside playback.
/// Evict the oldest confirmation first, preserving order across launches.
/// Never perform I/O here or resolve a slot as a service or media address.
abstract interface class SubtitleArchive {
  List<int>? read(String slot);
  void write(String slot, List<int> bytes);
  void remove(String slot);
  void clear();
}

/// One record in a private snapshot. The ordinal is local to that snapshot.
/// Only the current database binding and grant can authorise reuse.
final class SubtitleArchiveEntry {
  const SubtitleArchiveEntry({
    required this.order,
    required this.slot,
    required this.bytes,
  });
  final int order;
  final String slot;
  final List<int> bytes;
}

/// In-memory snapshot for an authorised host. Persist the complete [snapshot]
/// together, including order. Directory enumeration and access time cannot
/// establish which selection the database will retire next.
final class OrderedSubtitleArchive implements SubtitleArchive {
  OrderedSubtitleArchive([List<SubtitleArchiveEntry> saved = const []]) {
    if (saved.length > SubtitleChoices.archiveLimit) {
      throw SubtitleSearchProblem.fileRead;
    }
    final entries = saved.toList()..sort((a, b) => a.order.compareTo(b.order));
    var previous = -1;
    for (final entry in entries) {
      if (entry.order <= previous ||
          entry.order >= SubtitleChoices.archiveLimit ||
          _files.containsKey(entry.slot)) {
        throw SubtitleSearchProblem.fileRead;
      }
      _files[entry.slot] = _copy(
        entry.slot,
        entry.bytes,
        SubtitleSearchProblem.fileRead,
      );
      previous = entry.order;
    }
  }

  static final _valid = RegExp(r'^[a-f0-9]{64}$');
  final _files = <String, List<int>>{};

  static List<int> _copy(
    String slot,
    List<int> bytes,
    SubtitleSearchProblem problem,
  ) {
    if (!_valid.hasMatch(slot) ||
        bytes.isEmpty ||
        bytes.length > SubtitleDocument.maxBytes) {
      throw problem;
    }
    final copy = List<int>.unmodifiable(bytes);
    if (copy.any((byte) => byte < 0 || byte > 255)) throw problem;
    return copy;
  }

  List<SubtitleArchiveEntry> get snapshot => [
    for (final (order, file) in _files.entries.indexed)
      SubtitleArchiveEntry(order: order, slot: file.key, bytes: file.value),
  ];

  @override
  List<int>? read(String slot) => _files[slot];

  @override
  void write(String slot, List<int> bytes) {
    final copy = _copy(slot, bytes, SubtitleSearchProblem.archiveWrite);
    _files.remove(slot);
    if (_files.length == SubtitleChoices.archiveLimit) {
      _files.remove(_files.keys.first);
    }
    _files[slot] = copy;
  }

  @override
  void remove(String slot) => _files.remove(slot);

  @override
  void clear() => _files.clear();
}

extension _Archive on SessionSubtitleDirectory {
  // A fresh random generation per confirmation. The database holds only
  // this nonce and a proof bound to the private library and current grant.
  String _proof(_SubtitleGrant grant, String nonce) {
    final scope = _session._libraryScope?.id ?? '';
    final context =
        'subtitle:1|$_installation|$scope|$nonce|'
        '${grant.expiry.microsecondsSinceEpoch}';
    return Hmac(
      sha256,
      grant.fingerprint.bytes,
    ).convert(context.codeUnits).toString();
  }

  String _slot(SubtitleKey key, String digest, SubtitleBinding link) {
    final item = key.item;
    final context =
        '${link.proof}|${item.listing.kind.name}|${item.listing.id}|'
        '${item.episodeId ?? ''}|${key.fingerprint}|$digest';
    return sha256.convert(context.codeUnits).toString();
  }

  SubtitleBinding _bind(_ReplayFile file, String digest) {
    _check(file);
    if (sha256.convert(file.bytes).toString() != digest) {
      throw SubtitleSearchProblem.fileChanged;
    }
    final nonce = sha256
        .convert(VaultAccount.generate().id.codeUnits)
        .toString();
    return (nonce: nonce, proof: _proof(file.grant, nonce));
  }

  // Retire durable authority before invoking an external cleanup callback.
  // A stale snapshot left by an interrupted flush cannot restore a file.
  void _retireArchive() {
    final clear = _archive?.clear ?? _clearInactiveArchive;
    try {
      _revocationPending = true;
      _session._db.subtitleChoices.revokeArchive();
      _revocationPending = false;
    } finally {
      try {
        clear?.call();
      } catch (_) {
        // No valid persisted links remain after a successful revocation.
      }
    }
  }

  void _updateArchive(
    SubtitleKey key,
    SubtitleChoice? old,
    SubtitleChoice choice,
    _ReplayFile? file,
  ) {
    final archive = _archive;
    if (archive == null || old?.binding == choice.binding) return;
    final epoch = _account;
    void change(SubtitleSearchProblem problem, void Function() operation) {
      try {
        operation();
      } catch (_) {
        // Even an adapter that failed after writing must not publish a link.
        if (epoch == _account) _forget();
        throw problem;
      }
    }

    if (old?.binding case final link?) {
      change(
        SubtitleSearchProblem.archiveCleanup,
        () => archive.remove(_slot(key, old!.digest!, link)),
      );
    }
    if (file != null && choice.binding != null) {
      final link = choice.binding!;
      _check(file);
      change(
        SubtitleSearchProblem.archiveWrite,
        () => archive.write(_slot(key, choice.digest!, link), file.bytes),
      );
      _check(file);
    }
  }

  void _checkBinding(SubtitleKey key, String digest, SubtitleBinding link) {
    final stored = _SavedSubtitles._readChoice(_session._db, key);
    if (stored?.binding != link || stored?.digest != digest) {
      throw SubtitleSearchProblem.fileStale;
    }
  }

  Future<_ReplayFile> _restoreArchive(
    SubtitleKey key,
    String digest,
    SubtitleBinding link,
    void Function() validate,
  ) async {
    final epoch = _account;
    void current() {
      validate();
      if (_changing || _closed || _revocationPending || epoch != _account) {
        throw SubtitleSearchProblem.lookupRevoked;
      }
    }

    current();
    final grant = _stamp(await _read(current));
    void checkExpiry() {
      if (_now().isBefore(grant.expiry)) return;
      if (epoch == _account) _forget();
      throw SubtitleSearchProblem.expired;
    }

    checkExpiry();
    if (_proof(grant, link.nonce) != link.proof) {
      if (epoch == _account) _forget();
      throw SubtitleSearchProblem.sessionChanged;
    }
    current();
    _checkBinding(key, digest, link);
    final List<int>? bytes;
    try {
      bytes = _archive!.read(_slot(key, digest, link));
    } catch (_) {
      current();
      throw SubtitleSearchProblem.fileRead;
    }
    current();
    if (bytes == null) throw SubtitleSearchProblem.fileMissing;
    // A second vault handle might have rotated the grant since the first read.
    final saved = await _read(current);
    if (_stamp(saved) != grant) throw SubtitleSearchProblem.sessionChanged;
    current();
    // Expiry during the secure read must revoke access even if parsing fails.
    checkExpiry();
    _checkBinding(key, digest, link);
    // A valid binding may predate the checks on service replies.
    final document = _serviceDocument(
      bytes,
      saved,
      SubtitleSearchProblem.restorePrivate,
    );
    return _ReplayFile(grant, epoch, document);
  }
}
