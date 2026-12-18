import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/src/windows_records.dart';
import 'package:vault_platform/src/windows_storage.dart';
import 'package:vault_platform/windows_vault.dart';
import 'package:vault_testing/vault_testing.dart';

final class _Memory implements WindowsRecords {
  final values = <String, Uint8List>{};
  VaultFailure? failRead;
  String? denyWrite;
  bool interrupted = false;
  String? denyRemove;

  CredentialVault open(VaultAccount account) =>
      WindowsVault(account, (request) async => request.perform(this));

  @override
  Uint8List? read(String target) {
    if (failRead case final error?) throw error;
    return values[target]?.sublist(0);
  }

  @override
  void write(String target, Uint8List data) {
    if (target == denyWrite) throw VaultFailure.denied;
    if (data.length > windowsRecordLimit) throw VaultFailure.invalid;
    values[target] = data.sublist(0);
  }

  @override
  void remove(String target) {
    if (target == denyRemove) throw VaultFailure.denied;
    if (interrupted && target.endsWith('/guide')) throw VaultFailure.denied;
    values.remove(target);
  }
}

void main() {
  group('Windows record protocol', () => vaultContract(_Memory().open));

  test('Win32 errors cannot become a missing login', () {
    expect(windowsFailure(5), VaultFailure.denied);
    expect(windowsFailure(13), VaultFailure.invalid);
    expect(windowsFailure(2148073477), VaultFailure.invalid);
    expect(windowsFailure(2148073483), VaultFailure.inaccessible);
    expect(windowsFailure(1312), VaultFailure.inaccessible);
    expect(windowsFailure(1168), VaultFailure.failed);
    expect(windowsFailure(0), VaultFailure.failed);
  });

  test('denial and interrupted deletion block restore until retry', () async {
    final memory = _Memory();
    final account = VaultAccount.generate();
    final vault = memory.open(account);
    addTearDown(vault.close);
    await vault.replace(ProviderCredentials('https://test.invalid', 'u', 'p'));
    await vault.replace(GuideAddress('https://test.invalid/?synthetic'));
    memory.failRead = VaultFailure.denied;
    await expectLater(vault.read(VaultKey.login), throwsA(VaultFailure.denied));
    memory.failRead = null;
    memory.interrupted = true;
    await expectLater(vault.clear(), throwsA(VaultFailure.cleanupRequired));
    vault.close();
    final fresh = memory.open(account);
    addTearDown(fresh.close);
    await expectLater(
      fresh.read(VaultKey.login),
      throwsA(VaultFailure.cleanupRequired),
    );
    memory.interrupted = false;
    await fresh.clear();
    expect(memory.values.isEmpty, isTrue);
  });

  test(
    'slot delete commits once and resumes interrupted cleanup after reopen',
    () async {
      final memory = _Memory();
      final account = VaultAccount.generate();
      final key = '${account.id}/guide';
      final original = GuideAddress('https://test.invalid/${'a' * 5000}');
      final vault = memory.open(account);
      addTearDown(vault.close);
      await vault.replace(original);
      memory.denyWrite = key;
      await expectLater(
        vault.delete(VaultKey.guide),
        throwsA(VaultFailure.denied),
      );
      expect((await vault.read(VaultKey.guide)).url == original.url, isTrue);

      memory.denyWrite = null;
      memory.denyRemove = '$key/0/1';
      await vault.delete(VaultKey.guide);
      expect(memory.values.containsKey('$key/0/0'), isFalse);
      expect(memory.values.containsKey('$key/0/1'), isTrue);
      await expectLater(
        vault.read(VaultKey.guide),
        throwsA(VaultFailure.missing),
      );
      vault.close();

      final fresh = memory.open(account);
      addTearDown(fresh.close);
      memory.denyRemove = null;
      await expectLater(
        fresh.read(VaultKey.guide),
        throwsA(VaultFailure.missing),
      );
      expect(memory.values.isEmpty, isTrue);
      await fresh.delete(VaultKey.guide);
      expect(memory.values.isEmpty, isTrue);
    },
  );

  test(
    'rollback can restore an address after interrupted slot cleanup',
    () async {
      final memory = _Memory();
      final account = VaultAccount.generate();
      final vault = memory.open(account);
      addTearDown(vault.close);
      final original = GuideAddress('https://test.invalid/${'x' * 5000}');
      await vault.replace(original);
      memory.denyRemove = '${account.id}/guide/0/1';
      await vault.delete(VaultKey.guide);
      await vault.replace(original);
      expect((await vault.read(VaultKey.guide)).url == original.url, isTrue);
      await expectLater(vault.clear(), throwsA(VaultFailure.cleanupRequired));
      memory.denyRemove = null;
      await vault.clear();
      expect(memory.values.isEmpty, isTrue);
    },
  );

  test('a failed commit retains all parts of the previous value', () async {
    final memory = _Memory();
    final account = VaultAccount.generate();
    final key = '${account.id}/guide';
    final vault = memory.open(account);
    addTearDown(vault.close);
    final first = GuideAddress('https://test.invalid/${'a' * 65000}');
    await vault.replace(first);
    memory.denyWrite = key;
    await expectLater(
      vault.replace(GuideAddress('https://test.invalid/${'b' * 5000}')),
      throwsA(VaultFailure.denied),
    );
    expect((await vault.read(VaultKey.guide)).url == first.url, isTrue);
    memory.denyWrite = null;
    await vault.replace(GuideAddress('https://test.invalid/${'c' * 5000}'));
    memory.values.remove('$key/1/0');
    await expectLater(
      vault.read(VaultKey.guide),
      throwsA(VaultFailure.invalid),
    );
    await vault.clear();
    expect(memory.values.isEmpty, isTrue);
  });

  test('malformed bytes never escape as exception text', () async {
    final memory = _Memory();
    final account = VaultAccount.generate();
    final vault = memory.open(account);
    addTearDown(vault.close);
    final key = '${account.id}/login';
    for (final invalid in [
      <int>[],
      [0, 1, 255],
      '[private-marker'.codeUnits,
      [91, 255],
    ]) {
      memory.values[key] = Uint8List.fromList(invalid);
      await expectLater(
        vault.read(VaultKey.login),
        throwsA(VaultFailure.invalid),
      );
    }
  });

  if (!Platform.isWindows) {
    test('Windows binding fails closed elsewhere', () async {
      final vault = createWindowsCredentialVault(VaultAccount.generate());
      addTearDown(vault.close);
      await expectLater(
        vault.read(VaultKey.login),
        throwsA(VaultFailure.inaccessible),
      );
    });
    return;
  }

  group(
    'Credential Manager',
    () => vaultContract(createWindowsCredentialVault),
  );
  test(
    'current-user storage preserves a large value across processes',
    () async {
      final account = VaultAccount.generate();
      final vault = createWindowsCredentialVault(account);
      addTearDown(() async {
        try {
          await vault.clear();
        } finally {
          vault.close();
        }
      });
      await vault.replace(GuideAddress('https://test.invalid/${'a' * 5000}'));
      await expectLater(
        vault.replace(GuideAddress('https://test.invalid/${'b' * 70000}')),
        throwsA(VaultFailure.invalid),
      );
      const records = CredentialManager();
      final target = '${account.id}/guide';
      final fragment = records.read('$target/0/0');
      expect(fragment != null, isTrue);
      if (fragment != null) fragment.fillRange(0, fragment.length, 0);
      final sdkBin = File(Platform.resolvedExecutable).parent;
      final child = await Process.start('${sdkBin.path}/dart.exe', [
        'run',
        'test/windows_relaunch.dart',
      ]);
      child.stdin.writeln(account.id);
      await child.stdin.close();
      await Future.wait([
        child.stdout.drain<void>(),
        child.stderr.drain<void>(),
      ]);
      expect(await child.exitCode, 0, reason: 'Windows vault relaunch failed');
      await vault.delete(VaultKey.guide);
      expect(records.read(target) == null, isTrue);
      for (final bank in [0, 1]) {
        for (var i = 0; i < 32; i++) {
          expect(records.read('$target/$bank/$i') == null, isTrue);
        }
      }
      await vault.clear();
      await expectLater(
        vault.read(VaultKey.guide),
        throwsA(VaultFailure.missing),
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
