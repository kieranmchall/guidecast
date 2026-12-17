import 'dart:convert';
import 'dart:math';

/// An installation-local random identifier. Persist only this handle alongside
/// public account metadata. Never derive it from a username or server.
final class VaultAccount {
  VaultAccount.restore(this.id) {
    if (id.length != 32 || !RegExp(r'^[a-f0-9]+$').hasMatch(id)) {
      throw VaultFailure.invalid;
    }
  }

  factory VaultAccount.generate() {
    final random = Random.secure();
    return VaultAccount.restore(
      List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join(),
    );
  }

  final String id;
}

enum VaultFailure implements Exception {
  missing,
  inaccessible,
  denied,
  failed,
  invalid,
  cleanupRequired,
  closed,
}

/// A missing login requires sign-in. Denial, storage failures and unreadable
/// records require recovery. Never interpret these as an unprotected account.
abstract interface class CredentialVault {
  Future<T> read<T extends VaultSecret>(VaultKey<T> key);

  /// The account repository authenticates candidates before calling replace.
  /// One atomic write. No delete-first window.
  Future<void> replace(VaultSecret candidate);
  Future<void> delete(VaultKey<VaultSecret> key);

  /// Invalidate access before deleting. Retry on cleanupRequired, including
  /// at startup, before exposing the account again.
  Future<void> clear();

  /// Reject new calls and stale reads. Dispatched mutations report their
  /// actual outcomes and accepted resets finish even after close.
  void close();
}

final class VaultKey<T extends VaultSecret> {
  const VaultKey._(this.name);
  final String name;

  static const login = VaultKey<ProviderCredentials>._('login');
  static const guide = VaultKey<GuideAddress>._('guide');
  static const verifier = VaultKey<PinVerifier>._('verifier');
}

/// Repository-only values. Keep these and their raw fields out of state,
/// observer events, request diagnostics and crash reports.
sealed class VaultSecret {
  VaultKey<VaultSecret> get key;

  @override
  String toString() => '[redacted]';
}

void _validateAddress(String address) {
  try {
    final uri = Uri.parse(address);
    if ((uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty &&
        address.trim() == address &&
        uri.port > 0 &&
        uri.port <= 65535)
      return;
  } catch (_) {
    // A FormatException can contain its input.
  }
  throw VaultFailure.invalid;
}

final class ProviderCredentials extends VaultSecret {
  ProviderCredentials(
    this.server,
    this.username,
    this.password, {
    this.library,
  }) {
    _validateAddress(server);
    if (username.trim().isEmpty || password.isEmpty) throw VaultFailure.invalid;
  }

  /// Opaque library scope, persisted atomically with a newly validated login.
  /// Records from before library import use the existing installation handle.
  final VaultAccount? library;
  final String server;
  final String username;
  final String password;

  @override
  VaultKey<ProviderCredentials> get key => VaultKey.login;
}

final class GuideAddress extends VaultSecret {
  GuideAddress(this.url) {
    _validateAddress(url);
  }

  final String url;

  @override
  VaultKey<GuideAddress> get key => VaultKey.guide;
}

/// Encoded output of a slow KDF. The protection feature owns derivation,
/// work factors and verification. There is no raw PIN field.
final class PinVerifier extends VaultSecret {
  PinVerifier(this.salt, this.digest, this.iterations) {
    if (iterations <= 0 || !_encoded(salt, 16) || !_encoded(digest, 32)) {
      throw VaultFailure.invalid;
    }
  }

  static bool _encoded(String value, int minimum) {
    try {
      final bytes = base64Decode(value);
      return bytes.length >= minimum && base64Encode(bytes) == value;
    } catch (_) {
      return false;
    }
  }

  final String salt;
  final String digest;
  final int iterations;

  @override
  VaultKey<PinVerifier> get key => VaultKey.verifier;
}
