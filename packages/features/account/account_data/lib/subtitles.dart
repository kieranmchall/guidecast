import 'dart:async';

import 'package:account_domain/subtitles.dart';
import 'package:vault_core/vault_core.dart';

/// Optional capability for an independently authenticated subtitle account.
/// No implementation is installed in the app. Tests supply a synthetic grant.
/// A future integration must own its own trust policy and bounded cancellation.
abstract interface class SubtitleAuthenticator {
  Future<OpenSubtitlesSession> authenticate(SubtitleLogin login);
  void cancel();
}

final class StoredSubtitleAccount implements SubtitleAccount {
  StoredSubtitleAccount(
    this._vault,
    this._now, {
    SubtitleAuthenticator? authenticator,
  }) : _authenticator = authenticator;
  final CredentialVault _vault;
  final DateTime Function() _now;
  final SubtitleAuthenticator? _authenticator;
  Completer<OpenSubtitlesSession?>? _active;

  @override
  bool get configured => _authenticator != null;

  @override
  void cancel() {
    final active = _active;
    if (active == null) return;
    _active = null;
    active.complete(null);
    try {
      _authenticator?.cancel();
    } catch (_) {
      // The attempt is already invalid. Do not expose adapter exceptions.
    }
  }

  @override
  Future<DateTime?> expiry() => _store(SubtitleStep.inspect, () async {
    try {
      return (await _vault.read(VaultKey.openSubtitles)).expiresAt;
    } on VaultFailure catch (error) {
      if (error == VaultFailure.missing) return null;
      rethrow;
    }
  });

  @override
  Future<void> disconnect() =>
      _store(SubtitleStep.remove, () => _vault.delete(VaultKey.openSubtitles));

  Future<T> _store<T>(SubtitleStep step, Future<T> Function() action) async {
    try {
      return await action();
    } catch (error) {
      throw SubtitleFailure(step, switch (error) {
        VaultFailure.missing => SubtitleCause.missing,
        VaultFailure.denied => SubtitleCause.denied,
        VaultFailure.inaccessible => SubtitleCause.inaccessible,
        VaultFailure.invalid => SubtitleCause.invalid,
        VaultFailure.closed => SubtitleCause.vaultClosed,
        VaultFailure.cleanupRequired => SubtitleCause.cleanup,
        VaultFailure.failed => SubtitleCause.storage,
        _ => SubtitleCause.unknown,
      });
    }
  }

  @override
  Future<DateTime> connect(
    SubtitleLogin login,
    void Function() committing,
  ) async {
    final authenticator = _authenticator;
    if (authenticator == null) _fail(SubtitleCause.unavailable);
    if (!login.valid) _fail(SubtitleCause.invalidInput);
    if (_active != null) _fail(SubtitleCause.busy);
    final attempt = _active = Completer<OpenSubtitlesSession?>();
    late final OpenSubtitlesSession session;
    try {
      // A cancelled sign-in must not stall reset even if an adapter is
      // slow to abort. Future.any also consumes late rejection errors.
      final grant = await Future.any<OpenSubtitlesSession?>([
        authenticator.authenticate(login),
        attempt.future,
      ]);
      if (grant == null || _active != attempt) _fail(SubtitleCause.cancelled);
      session = grant;
      if (!session.isValidAt(_now())) _fail(SubtitleCause.expired);
    } on SubtitleCause catch (cause) {
      _fail(cause);
    } on SubtitleFailure catch (failure) {
      _fail(failure.cause);
    } catch (_) {
      _fail(SubtitleCause.unknown);
    } finally {
      if (_active == attempt) _active = null;
    }
    committing();
    await _store(SubtitleStep.save, () => _vault.replace(session));
    return session.expiresAt;
  }

  Never _fail(SubtitleCause cause) =>
      throw SubtitleFailure(SubtitleStep.login, cause);
}
