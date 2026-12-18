import 'dart:io';

import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/vault_platform.dart';
import 'package:vault_testing/vault_testing.dart';

// Reconstruct a closed diagnostic vocabulary before emitting any result.
String? _diagnostic(String output) {
  final match = RegExp(
    r'^(opened private-item|(?:denied|interaction-required) (?:login-item|private-open|private-unlock|private-item))\n$',
  ).firstMatch(output);
  return match?.group(1);
}

void main() {
  test('upgrade evidence accepts one fixed result and no extra data', () {
    for (final result in [
      'opened private-item',
      for (final failure in ['denied', 'interaction-required'])
        for (final step in [
          'login-item',
          'private-open',
          'private-unlock',
          'private-item',
        ])
          '$failure $step',
    ]) {
      expect(_diagnostic('$result\n'), result);
      expect(_diagnostic('$result\nextra\n'), isNull);
      expect(_diagnostic('extra $result\n'), isNull);
    }
    for (final invalid in [
      '',
      'opened login-item\n',
      'denied setup\n',
      'denied other\n',
    ]) {
      expect(_diagnostic(invalid), isNull);
    }
  });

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
      await expectLater(
        vault.replace(OpenSubtitlesSession('synthetic', DateTime.utc(2030))),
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
      // Keep the compiler output name constant across both builds.
      for (final changed in [true, false]) {
        final compiler = await Process.run('clang', [
          '-fobjc-arc',
          '-framework',
          'Foundation',
          '-framework',
          'Security',
          if (changed) '-DCHANGED_BUILD',
          'test/upgrade.m',
          '-o',
          executable,
        ]);
        expect(compiler.exitCode, 0, reason: 'Could not build upgrade harness');
        if (changed) await File(executable).rename('$executable.next');
      }
      final run = await Process.run(executable, []);
      final category = RegExp(
        r'vault regression at (login-item|private-open|private-unlock|private-item|setup)',
      ).firstMatch(run.stderr as String)?.group(1);
      expect(
        run.exitCode,
        0,
        reason: category ?? 'Vault upgrade harness failed',
      );
      final evidence = _diagnostic(run.stdout as String);
      if (evidence == null) fail('Missing or malformed upgrade evidence');
      stdout.writeln('Changed build $evidence');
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
    await vault.replace(
      OpenSubtitlesSession('synthetic-subtitles', DateTime.utc(2030)),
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
    expect(
      String.fromCharCodes(await file.readAsBytes())
          .contains('synthetic-subtitles'),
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
