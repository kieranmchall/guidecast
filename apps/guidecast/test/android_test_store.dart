import 'dart:typed_data';

import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';

/// Simulate only the native storage boundary, including channel byte copies.
final class AndroidTestStore {
  final _store = <(String, String), Uint8List>{};

  CredentialVault open(VaultAccount account) => createAndroidVault(account, (
    action,
    id,
    slot,
    value,
  ) async {
    final key = (id, slot);
    switch (action) {
      case 'read':
        return Uint8List.fromList(_store[key] ?? (throw VaultFailure.missing));
      case 'replace':
        _store[key] = Uint8List.fromList(value!);
      case 'delete':
        _store.remove(key);
      case 'clear':
        _store.removeWhere((entry, _) => entry.$1 == id);
      default:
        throw VaultFailure.failed;
    }
    return Uint8List(0);
  });
}
