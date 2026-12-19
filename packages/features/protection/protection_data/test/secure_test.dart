import 'dart:convert';

import 'package:database_testing/database_testing.dart';
import 'package:protection_data/protection_data.dart';
import 'package:protection_data/src/derive.dart';
import 'package:protection_domain/protection_domain.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  test('relock preserves local storage and closed database causes', () {
    final db = MemoryDatabase();
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    final store = SecureProtection(db, vault);
    db.failRelock = true;
    expect(store.relock, throwsA(PinCause.storage));
    db.failRelock = false;
    store.relock();
    db.close();
    expect(store.relock, throwsA(PinCause.closedDatabase));
  });

  test('PBKDF2 SHA-256 known answer', () {
    final digest = derive('password', utf8.encode('salt'), 2);
    expect(
      digest.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      'ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43',
    );
  });
  test('platform record has a fresh salt, strong work factor and redacted diagnostics', () async {
    final db = MemoryDatabase();
    final vault = FakeVaultStore().open(VaultAccount.generate());
    final store = SecureProtection(db, vault);
    expect(await store.configured(), isFalse);
    expect(await store.replace('0321', current: () => true), isTrue);
    final first = await vault.read(VaultKey.verifier);
    expect(first.iterations, 600000);
    expect(first.toString(), isNot(contains('0321')));
    expect(await store.matches('0321'), isTrue);
    expect(await store.matches('1234'), isFalse);
    expect(await store.replace('0321', current: () => false), isFalse);
    expect((await vault.read(VaultKey.verifier)).digest, first.digest);
    expect(await store.replace('0321', current: () => true), isTrue);
    final second = await vault.read(VaultKey.verifier);
    expect(second.salt, isNot(first.salt));
    expect(second.digest, isNot(first.digest));
    db.close();
    vault.close();
  }, timeout: const Timeout(Duration(minutes: 2)));
  test(
    'vault denial or lost verifier cannot reset existing group protection',
    () async {
      final db = MemoryDatabase();
      final fake = FakeVaultStore();
      final vault = fake.open(VaultAccount.generate());
      final store = SecureProtection(db, vault);
      fake.failure = VaultFailure.denied;
      await expectLater(store.configured(), throwsA(PinCause.denied));
      fake.failure = null;
      store.protect((family: Family.series, id: 'abc'), enabled: true);
      await expectLater(store.configured(), throwsA(PinCause.missing));
      db.close();
      vault.close();
    },
  );
}
