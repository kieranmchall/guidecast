import 'dart:convert';

import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';

/// A store per test. Reopening a handle simulates a session restart.
final class FakeVaultStore {
  final _accounts = <String, Map<VaultKey<VaultSecret>, VaultSecret>>{};
  final _pending = <String>{};
  VaultFailure? failure;

  /// Model a dispatched native mutation that is visible to storage before
  /// the OS acknowledges completion. No sensitive values leave the vault.
  Future<void> Function()? afterMutation;

  CredentialVault open(VaultAccount account) => _FakeVault(this, account.id);
}

final class _FakeVault implements CredentialVault {
  _FakeVault(this.store, this.id);
  final FakeVaultStore store;
  final String id;
  bool _closed = false;
  int _generation = 0;

  void _check() {
    if (_closed) throw VaultFailure.closed;
    if (store._pending.contains(id)) throw VaultFailure.cleanupRequired;
    if (store.failure case final failure?) throw failure;
  }

  @override
  Future<T> read<T extends VaultSecret>(VaultKey<T> key) async {
    _check();
    final generation = _generation;
    final value = store._accounts[id]?[key];
    await Future<void>.value();
    if (_closed || generation != _generation) throw VaultFailure.closed;
    if (value == null) throw VaultFailure.missing;
    return value as T;
  }

  @override
  Future<void> replace(VaultSecret candidate) async {
    _check();
    (store._accounts[id] ??= {})[candidate.key] = candidate;
    if (store.afterMutation case final acknowledge?) await acknowledge();
  }

  @override
  Future<void> delete(VaultKey<VaultSecret> key) async {
    _check();
    store._accounts[id]?.remove(key);
    if (store.afterMutation case final acknowledge?) await acknowledge();
  }

  @override
  Future<void> clear() async {
    if (_closed) throw VaultFailure.closed;
    _generation++;
    store._pending.add(id);
    if (store.failure != null) throw VaultFailure.cleanupRequired;
    store._accounts.remove(id);
    store._pending.remove(id);
  }

  @override
  void close() => _closed = true;
}

