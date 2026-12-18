import 'dart:io';

import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';

Future<void> main(List<String> args) async {
  final vault = createCredentialVault(VaultAccount.restore(args.single));
  try {
    final session = await vault.read(VaultKey.openSubtitles);
    if (session.token != 'synthetic-subtitles' ||
        session.expiresAt != DateTime.utc(2030)) {
      exitCode = 1;
    }
    final value = await vault.read(VaultKey.guide);
    if (value.url != 'https://guide.invalid/synthetic-relaunch') exitCode = 1;
  } catch (_) {
    exitCode = 1;
  } finally {
    vault.close();
  }
}
