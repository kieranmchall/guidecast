import 'dart:convert';
import 'dart:typed_data';

import 'package:account_domain/account_domain.dart';
import 'package:network_core/network_core.dart';
import 'package:vault_core/vault_core.dart';

/// Validation owns a temporary policy-scoped client. Only a validated login
/// may establish the active policy. Restoring it never contacts a provider.
final class XtreamAccounts implements AccountRepository, AccountChanges {
  XtreamAccounts(
    this._vault,
    this._connect, {
    required DateTime Function() now,
    this.detailedStorageErrors = false,
    this.commitAccount,
  }) : _now = now;
  // The application host handles typed recovery. Headless account clients
  // keep the existing SignInFailure contract and verifier result vocabulary.
  final bool detailedStorageErrors;
  final CredentialVault _vault;
  // The installation owner serializes mutations with startup recovery.
  // Keep network validation and confirmation outside the critical section.
  final Future<void> Function(Future<void> Function() write)? commitAccount;
  Future<void> _commit(Future<void> Function() write) =>
      commitAccount?.call(write) ?? write();

  Never _storage(LoginStorageStep step, Object failure) {
    // Any failed restore must keep a later missing record in recovery.
    if (step == LoginStorageStep.restore || step == LoginStorageStep.cleanup) {
      _recovering = true;
    }
    final cause = switch (failure) {
      VaultFailure.denied => LoginStorageCause.denied,
      VaultFailure.inaccessible => LoginStorageCause.unavailable,
      VaultFailure.invalid || SignInFailure() => LoginStorageCause.invalid,
      VaultFailure.missing => LoginStorageCause.missing,
      VaultFailure.failed => LoginStorageCause.failed,
      VaultFailure.closed => LoginStorageCause.closed,
      VaultFailure.cleanupRequired => LoginStorageCause.pending,
      LoginStorageCause() => failure,
      EditIssue.changed => LoginStorageCause.changed,
      EditIssue.writeInvalid => LoginStorageCause.invalid,
      EditIssue.writeDenied => LoginStorageCause.denied,
      EditIssue.writeFailed => LoginStorageCause.failed,
      LoginVaultIssue() => switch (failure) {
        LoginVaultIssue.channel => LoginStorageCause.channel,
        LoginVaultIssue.reply => LoginStorageCause.reply,
        LoginVaultIssue.fileAccess => LoginStorageCause.fileAccess,
        LoginVaultIssue.fileDenied => LoginStorageCause.fileDenied,
        LoginVaultIssue.fileRead => LoginStorageCause.fileRead,
        LoginVaultIssue.fileWrite => LoginStorageCause.fileWrite,
        LoginVaultIssue.envelope => LoginStorageCause.envelope,
        LoginVaultIssue.keyMissing => LoginStorageCause.keyMissing,
        LoginVaultIssue.keyDenied => LoginStorageCause.keyDenied,
        LoginVaultIssue.keyAccess => LoginStorageCause.keyAccess,
        LoginVaultIssue.keyCreate => LoginStorageCause.keyCreate,
        LoginVaultIssue.authentication => LoginStorageCause.authentication,
        LoginVaultIssue.decrypt => LoginStorageCause.decrypt,
        LoginVaultIssue.encrypt => LoginStorageCause.encrypt,
        LoginVaultIssue.decode => LoginStorageCause.decode,
      },
      _ => LoginStorageCause.unknown,
    };
    final error = LoginStorageError(step, cause);
    if (detailedStorageErrors) throw error;
    throw error.reason;
  }

  final NetworkClient Function(OriginPolicy) _connect;
  final DateTime Function() _now;
  NetworkClient? _pending;
  OriginPolicy? _active;
  VaultAccount? _library;
  VaultAccount? get library => _library;
  bool get signedIn => _active != null;
  bool _writing = false;
  bool _recovering = false;

  /// From the last successful authentication. A malformed count is unknown.
  /// Normal app sign-in does not depend on the optional connection field.
  bool? get connectionInUse => _connectionInUse;
  bool? _connectionInUse;
  bool get reportedConnections => _reportedConnections;
  bool _reportedConnections = false;
  OriginPolicy get activePolicy => _active ?? (throw SignInFailure.storage);

