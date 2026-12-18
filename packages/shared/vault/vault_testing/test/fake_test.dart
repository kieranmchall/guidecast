import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  vaultContract(FakeVaultStore().open);

  test('failed subtitle disconnect stays recoverable until cleared', () async {
    final store = FakeVaultStore();
    final account = VaultAccount.generate();
    final vault = store.open(account);
    final session = OpenSubtitlesSession('synthetic', DateTime.utc(2030));
    await vault.replace(session);
    for (final failure in [
      VaultFailure.denied,
      VaultFailure.inaccessible,
      VaultFailure.failed,
    ]) {
      store.failure = failure;
      await expectLater(vault.delete(VaultKey.openSubtitles), throwsA(failure));
      await expectLater(vault.read(VaultKey.openSubtitles), throwsA(failure));
      store.failure = null;
      expect(await vault.read(VaultKey.openSubtitles), same(session));
    }
    store.failure = VaultFailure.denied;
    await expectLater(vault.clear(), throwsA(VaultFailure.cleanupRequired));
    vault.close();
    store.failure = null;
    final fresh = store.open(account);
    await expectLater(
      fresh.read(VaultKey.openSubtitles),
      throwsA(VaultFailure.cleanupRequired),
    );
    await fresh.clear();
    await expectLater(
      fresh.read(VaultKey.openSubtitles),
      throwsA(VaultFailure.missing),
    );
  });

  test(
    'storage failure never replaces a working secret or bypasses reset',
    () async {
      final store = FakeVaultStore();
      final id = VaultAccount.generate();
      final vault = store.open(id);
      final guide = GuideAddress('https://guide.invalid/old');
      await vault.replace(guide);
      for (final failure in [
        VaultFailure.denied,
        VaultFailure.inaccessible,
        VaultFailure.failed,
      ]) {
        store.failure = failure;
        await expectLater(vault.read(VaultKey.guide), throwsA(failure));
        await expectLater(
          vault.replace(GuideAddress('https://guide.invalid/new')),
          throwsA(failure),
        );
        store.failure = null;
        expect(await vault.read(VaultKey.guide), same(guide));
      }
      store.failure = VaultFailure.denied;
      await expectLater(vault.clear(), throwsA(VaultFailure.cleanupRequired));
      vault.close();
      store.failure = null;
      final fresh = store.open(id);
      await expectLater(
        fresh.read(VaultKey.guide),
        throwsA(VaultFailure.cleanupRequired),
      );
      await fresh.clear();
      await expectLater(
        fresh.read(VaultKey.guide),
        throwsA(VaultFailure.missing),
      );
    },
  );
}
