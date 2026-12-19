import 'dart:io';

import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/windows_vault.dart';

Future<void> main() async {
  final vault = createWindowsCredentialVault(
    VaultAccount.restore(stdin.readLineSync() ?? ''),
  );
  try {
    final saved = await vault.read(VaultKey.guide);
    if (saved.url != 'https://test.invalid/${'a' * 5000}') exitCode = 1;
  } catch (_) {
    exitCode = 1;
  } finally {
    vault.close();
  }
}