  OriginPolicy _policy(ProviderLogin login) => OriginPolicy(
    consentedHttp: [if (login.insecureOrigin != null) login.server],
  );

  Future<ProviderCredentials> _readLogin() =>
      detailedStorageErrors && _vault is LoginVault
      ? _vault.readLogin()
      : _vault.read(VaultKey.login);

  Future<void> _saveLogin(ProviderCredentials candidate) =>
      detailedStorageErrors && _vault is LoginVault
      ? _vault.saveLogin(candidate)
      : _vault.replace(candidate);

  @override
  Future<bool> restore() async {
    try {
      final saved = await _readLogin();
      final login = Login(
        saved.server,
        saved.username,
        saved.password,
      ).validate();
      _active = _policy(login);
      _library = saved.library;
      _recovering = false;
      return true;
    } on LoginVaultIssue catch (error) {
      _retire();
      _storage(LoginStorageStep.restore, error);
    } on VaultFailure catch (error) {
      _retire();
      if (error == VaultFailure.missing) {
        if (_recovering) _storage(LoginStorageStep.restore, error);
        return false;
      }
      if (error == VaultFailure.cleanupRequired) {
        // Database deletion precedes vault cleanup. Complete an interrupted
        // vault clear before allowing another login.
        try {
          await _commit(_vault.clear);
          _recovering = false;
        } catch (failure) {
          _storage(LoginStorageStep.cleanup, failure);
        }
        return false;
      }
      _storage(LoginStorageStep.restore, error);
    } catch (failure) {
      _retire();
      _storage(LoginStorageStep.restore, failure);
    }
  }

  // Recovery may never create a new library or switch the saved identity.
  // Recheck before dispatch and after the network round trip.
  Future<ProviderCredentials> _savedLogin(ProviderLogin candidate) async {
    try {
      final saved = await _readLogin();
      final original = Login(
        saved.server,
        saved.username,
        saved.password,
      ).validate();
      if (original.server != candidate.server ||
          original.username != candidate.username) {
        throw SignInFailure.differentAccount;
      }
      return saved;
    } on SignInFailure catch (reason) {
      if (reason == SignInFailure.differentAccount) rethrow;
      _storage(LoginStorageStep.recheck, reason);
    } catch (failure) {
      _storage(LoginStorageStep.recheck, failure);
    }
  }

  @override
  Future<void> authenticate(
    ProviderLogin login, {
    String? approvedOrigin,
  }) async {
    if (login.insecureOrigin != null &&
        login.insecureOrigin != approvedOrigin) {
      throw SignInFailure.redirect;
    }
    if (_writing) throw SignInFailure.cancelled;
    cancel();
    final policy = _policy(login);
    final client = _pending = _connect(policy);
    try {
      final saved = _recovering ? await _savedLogin(login) : null;
      if (_pending != client) throw SignInFailure.cancelled;
      final activity = await _check(client, login);
      if (_pending != client) throw SignInFailure.cancelled;
      if (saved != null) {
        final current = await _savedLogin(login);
        if (_pending != client) throw SignInFailure.cancelled;
        if (saved.library?.id != current.library?.id ||
            saved.password != current.password) {
          _storage(LoginStorageStep.recheck, LoginStorageCause.changed);
        }
      }
      _writing = true;
      try {
        final library = saved == null ? VaultAccount.generate() : saved.library;
        await _commit(() async {
          if (saved == null || saved.password != login.password)
            await _saveLogin(
              ProviderCredentials(
                login.server.toString(),
                login.username,
                login.password,
                library: library,
              ),
            );
        });
        _active = policy;
        _library = library;
        _recovering = false;
        _connectionInUse = activity.$1;
        _reportedConnections = activity.$2;
      } catch (failure) {
        _storage(LoginStorageStep.save, failure);
      } finally {
        _writing = false;
      }
    } on LoginStorageError {
      rethrow;
    } on SignInFailure {
      rethrow;
    } on NetworkFailure catch (error) {
      throw switch (error) {
        NetworkFailure.tls => SignInFailure.certificate,
        NetworkFailure.refused => SignInFailure.redirect,
        NetworkFailure.cancelled ||
        NetworkFailure.closed => SignInFailure.cancelled,
        _ => SignInFailure.unreachable,
      };
    } catch (_) {
      throw SignInFailure.unreachable;
    } finally {
      if (_pending == client) cancel();
    }
  }

