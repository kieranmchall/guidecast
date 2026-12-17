import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';

void main() {
  test('account handles round-trip and cannot name paths or providers', () {
    final account = VaultAccount.generate();
    expect(VaultAccount.restore(account.id).id, account.id);
    expect(VaultAccount.generate().id, isNot(account.id));
    for (final bad in ['', '../other', 'provider', 'a' * 31, 'a' * 33]) {
      expect(() => VaultAccount.restore(bad), throwsA(VaultFailure.invalid));
    }
  });

  test('conversion errors cannot disclose their input', () {
    for (final create in [
      () => ProviderCredentials('https://invalid:secret', 'user', 'password'),
      () => ProviderCredentials('https://example.invalid', '', 'password'),
      () => GuideAddress('file:///secret'),
      () => PinVerifier('1234', '1234', 1),
      () => PinVerifier('a' * 24, 'a' * 44, 0),
    ]) {
      expect(create, throwsA(VaultFailure.invalid));
    }
  });
}
