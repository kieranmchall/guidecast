import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:vault_core/vault_core.dart';

import 'windows_records.dart';

// Keep the physical slot names available for reset and installer checks
// even in a build that cannot decode every slot.
final _slots = [
  VaultKey.login.name,
  VaultKey.guide.name,
  VaultKey.verifier.name,
  'subtitles',
];

final class WindowsStorage {
  const WindowsStorage([this._records]);
  final WindowsRecords? _records;

  CredentialVault open(
    VaultAccount account,
    List<Object> Function(VaultSecret) fields,
    VaultSecret Function(String, List<int>) decode,
    int limit,
  ) => _WindowsVault(account, this, _Protocol(fields, decode, limit));

  Future<VaultSecret?> _dispatch(_WindowsRequest request) async {
    if (_records case final records?) return request.perform(records);
    return _native(request);
  }
}

// Capture only this operation, never a session, widget or outstanding Future.
Future<VaultSecret?> _native(_WindowsRequest request) => Isolate.run(() {
  if (!Platform.isWindows) throw VaultFailure.inaccessible;
  return request.perform(const CredentialManager());
});

// Most items are one atomic WinCred record. For a longer value fill only
// the inactive set, then switch with one atomic write. Since inline JSON
// starts with '[', zero unambiguously introduces a bounded part descriptor.
// All parts, descriptors and reset markers receive the same OS protection.
typedef _Parts = ({int bank, int count});

// An encrypted one-byte tombstone commits deletion in the same atomic item
// that commits a replacement. Never treat a malformed descriptor as deleted.
const _deleted = 1;
bool _isDeleted(Uint8List head) => head.length == 1 && head.first == _deleted;

final class _Protocol {
  const _Protocol(this._fields, this._decode, this.limit);
  final List<Object> Function(VaultSecret) _fields;
  final VaultSecret Function(String, List<int>) _decode;
  final int limit;

  int get _partLimit => limit ~/ windowsRecordLimit;

  Iterable<String> _fragments(String target) sync* {
    for (final bank in [0, 1]) {
      for (var i = 0; i < _partLimit; i++) {
        yield '$target/$bank/$i';
      }
    }
  }

  // Typed reads can finish a previously committed delete. Installer checks
  // must never mutate an unclaimed profile, even if only a fragment survives.
  bool _matchesFixture(WindowsRecords records, String id, bool seeded) {
    for (final slot in _slots) {
      final target = '$id/$slot';
      final head = records.read(target);
      if (head != null) {
        try {
          if (!seeded ||
              (slot != VaultKey.login.name && slot != VaultKey.verifier.name)) {
            return false;
          }
          // The fixture writes two small inline records. Neither deletion
          // markers nor multipart descriptors belong to it.
          if (_isDeleted(head) || _parts(head) != null) return false;
          decode(slot, head);
        } finally {
          head.fillRange(0, head.length, 0);
        }
      }
      for (final fragment in _fragments(target)) {
        if (_present(records, fragment)) return false;
      }
    }
    return true;
  }

  Uint8List encode(VaultSecret value) {
    final bytes = utf8.encode(jsonEncode(_fields(value)));
    if (bytes.length <= limit) return bytes;
    bytes.fillRange(0, bytes.length, 0);
    throw VaultFailure.invalid;
  }

  VaultSecret decode(String slot, Uint8List bytes) {
    // Only a malformed record is invalid. Native read failures keep their cause.
    try {
      return _decode(slot, bytes);
    } on VaultFailure catch (failure) {
      if (failure != VaultFailure.failed) rethrow;
      throw VaultFailure.invalid;
    }
  }

  _Parts? _parts(Uint8List? head) {
    if (head == null || head.isNotEmpty && head.first == 91) return null;
    if (head.length != 3 ||
        head.first != 0 ||
        head[1] > 1 ||
        head[2] < 2 ||
        head[2] > _partLimit) {
      throw VaultFailure.invalid;
    }
    return (bank: head[1], count: head[2]);
  }