  Future<(bool?, bool)> _check(
    NetworkClient client,
    ProviderLogin login,
  ) async {
    final target = login.server.replace(
      path: '${login.server.path}/player_api.php',
      queryParameters: {'username': login.username, 'password': login.password},
    );
    final (bool?, bool) activity;
    final call = client.send(NetworkRequest(target));
    try {
      final reply = await call.response;
      if (reply.status == 401 || reply.status == 403)
        throw SignInFailure.rejected;
      if (reply.status != 200) throw SignInFailure.unreachable;
      final body = BytesBuilder(copy: false);
      await for (final bytes in reply.bytes) {
        if (body.length + bytes.length > _accountLimit)
          throw SignInFailure.malformed;
        body.add(bytes);
      }
      activity = _validate(body.takeBytes());
    } finally {
      call.cancel();
    }
    return activity;
  }

  EditIssue _vaultIssue(VaultFailure error, {bool writing = false}) =>
      switch (error) {
        VaultFailure.inaccessible =>
          writing ? EditIssue.writeInaccessible : EditIssue.readInaccessible,
        VaultFailure.denied =>
          writing ? EditIssue.writeDenied : EditIssue.readDenied,
        VaultFailure.missing =>
          writing ? EditIssue.writeMissing : EditIssue.missing,
        VaultFailure.invalid =>
          writing ? EditIssue.writeInvalid : EditIssue.invalidRecord,
        VaultFailure.cleanupRequired =>
          writing ? EditIssue.writeCleanup : EditIssue.cleanup,
        VaultFailure.closed =>
          writing ? EditIssue.writeClosed : EditIssue.closed,
        VaultFailure.failed =>
          writing ? EditIssue.writeFailed : EditIssue.readFailed,
      };

  Future<ProviderCredentials> _currentLogin() async {
    try {
      return await _vault.read(VaultKey.login);
    } on VaultFailure catch (failure) {
      throw _vaultIssue(failure);
    } catch (_) {
      throw EditIssue.readUnknown;
    }
  }

  void _retire() {
    _active = null;
    _library = null;
    _reportedConnections = false;
    _connectionInUse = null;
  }

  /// Startup-only full reset. A live account must use the Settings flow.
  Future<void> resetRecovery(
    Future<void> Function() clear, {
    required bool resuming,
  }) async {
    if ((!_recovering && !resuming) ||
        _active != null ||
        _pending != null ||
        _writing) {
      throw SignInFailure.cancelled;
    }
    _writing = true;
    _recovering = true;
    try {
      _retire();
      await clear();
      _recovering = false;
    } finally {
      _writing = false;
    }
  }

  @override
  Future<void> signOut({
    required void Function() committing,
    required ClearAccount clear,
  }) async {
    if (_writing || _recovering || _active == null) throw EditIssue.cancelled;
    final saved = await _currentLogin();
    if (_writing || saved.library?.id != _library?.id) throw EditIssue.changed;
    _writing = true;
    try {
      await _commit(() async {
        committing();
        cancel();
        _retire();
        await clear();
      });
    } finally {
      _writing = false;
    }
  }

