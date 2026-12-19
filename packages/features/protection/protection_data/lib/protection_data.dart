import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:database_core/database_core.dart';
import 'package:protection_domain/protection_domain.dart';
import 'package:vault_core/vault_core.dart';

import 'src/derive.dart';

/// Only the salted verifier goes to the platform vault. Neither the long-lived
/// database nor the UI receives verifier material.
final class SecureProtection implements ProtectionStore {
  SecureProtection(this._db, this._vault);
  final LocalDatabase _db;
  final CredentialVault _vault;
  static const _rounds = 600000;
  LibraryKey _key(GroupId group) =>
      LibraryKey(LibraryKind.values.byName(group.family.name), group.id);

  @override
  Access access(GroupId group) => switch (_db.groupAccess(_key(group))) {
    GroupAccess.normal => Access.unprotected,
    GroupAccess.locked => Access.locked,
    GroupAccess.unlocked => Access.unlocked,
  };
  @override
  bool accessible(GroupId item) => _db.canAccessListing(_key(item));
  @override
  void protect(GroupId group, {required bool enabled}) =>
      _db.setProtected(_key(group), enabled: enabled);
  @override
  void grant(GroupId group) => _db.unlockGroup(_key(group));
  @override
  void relock() {
    try {
      _db.relockGroups();
    } catch (error) {
      throw _cause(error);
    }
  }

  PinCause _cause(Object error) => switch (error) {
    VaultFailure.denied => PinCause.denied,
    VaultFailure.inaccessible => PinCause.inaccessible,
    VaultFailure.missing => PinCause.missing,
    VaultFailure.invalid => PinCause.invalid,
    VaultFailure.cleanupRequired => PinCause.cleanup,
    VaultFailure.closed => PinCause.closed,
    VaultFailure.failed => PinCause.failed,
    DatabaseFailure.invalid => PinCause.invalidDatabase,
    DatabaseFailure.busy => PinCause.busy,
    DatabaseFailure.closed => PinCause.closedDatabase,
    DatabaseFailure.finished => PinCause.finished,
    DatabaseFailure.storage => PinCause.storage,
    DatabaseFailure.migration => PinCause.migration,
    _ => PinCause.unknown,
  };

  @override
  Attempts get attempts {
    try {
      return _db.pinAttempts;
    } catch (error) {
      throw _cause(error);
    }
  }

  @override
  void record(Attempts attempts) {
    try {
      _db.recordAttempts(attempts);
    } catch (error) {
      throw _cause(error);
    }
  }

  @override
  Future<bool> configured() async {
    try {
      await _vault.read(VaultKey.verifier);
      return true;
    } catch (failure) {
      if (failure == VaultFailure.missing) {
        try {
          if (!_db.hasProtection) return false;
        } catch (error) {
          throw _cause(error);
        }
      }
      throw _cause(failure);
    }
  }

  @override
  Future<bool> matches(String pin) async {
    try {
      final verifier = await _vault.read(VaultKey.verifier);
      if (verifier.iterations != _rounds) throw VaultFailure.invalid;
      final salt = base64Decode(verifier.salt);
      final expected = base64Decode(verifier.digest);
      final actual = await _derive(pin, salt);
      if (expected.length != actual.length) throw VaultFailure.invalid;
      var difference = 0;
      for (var i = 0; i < expected.length; i++) {
        difference |= expected[i] ^ actual[i];
      }
      return difference == 0;
    } catch (error) {
      throw _cause(error);
    }
  }

  @override
  Future<bool> replace(String pin, {required bool Function() current}) async {
    final random = Random.secure();
    final salt = List.generate(16, (_) => random.nextInt(256));
    final digest = await _derive(pin, salt);
    if (!current()) return false;
    await _vault.replace(
      PinVerifier(base64Encode(salt), base64Encode(digest), _rounds),
    );
    return true;
  }

  static Future<List<int>> _derive(String pin, List<int> salt) =>
      Isolate.run(() => derive(pin, salt, _rounds));
}