  void _purge(WindowsRecords records, String target) {
    for (final fragment in _fragments(target)) {
      records.remove(fragment);
    }
    // Remove the marker last. A failed account reset must still surface as
    // cleanupRequired, so only individual deletes use the best-effort wrapper.
    records.remove(target);
  }

  void _finishDeletion(WindowsRecords records, String target) {
    try {
      _purge(records, target);
    } catch (_) {
      // Deletion committed before cleanup. Reporting failure here would leave
      // the old database projection in place. A read, retry or reset resumes
      // the sweep, including after an application restart.
    }
  }
}

VaultSecret _read(
  WindowsRecords records,
  String target,
  String key,
  _Protocol protocol,
) {
  final head = records.read(target);
  if (head == null) throw VaultFailure.missing;
  var data = head;
  try {
    if (_isDeleted(head)) {
      protocol._finishDeletion(records, target);
      throw VaultFailure.missing;
    }
    final parts = protocol._parts(head);
    if (parts == null) return protocol.decode(key, data);
    data = Uint8List(parts.count * windowsRecordLimit);
    var offset = 0;
    for (var i = 0; i < parts.count; i++) {
      final part = records.read('$target/${parts.bank}/$i');
      if (part == null) throw VaultFailure.invalid;
      try {
        if (part.isEmpty ||
            part.length > windowsRecordLimit ||
            (i + 1 < parts.count && part.length != windowsRecordLimit)) {
          throw VaultFailure.invalid;
        }
        data.setAll(offset, part);
        offset += part.length;
      } finally {
        part.fillRange(0, part.length, 0);
      }
    }
    return protocol.decode(key, Uint8List.sublistView(data, 0, offset));
  } finally {
    data.fillRange(0, data.length, 0);
    head.fillRange(0, head.length, 0);
  }
}

void _replace(
  WindowsRecords records,
  String target,
  VaultSecret value,
  _Protocol protocol,
) {
  final data = protocol.encode(value);
  Uint8List? old;
  try {
    old = records.read(target);
    // A repository may need to restore its old value after a database
    // rollback. A failed cleanup must not prevent that replacement either.
    if (old != null && _isDeleted(old)) {
      protocol._finishDeletion(records, target);
      old = null;
    }
    final active = protocol._parts(old);
    if (data.length <= windowsRecordLimit) {
      records.write(target, data);
    } else {
      final bank = active?.bank == 0 ? 1 : 0;
      var written = 0;
      try {
        for (var start = 0; start < data.length; start += windowsRecordLimit) {
          final end = min(start + windowsRecordLimit, data.length);
          records.write(
            '$target/$bank/$written',
            Uint8List.sublistView(data, start, end),
          );
          written++;
        }
        records.write(target, Uint8List.fromList([0, bank, written]));
      } catch (_) {
        _discard(records, target, bank, written);
        rethrow;
      }
    }
    if (active != null) _discard(records, target, active.bank, active.count);
  } finally {
    data.fillRange(0, data.length, 0);
    if (old != null) old.fillRange(0, old.length, 0);
  }
}

void _discard(WindowsRecords records, String target, int bank, int count) {
  // Inactive records are unreachable. Do not report a committed replacement
  // as failed. Delete and reset both sweep the two bounded sets.
  for (var i = 0; i < count; i++) {
    try {
      records.remove('$target/$bank/$i');
    } on VaultFailure {
      return;
    }
  }
}

bool _present(WindowsRecords records, String target) {
  final bytes = records.read(target);
  if (bytes == null) return false;
  bytes.fillRange(0, bytes.length, 0);
  return true;
}

enum _Action { read, replace, delete, clear, inspectEmpty, inspectSeeded }