  @override
  Future<AccountChange> change(
    ProviderLogin login, {
    required String? approvedOrigin,
    required Future<bool> Function() confirmReplacement,
    required bool Function() current,
    required void Function() committing,
    required ClearAccount clear,
  }) async {
    if (_writing || _recovering || _active == null || !current()) {
      throw EditIssue.cancelled;
    }
    if (login.insecureOrigin != approvedOrigin) throw EditIssue.redirect;
    cancel();
    final policy = _policy(login);
    final client = _pending = _connect(policy);
    void guard() {
      if (_pending != client || !current()) throw EditIssue.cancelled;
    }

    try {
      final saved = await _currentLogin();
      guard();
      if (saved.library?.id != _library?.id) throw EditIssue.changed;
      final ProviderLogin former;
      try {
        former = Login(saved.server, saved.username, saved.password).validate();
      } on SignInFailure {
        throw EditIssue.invalidRecord;
      }
      final replace =
          former.server != login.server || former.username != login.username;
      final activity = await _check(client, login);
      guard();
      if (replace && !await confirmReplacement()) throw EditIssue.cancelled;
      guard();
      final original = await _currentLogin();
      guard();
      if (original.server != saved.server ||
          original.username != saved.username ||
          original.password != saved.password ||
          original.library?.id != saved.library?.id)
        throw EditIssue.changed;

      final library = replace ? VaultAccount.generate() : saved.library;
      final candidate = ProviderCredentials(
        login.server.toString(),
        login.username,
        login.password,
        library: library,
      );
      _writing = true;
      try {
        await _commit(() async {
          committing();
          if (replace) {
            _retire();
            await clear();
          }
          if (replace || saved.password != login.password) {
            try {
              await _vault.replace(candidate);
            } on VaultFailure catch (failure) {
              throw _vaultIssue(failure, writing: true);
            } catch (_) {
              throw EditIssue.writeUnknown;
            }
          }
        });
        _active = policy;
        _library = library;
        _connectionInUse = activity.$1;
        _reportedConnections = activity.$2;
        return replace ? AccountChange.replaced : AccountChange.rotated;
      } finally {
        _writing = false;
      }
    } on NetworkFailure catch (error) {
      // Closing the attempt also closes its client. Explicit cancellation
      // supersedes a transport error arriving after its scope was retired.
      guard();
      throw switch (error) {
        NetworkFailure.tls => EditIssue.certificate,
        NetworkFailure.refused => EditIssue.redirect,
        NetworkFailure.cancelled => EditIssue.cancelled,
        NetworkFailure.closed => EditIssue.clientClosed,
        NetworkFailure.offline => EditIssue.offline,
        NetworkFailure.timeout => EditIssue.timeout,
        NetworkFailure.interrupted => EditIssue.interrupted,
        NetworkFailure.invalidResponse => EditIssue.invalidResponse,
      };
    } on EditIssue {
      rethrow;
    } on SignInFailure {
      rethrow;
    } catch (_) {
      throw EditIssue.verification;
    } finally {
      if (_pending == client) cancel();
    }
  }

  @override
  void cancel() {
    _pending?.close();
    _pending = null;
  }

  static const _accountLimit = 1024 * 1024;

  (bool?, bool) _validate(List<int> bytes) {
    try {
      final response = jsonDecode(utf8.decode(bytes));
      if (response is! Map || response['user_info'] is! Map)
        throw SignInFailure.malformed;
      final info = response['user_info'] as Map;
      final auth = info['auth'];
      final status = (info['status'] as String?)?.trim().toLowerCase();
      if (status == 'expired') throw SignInFailure.expired;
      if (auth == 0 ||
          auth == '0' ||
          auth == false ||
          status == 'banned' ||
          status == 'disabled')
        throw SignInFailure.rejected;
      if (!(auth == 1 || auth == '1' || auth == true) || status != 'active') {
        throw SignInFailure.malformed;
      }
      final expiry = info['exp_date'];
      if (expiry != null && expiry != '') {
        final timestamp = int.tryParse(expiry.toString());
        if (timestamp == null || timestamp < 0) throw SignInFailure.malformed;
        if (timestamp > 0 &&
            timestamp <= _now().millisecondsSinceEpoch ~/ 1000) {
          throw SignInFailure.expired;
        }
      }
      if (!info.containsKey('active_cons')) return (false, false);
      // Never let a malformed string (including an exponent that rounds
      // down to zero) provide evidence of an idle account.
      final value = info['active_cons'];
      if (value is String && !RegExp(r'^[0-9]+(?:\.0+)?$').hasMatch(value)) {
        return (null, true);
      }
      // JSON decoding loses the original spelling of a floating-point
      // zero. It may have been a nonzero count below double precision.
      if (value is double && value == 0) return (null, true);
      final count = num.tryParse(value.toString());
      if (count == null || !count.isFinite || count < 0 || count % 1 != 0) {
        return (null, true);
      }
      return (count > 0, true);
    } on SignInFailure {
      rethrow;
    } catch (_) {
      throw SignInFailure.malformed;
    }
  }
}
