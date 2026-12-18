import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:vault_core/vault_core.dart';

import 'windows_records.dart';

const _limit = 64 * 1024;
const _partLimit = _limit ~/ windowsRecordLimit;

Uint8List _encode(VaultSecret value) {
  final fields = switch (value) {
    ProviderCredentials() => [
      value.server,
      value.username,
      value.password,
      if (value.library case final scope?) scope.id,
    ],
    GuideAddress() => [value.url],
    PinVerifier() => [value.salt, value.digest, value.iterations],
  };
  final bytes = utf8.encode(jsonEncode(fields));
  if (bytes.length > _limit) {
    bytes.fillRange(0, bytes.length, 0);
    throw VaultFailure.invalid;
  }
  return bytes;
}

VaultSecret _decode(String key, Uint8List bytes) {
  try {
    return switch ((key, jsonDecode(utf8.decode(bytes)))) {
      ('login', [String server, String user, String password]) =>
        ProviderCredentials(server, user, password),
      ('login', [String server, String user, String password, String scope]) =>
        ProviderCredentials(
          server,
          user,
          password,
          library: VaultAccount.restore(scope),
        ),
      ('guide', [String address]) => GuideAddress(address),
      ('verifier', [String salt, String digest, int iterations]) => PinVerifier(
        salt,
        digest,
        iterations,
      ),
      _ => throw VaultFailure.invalid,
    };
  } catch (_) {
    throw VaultFailure.invalid;
  }
}

// Most items are one atomic WinCred record. For a longer value fill only
// the inactive set, then switch with one atomic write. Since inline JSON
// starts with '[', zero unambiguously introduces a bounded part descriptor.
// All parts, descriptors and reset markers receive the same OS protection.
typedef _Parts = ({int bank, int count});

// An encrypted one-byte tombstone commits deletion in the same atomic item
// that commits a replacement. Never treat a malformed descriptor as deleted.
const _deleted = 1;
bool _isDeleted(Uint8List head) => head.length == 1 && head.first == _deleted;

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

VaultSecret _read(WindowsRecords records, String target, String key) {
  final head = records.read(target);
  if (head == null) throw VaultFailure.missing;
  var data = head;
  try {
    if (_isDeleted(head)) {
      _finishDeletion(records, target);
      throw VaultFailure.missing;
    }
    final parts = _parts(head);
    if (parts == null) return _decode(key, data);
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
    return _decode(key, Uint8List.sublistView(data, 0, offset));
  } finally {
    data.fillRange(0, data.length, 0);
    head.fillRange(0, head.length, 0);
  }
}

void _replace(WindowsRecords records, String target, VaultSecret value) {
  final data = _encode(value);
  Uint8List? old;
  try {
    old = records.read(target);
    // A repository may need to restore its old value after a database
    // rollback. A failed cleanup must not prevent that replacement either.
    if (old != null && _isDeleted(old)) {
      _finishDeletion(records, target);
      old = null;
    }
    final active = _parts(old);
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

void _purge(WindowsRecords records, String target) {
  for (final bank in [0, 1]) {
    for (var i = 0; i < _partLimit; i++) {
      records.remove('$target/$bank/$i');
    }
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

enum _Action { read, replace, delete, clear }

final class WindowsRequest {
  WindowsRequest._(this._account, this._action, this._key, this._value);
  final VaultAccount _account;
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
      for (final key in [VaultKey.login, VaultKey.guide, VaultKey.verifier]) {
        _purge(records, '$id/${key.name}');
      }
      records.remove(marker);
      return null;
    }
    if (records.read(marker) != null) throw VaultFailure.cleanupRequired;
    final target = '$id/$_key';
    switch (_action) {
      case _Action.read:
        return _read(records, target, _key);
      case _Action.replace:
        _replace(records, target, _value!);
      case _Action.delete:
        records.write(target, Uint8List.fromList([_deleted]));
        _finishDeletion(records, target);
      case _Action.clear:
        throw VaultFailure.failed;
    }
    return null;
  }
}

final class WindowsVault implements CredentialVault {
  WindowsVault(this._account, this._dispatch);
  final VaultAccount _account;
  final Future<VaultSecret?> Function(WindowsRequest) _dispatch;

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
        final result = await _dispatch(
          WindowsRequest._(_account, action, key, value),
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
