import 'dart:io';

import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  if (!Platform.isMacOS) {
    test('unsupported systems fail closed without a fallback', () async {
      final vault = createCredentialVault(VaultAccount.generate());
      await expectLater(
        vault.read(VaultKey.login),
        throwsA(VaultFailure.inaccessible),
      );
      await expectLater(
        vault.replace(GuideAddress('https://guide.invalid')),
        throwsA(VaultFailure.inaccessible),
      );
      final reset = vault.clear();
      vault.close();
      await expectLater(reset, throwsA(VaultFailure.cleanupRequired));
    });
    return;
  }

  if (Platform.environment['GITHUB_ACTIONS'] == 'true') {
    test('disposable A, A, B upgrade and access boundaries', () async {
      final dir = await Directory.systemTemp.createTemp('vault-upgrade-');
      addTearDown(() => dir.delete(recursive: true));
      final executable = '${dir.path}/upgrade';
      final compiler = await Process.run('clang', [
        '-fobjc-arc',
        '-framework',
        'Foundation',
        '-framework',
        'Security',
        'test/upgrade.m',
        '-o',
        executable,
      ]);
      expect(compiler.exitCode, 0, reason: 'Could not build upgrade harness');
      final run = await Process.run(executable, []);
      final category = RegExp(
        r'vault regression at (login-item|private-open|private-unlock|private-item|setup)',
      ).firstMatch(run.stderr as String)?.group(1);
      expect(
        run.exitCode,
        0,
        reason: category ?? 'Vault upgrade harness failed',
      );
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  group('macOS Keychain', () => vaultContract(createCredentialVault));

  test('isolated Keychain persists across processes and is excluded from backup', () async {
    final account = VaultAccount.generate();
    final vault = createCredentialVault(account);
    addTearDown(() async {
      await vault.clear();
      vault.close();
    });
    await vault.replace(
      GuideAddress('https://guide.invalid/synthetic-relaunch'),
    );
    await expectLater(
      vault.replace(GuideAddress('https://guide.invalid/${'a' * 70000}')),
      throwsA(VaultFailure.invalid),
    );
    final directory = Directory(
      '${Platform.environment['HOME']}/Library/Application Support/Guidecast/Vault',
    );
    final file = directory.listSync().whereType<File>().singleWhere(
      (entry) =>
          entry.path.endsWith('/${account.id}.keychain-db') ||
          entry.path.endsWith('/${account.id}.keychain'),
    );
    final check = await Process.run('/usr/bin/tmutil', [
      'isexcluded',
      file.path,
    ]);
    expect(check.exitCode, 0);
    expect((check.stdout as String).contains('[Excluded]'), isTrue);
    expect(
      String.fromCharCodes(await file.readAsBytes())
          .contains('synthetic-relaunch'),
      isFalse,
    );
    final child = await Process.run('dart', [
      'run',
      'test/relaunch.dart',
      account.id,
    ]);
    expect(child.exitCode, 0);
    await vault.clear();
    expect(file.existsSync(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
