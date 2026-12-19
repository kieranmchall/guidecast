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

  test('subtitle sessions expire at the exact UTC boundary', () {
    final expiry = DateTime.utc(2030, 1, 1, 0, 0, 0, 0, 42);
    final session = OpenSubtitlesSession('synthetic', expiry.toLocal());
    expect(session.expiresAt.isUtc, isTrue);
    expect(session.expiresAt, expiry);
    const tick = Duration(microseconds: 1);
    expect(session.isValidAt(expiry.subtract(tick)), isTrue);
    expect(session.isValidAt(expiry), isFalse);
    expect(session.isValidAt(expiry.add(tick)), isFalse);
  });

  test('invalid subtitle session inputs fail without disclosing data', () {
    for (final bad in [
      '',
      ' ',
      'synthetic\n',
      'a\x00b',
      'a\u007f',
      'a' * 16385,
    ]) {
      expect(
        () => OpenSubtitlesSession(bad, DateTime.utc(2030)),
        throwsA(VaultFailure.invalid),
      );
    }
    expect(
      () => OpenSubtitlesSession('synthetic', DateTime.utc(1970)),
      throwsA(VaultFailure.invalid),
    );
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