final class _WindowsRequest {
  _WindowsRequest._(
    this._account,
    this._action,
    this._key,
    this._value,
    this._protocol,
  );
  final VaultAccount _account;
  final _Protocol _protocol;
  final _Action _action;
  final String _key;
  final VaultSecret? _value;

  VaultSecret? perform(WindowsRecords records) {
    final id = _account.id;
    final marker = '$id/pending';
    if (_action == _Action.clear) {
      // Leave the marker until the last item is gone. The account repository
      // retries an interrupted clear before opening any library.
      records.write(marker, Uint8List.fromList([1]));
      for (final slot in _slots) {
        _protocol._purge(records, '$id/$slot');
      }
      records.remove(marker);
      return null;
    }
    if (_present(records, marker)) throw VaultFailure.cleanupRequired;
    if (_action == _Action.inspectEmpty || _action == _Action.inspectSeeded) {
      if (!_protocol._matchesFixture(
        records,
        id,
        _action == _Action.inspectSeeded,
      )) {
        throw VaultFailure.invalid;
      }
      return null;
    }
    final target = '$id/$_key';
    switch (_action) {
      case _Action.read:
        return _read(records, target, _key, _protocol);
      case _Action.replace:
        _replace(records, target, _value!, _protocol);
      case _Action.delete:
        records.write(target, Uint8List.fromList([_deleted]));
        _protocol._finishDeletion(records, target);
      case _Action.inspectEmpty:
      case _Action.inspectSeeded:
      case _Action.clear:
        throw VaultFailure.failed;
    }
    return null;
  }
}

/// Validate the disposable installer's expected record set without reading
/// secrets into the caller. Reject any other adapter.
Future<void> checkWindowsInstallerVault(
  CredentialVault vault, {
  required bool seeded,
}) async {
  if (vault is! _WindowsVault) throw VaultFailure.inaccessible;
  await vault._run(seeded ? _Action.inspectSeeded : _Action.inspectEmpty);
}

final class _WindowsVault implements CredentialVault {
  _WindowsVault(this._account, this._storage, this._protocol);
  final VaultAccount _account;
  final _Protocol _protocol;
  final WindowsStorage _storage;

  // Account and library scopes share an ordered queue. The native runner
  // holds an exclusive per-user lock throughout the application's lifetime.
  static Future<void> _tail = Future.value();
  int _generation = 0;
  bool _closed = false;
  bool _pending = false;

  Future<VaultSecret?> _run(
    _Action action, [
    String key = '',
    VaultSecret? value,
  ]) {
    if (_closed) return Future.error(VaultFailure.closed);
    final clearing = action == _Action.clear;
    if (clearing) _generation++;
    final generation = _generation;
    final task = _tail.then((_) async {
      if (!clearing) {
        if (_closed || generation != _generation) throw VaultFailure.closed;
        if (_pending) throw VaultFailure.cleanupRequired;
      }
      try {
        final result = await _storage._dispatch(
          _WindowsRequest._(_account, action, key, value, _protocol),
        );
        if (clearing) _pending = false;
        if (action == _Action.read && (_closed || generation != _generation)) {
          throw VaultFailure.closed;
        }
        return result;
      } catch (error) {
        if (clearing) {
          _pending = true;
          throw VaultFailure.cleanupRequired;
        }
        if (error is VaultFailure) rethrow;
        throw VaultFailure.failed;
      }
    });
    _tail = task.then<void>((_) {}, onError: (Object _) {});
    return task;
  }

  @override
  Future<T> read<T extends VaultSecret>(VaultKey<T> key) async =>
      (await _run(_Action.read, key.name)) as T;
  @override
  Future<void> replace(VaultSecret candidate) =>
      _run(_Action.replace, candidate.key.name, candidate);
  @override
  Future<void> delete(VaultKey<VaultSecret> key) =>
      _run(_Action.delete, key.name);
  @override
  Future<void> clear() => _run(_Action.clear);
  @override
  void close() => _closed = true;
}
