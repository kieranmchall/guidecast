import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';

import 'android_contracts.dart';
import 'android_test_store.dart';

// The host observes lifecycle changes. Keep its loopback contract server
// reachable when initializing the test binding.
class _Binding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _Binding();
  final open = AndroidTestStore().open;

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
      Uint8List.fromList([255]),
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
