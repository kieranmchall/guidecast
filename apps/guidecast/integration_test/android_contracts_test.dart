import 'dart:convert';
import 'dart:io';

import 'package:guidecast/android_storage.dart';
import 'package:integration_test/integration_test.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';

import '../test/android_contracts.dart';
import '../test/android_playback_test.dart' show androidTextureContract;
import '../test/android_reset.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  androidTextureContract();
  androidContracts(androidApplicationDirectory, openAndroidVault);
  androidResetContract(androidApplicationDirectory, openAndroidVault);

  test(
    'Keystore ciphertext, private placement and interrupted reset',
    () async {
      final home = await androidApplicationDirectory();
      expect(home.path.endsWith('/no_backup/guidecast'), isTrue);
      final account = VaultAccount.generate();
      final vault = openAndroidVault(account);
      addTearDown(() async {
        await vault.clear();
        vault.close();
      });
      const marker = 'synthetic-android-vault-marker';
      await vault.replace(GuideAddress('https://example.invalid/$marker'));
      final directory = '${home.path}/vault/${account.id}';
      final bytes = await File('$directory/guide').readAsBytes();
      expect(latin1.decode(bytes).contains(marker), isFalse);
      await File('$directory/pending').create();
      final reopened = openAndroidVault(account);
      addTearDown(reopened.close);
      await expectLater(
        reopened.read(VaultKey.guide),
        throwsA(VaultFailure.cleanupRequired),
      );
      await reopened.clear();
      await expectLater(
        vault.read(VaultKey.guide),
        throwsA(VaultFailure.missing),
      );
    },
  );
}
