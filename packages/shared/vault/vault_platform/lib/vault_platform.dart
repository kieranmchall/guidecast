import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/src/windows_storage.dart';

import 'subtitle_record.dart';

CredentialVault createCredentialVault(VaultAccount account) => _Vault(account);

/// An in-process platform channel. The host supplies only the transport.
/// The adapter owns record validation, encoding, scheduling and invalidation.
typedef AndroidVaultTransport = Future<Uint8List> Function(
  String action,
  String account,
  String slot,
  Uint8List? record,
);

CredentialVault createAndroidVault(
  VaultAccount account,
  AndroidVaultTransport transport,
) => _Vault(account, transport);

enum _Action { read, replace, delete, clear }

@Native<
  Int32 Function(
    Pointer<Utf8>,
    Int32,
    Pointer<Utf8>,
    Pointer<Uint8>,
    Pointer<Uint32>,
    Uint32,
  )
>(symbol: 'guidecast_vault')
external int _keychain(
  Pointer<Utf8> account,
  int action,
  Pointer<Utf8> slot,
  Pointer<Uint8> data,
  Pointer<Uint32> length,
  int capacity,
);

List<Object> _fields(VaultSecret value) => switch (value) {
  ProviderCredentials() => [
    value.server,
    value.username,
    value.password,
    if (value.library case final id?) id.id,
  ],
  OpenSubtitlesSession() => [
    value.token,
    value.expiresAt.microsecondsSinceEpoch,
  ],
  GuideAddress() => [value.url],
  PinVerifier() => [value.salt, value.digest, value.iterations],
};

VaultSecret _decode(String slot, List<int> bytes) {
  if (slot == VaultKey.openSubtitles.name) return decodeSubtitleRecord(bytes);
  try {
    return switch ((slot, jsonDecode(utf8.decode(bytes)))) {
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
      _ => throw VaultFailure.failed,
    };
  } catch (_) {
    throw VaultFailure.failed;
  }
}

const _capacity = 64 * 1024;

Uint8List _encode(VaultSecret value) {
  final bytes = utf8.encode(jsonEncode(_fields(value)));
  if (bytes.length <= _capacity) return bytes;
  bytes.fillRange(0, bytes.length, 0);
  throw VaultFailure.invalid;
}

Future<VaultSecret?> _android(
  AndroidVaultTransport transport,
  String id,
  _Action action,
  String slot,
  VaultSecret? value,
) async {
  final record = value == null ? null : _encode(value);
  Uint8List? response;
  try {
    response = await transport(action.name, id, slot, record);
    if (action == _Action.read) {
      if (response.length > _capacity) throw LoginVaultIssue.decode;
      // Only a successful read with a malformed payload is invalid.
      // Preserve failures from the transport and the native Apple adapter.
      try {
        return _decode(slot, response);
      } on VaultFailure catch (failure) {
        if (failure != VaultFailure.failed) rethrow;
        throw LoginVaultIssue.decode;
      }
    }
    if (response.isNotEmpty) throw LoginVaultIssue.reply;
    return null;
  } finally {
    record?.fillRange(0, record.length, 0);
    // StandardMethodCodec can return an unmodifiable view of engine-owned
    // bytes, including the empty save acknowledgement. Never retain or copy
    // that view. A rejected wipe must not replace the actual operation result.
    if (response != null && response.isNotEmpty) {
      try {
        response.fillRange(0, response.length, 0);
      } on UnsupportedError {
        // Only the owner of a read-only platform message can erase it.
      }
    }
  }
}

VaultSecret? _perform(
  String id,
  _Action action,
  String slot,
  VaultSecret? value,
) {
  if (!Platform.isMacOS) throw VaultFailure.inaccessible;
  return using((arena) {
    final data = arena<Uint8>(_capacity);
    final bytes = data.asTypedList(_capacity);
    final length = arena<Uint32>();
    try {
      if (value != null) {
        final encoded = _encode(value);
        try {
          length.value = encoded.length;
          bytes.setAll(0, encoded);
        } finally {
          encoded.fillRange(0, encoded.length, 0);
        }
      }
      final result = _keychain(
        id.toNativeUtf8(allocator: arena),
        action.index,
        slot.toNativeUtf8(allocator: arena),
        data,
        length,
        _capacity,
      );
      switch (result) {
        case 0:
          return action == _Action.read
              ? _decode(slot, bytes.sublist(0, length.value))
              : null;
        case 1:
          throw VaultFailure.missing;
        case 2:
          throw VaultFailure.inaccessible;
        case 3:
          throw VaultFailure.denied;
        case 5:
          throw VaultFailure.cleanupRequired;
        default:
          throw VaultFailure.failed;
      }
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  });
}

// Keep the isolate closure free of session objects and outstanding futures.
Future<VaultSecret?> _dispatch(
  String id,
  _Action action,
  String slot,
  VaultSecret? value,
) => Isolate.run(() => _perform(id, action, slot, value));

final class _Vault implements LoginVault {
  _Vault(this._account, [this._transport]);
  final AndroidVaultTransport? _transport;
  final VaultAccount _account;
  bool _closed = false;
  int _generation = 0;
  bool _cleanupRequired = false;

  // Serialize native calls across session handovers in the host isolate.
  static Future<void> _tail = Future.value();

  Future<VaultSecret?> _run(
    _Action action, [
    String slot = '',
    VaultSecret? value,
    bool detailed = false,
  ]) {
    if (_closed) return Future.error(VaultFailure.closed);
    final clearing = action == _Action.clear;
    if (clearing) _generation++;
    final generation = _generation;
    final operation = _tail.then((_) async {
      // Reset outranks queued work and survives scope disposal. Once a native
      // mutation starts its result is authoritative, even if the scope closes.
      if (!clearing) {
        if (_closed || generation != _generation) throw VaultFailure.closed;
        if (_cleanupRequired) throw VaultFailure.cleanupRequired;
      }
      try {
        final transport = _transport;
        final result = transport == null
            ? await _dispatch(_account.id, action, slot, value)
            : await _android(transport, _account.id, action, slot, value);
        if (clearing) _cleanupRequired = false;
        if (action == _Action.read && (_closed || generation != _generation)) {
          throw VaultFailure.closed;
        }
        return result;
      } catch (error) {
        if (clearing) {
          _cleanupRequired = true;
          throw VaultFailure.cleanupRequired;
        }
        if (error is LoginVaultIssue) {
          if (detailed) rethrow;
          throw error.fallback;
        }
        if (error is VaultFailure) rethrow;
        throw VaultFailure.failed;
      }
    });
    _tail = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  @override
  Future<ProviderCredentials> readLogin() async =>
      (await _run(_Action.read, VaultKey.login.name, null, true))
          as ProviderCredentials;

  @override
  Future<void> saveLogin(ProviderCredentials candidate) =>
      _run(_Action.replace, VaultKey.login.name, candidate, true);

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

/// Windows uses the same private record format as the other platform stores.
CredentialVault createWindowsCredentialVault(
  VaultAccount account, {
  WindowsStorage storage = const WindowsStorage(),
}) => storage.open(account, _fields, _decode, _capacity);