void vaultContract(CredentialVault Function(VaultAccount) open) {
  late VaultAccount account;
  late CredentialVault vault;
  CredentialVault scope(VaultAccount id) {
    final instance = open(id);
    addTearDown(() async {
      instance.close();
      final cleanup = open(id);
      try {
        await cleanup.clear();
      } finally {
        cleanup.close();
      }
    });
    return instance;
  }

  setUp(() {
    account = VaultAccount.generate();
    vault = scope(account);
  });

  ProviderCredentials login(String password) => ProviderCredentials(
    'https://example.invalid:8443/path',
    'viewer',
    password,
  );
  final subtitles = OpenSubtitlesSession(
    'synthetic-session',
    DateTime.utc(2030, 1, 1, 0, 0, 0, 0, 42),
  );
  final guide = GuideAddress('https://guide.invalid/?token=synthetic');
  final verifier = PinVerifier(
    base64Encode(List.filled(16, 1)),
    base64Encode(List.filled(32, 2)),
    600000,
  );

  test(
    'all slots survive scope replacement, with redacted diagnostics',
    () async {
      for (final secret in [login('synthetic🎬'), guide, verifier, subtitles]) {
        expect(secret.toString(), '[redacted]');
        await vault.replace(secret);
      }
      vault.close();
      final fresh = scope(account);
      final stored = await fresh.read(VaultKey.login);
      expect(
        stored.server == login('unused').server &&
            stored.username == 'viewer' &&
            stored.password == 'synthetic🎬',
        isTrue,
      );
      expect((await fresh.read(VaultKey.guide)).url == guide.url, isTrue);
      final session = await fresh.read(VaultKey.openSubtitles);
      expect(session.token == subtitles.token, isTrue);
      expect(session.expiresAt, subtitles.expiresAt);
      final pin = await fresh.read(VaultKey.verifier);
      expect(
        pin.salt == verifier.salt &&
            pin.digest == verifier.digest &&
            pin.iterations == verifier.iterations,
        isTrue,
      );
    },
  );

  test('subtitle disconnect deletes only this account’s session', () async {
    final other = scope(VaultAccount.generate());
    await other.replace(subtitles);
    for (final secret in [login('first'), guide, verifier, subtitles]) {
      await vault.replace(secret);
    }
    final replacement = OpenSubtitlesSession('rotated', DateTime.utc(2031));
    await vault.replace(replacement);
    final current = await vault.read(VaultKey.openSubtitles);
    expect(current.token == replacement.token, isTrue);
    expect(current.expiresAt, replacement.expiresAt);
    await vault.delete(VaultKey.openSubtitles);
    await vault.delete(VaultKey.openSubtitles);
    vault.close();
    final fresh = scope(account);
    await expectLater(
      fresh.read(VaultKey.openSubtitles),
      throwsA(VaultFailure.missing),
    );
    await fresh.read(VaultKey.login);
    await fresh.read(VaultKey.guide);
    await fresh.read(VaultKey.verifier);
    await fresh.clear();
    final outside = await other.read(VaultKey.openSubtitles);
    expect(outside.token == subtitles.token, isTrue);
  });

  test('invalid replacement preserves the last complete value', () async {
    await vault.replace(login('first'));
    await vault.replace(login('second'));
    expect(() => vault.replace(login('')), throwsA(VaultFailure.invalid));
    expect((await vault.read(VaultKey.login)).password == 'second', isTrue);
  });

  test('delete and repeated reset are isolated by account and slot', () async {
    final other = scope(VaultAccount.generate());
    await other.replace(guide);
    for (final secret in [login('first'), guide, verifier, subtitles]) {
      await vault.replace(secret);
      await vault.delete(secret.key);
      await vault.delete(secret.key);
      await expectLater(vault.read(secret.key), throwsA(VaultFailure.missing));
      await vault.replace(secret);
    }
    await vault.read(VaultKey.login);
    await vault.clear();
    await vault.clear();
    for (final key in [
      VaultKey.login,
      VaultKey.guide,
      VaultKey.verifier,
      VaultKey.openSubtitles,
    ]) {
      await expectLater(vault.read(key), throwsA(VaultFailure.missing));
    }
    await other.read(VaultKey.guide);
    await vault.replace(guide);
    await vault.read(VaultKey.guide);
  });

  test(
    'close preserves a dispatched write and completes an accepted reset',
    () async {
      await vault.replace(login('first'));
      final write = vault.replace(login('second'));
      await Future<void>.value();
      vault.close();
      await write;
      final fresh = scope(account);
      expect((await fresh.read(VaultKey.login)).password == 'second', isTrue);
      final reset = fresh.clear();
      fresh.close();
      await reset;
      await expectLater(
        scope(account).read(VaultKey.login),
        throwsA(VaultFailure.missing),
      );
    },
  );

  test('reset invalidates pending reads before disposal', () async {
    await vault.replace(guide);
    final pending = vault.read(VaultKey.guide);
    final reset = vault.clear();
    await expectLater(pending, throwsA(VaultFailure.closed));
    await reset;
    await expectLater(
      vault.read(VaultKey.guide),
      throwsA(VaultFailure.missing),
    );
  });

  test('a pending read cannot expose credentials after close', () async {
    await vault.replace(guide);
    final read = vault.read(VaultKey.guide);
    vault.close();
    await expectLater(read, throwsA(VaultFailure.closed));
  });

  test('closed scopes cannot read, mutate or reset', () async {
    vault.close();
    vault.close();
    for (final operation in [
      () => vault.read(VaultKey.login),
      () => vault.replace(guide),
      () => vault.delete(VaultKey.login),
      vault.clear,
    ]) {
      await expectLater(operation(), throwsA(VaultFailure.closed));
    }
  });
}
