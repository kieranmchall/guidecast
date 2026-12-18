import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';

import 'android_contracts.dart';

void main() {
  final store = <(String, String), Uint8List>{};
  CredentialVault open(VaultAccount account) => createAndroidVault(account, (
    action,
    id,
    slot,
    value,
  ) async {
    final key = (id, slot);
    switch (action) {
      case 'read':
        return Uint8List.fromList(store[key] ?? (throw VaultFailure.missing));
      case 'replace':
        store[key] = Uint8List.fromList(value!);
      case 'delete':
        store.remove(key);
      case 'clear':
        store.removeWhere((entry, _) => entry.$1 == id);
      default:
        throw VaultFailure.failed;
    }
    return Uint8List(0);
  });

  androidContracts(() async => Directory.systemTemp, open);

  test('capacity and received payloads are bounded and cleared', () async {
    final account = VaultAccount.generate();
    final vault = open(account);
    addTearDown(vault.close);
    final original = GuideAddress('https://example.invalid/guide');
    await vault.replace(original);
    final oversized = GuideAddress('https://example.invalid/${'a' * 70000}');
    await expectLater(vault.replace(oversized), throwsA(VaultFailure.invalid));
    expect((await vault.read(VaultKey.guide)).url == original.url, isTrue);
    for (final malformed in [
      Uint8List.fromList([0xff]),
      Uint8List.fromList('synthetic-marker'.codeUnits),
      Uint8List.fromList('["wrong-slot"]'.codeUnits),
      Uint8List.fromList(
        '["https://example.invalid","user","value","bad-id"]'.codeUnits,
      ),
      Uint8List.fromList('["https://example.invalid","","value"]'.codeUnits),
      Uint8List(64 * 1024 + 1)..fillRange(0, 64 * 1024 + 1, 1),
    ]) {
      final corrupt = createAndroidVault(
        account,
        (_, _, _, _) async => malformed,
      );
      addTearDown(corrupt.close);
      await expectLater(
        corrupt.read(VaultKey.login),
        throwsA(VaultFailure.invalid),
      );
      expect(malformed.every((byte) => byte == 0), isTrue);
    }
    final failed = createAndroidVault(
      account,
      (_, _, _, _) async => throw VaultFailure.failed,
    );
    addTearDown(failed.close);
    await expectLater(
      failed.read(VaultKey.login),
      throwsA(VaultFailure.failed),
    );
  });
}
