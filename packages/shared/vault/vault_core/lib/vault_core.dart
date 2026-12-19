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

/// Optional detail for hosts that surface recovery diagnostics. Regular vault
/// operations retain their existing VaultFailure semantics for all consumers.
abstract interface class LoginVault implements CredentialVault {
  Future<ProviderCredentials> readLogin();
  Future<void> saveLogin(ProviderCredentials candidate);
}

enum LoginVaultIssue implements Exception {
  channel(VaultFailure.inaccessible),
  reply(VaultFailure.failed),
  fileAccess(VaultFailure.inaccessible),
  fileDenied(VaultFailure.denied),
  fileRead(VaultFailure.failed),
  fileWrite(VaultFailure.failed),
  envelope(VaultFailure.invalid),
  keyMissing(VaultFailure.invalid),
  keyDenied(VaultFailure.denied),
  keyAccess(VaultFailure.inaccessible),
  keyCreate(VaultFailure.inaccessible),
  authentication(VaultFailure.invalid),
  decrypt(VaultFailure.inaccessible),
  encrypt(VaultFailure.inaccessible),
  decode(VaultFailure.invalid);

  const LoginVaultIssue(this.fallback);
  final VaultFailure fallback;
}

final class VaultKey<T extends VaultSecret> {
  const VaultKey._(this.name);
  final String name;

  static const login = VaultKey<ProviderCredentials>._('login');
  static const openSubtitles = VaultKey<OpenSubtitlesSession>._('subtitles');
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

/// A separately authenticated subtitle session. Persist no sign-in inputs.
/// Check validity immediately before use, including after a vault read.
final class OpenSubtitlesSession extends VaultSecret {
  OpenSubtitlesSession(this.token, DateTime expiry)
    : expiresAt = expiry.toUtc() {
    // Bound even the worst-case JSON encoding well below the vault item limit.
    if (token.isEmpty ||
        token.length > 16 * 1024 ||
        token.codeUnits.any((unit) => unit < 33 || unit > 126) ||
        expiresAt.microsecondsSinceEpoch <= 0) {
      throw VaultFailure.invalid;
    }
  }

  final String token;
  final DateTime expiresAt;

  bool isValidAt(DateTime now) => now.isBefore(expiresAt);

  @override
  VaultKey<OpenSubtitlesSession> get key => VaultKey.openSubtitles;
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

/// Detect credential echoes in provider metadata before publication.
extension ProviderEchoCheck on ProviderCredentials {
  bool containsCredential(String value) =>
      SecretEchoCheck([username, password]).containsCredential(value);
}

/// Compare untrusted labels against decoded address components without
/// passing the original URL to the background parser or to UI state.
final class SecretEchoCheck {
  SecretEchoCheck(Iterable<String> parts) : _parts = List.unmodifiable(parts);
  final List<String> _parts;
  @override
  String toString() => '[redacted]';

  static final _letterOrDigit = RegExp('[a-zA-Z0-9]');
  static final _escape = RegExp(r'(?:%[0-9a-fA-F]{2})+');

  bool containsCredential(String value) {
    if (_containsCredential(value)) return true;
    if (!value.contains('%') && !value.contains('+')) return false;
    // Test both component and form encoding without changing the label.
    // Decode runs separately so an unrelated literal % cannot mask an echo.
    for (final candidate in [
      value,
      if (value.contains('+')) value.replaceAll('+', ' '),
    ]) {
      final decoded = candidate.replaceAllMapped(_escape, (match) {
        final run = match.group(0)!;
        // A malformed byte adjacent to a valid escape must not hide it.
        return utf8.decode([
          for (var i = 0; i < run.length; i += 3)
            int.parse(run.substring(i + 1, i + 3), radix: 16),
        ], allowMalformed: true);
      });
      if (decoded != value && _containsCredential(decoded)) return true;
    }
    return false;
  }

  bool _containsCredential(String value) {
    for (final credential in _parts) {
      final secret = credential.trim();
      if (secret.isEmpty) continue;
      if (secret.length >= 4) {
        if (value.contains(secret)) return true;
        continue;
      }
      // One-letter logins must not mask every matching letter in a title.
      // Match short tokens at word, path and filename boundaries.
      var start = value.indexOf(secret);
      while (start >= 0) {
        final end = start + secret.length;
        if ((start == 0 || !_letterOrDigit.hasMatch(value[start - 1])) &&
            (end == value.length || !_letterOrDigit.hasMatch(value[end])))
          return true;
        start = value.indexOf(secret, start + 1);
      }
    }
    return false;
  }
}
