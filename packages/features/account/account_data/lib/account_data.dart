import 'dart:convert';
import 'dart:typed_data';

import 'package:account_domain/account_domain.dart';
import 'package:network_core/network_core.dart';
import 'package:vault_core/vault_core.dart';

/// Validation owns a temporary policy-scoped client. Only a validated login
/// may establish the active policy. Restoring it never contacts a provider.
final class XtreamAccounts implements AccountRepository {
  XtreamAccounts(this._vault, this._connect, {required DateTime Function() now})
    : _now = now;
  final CredentialVault _vault;
  final NetworkClient Function(OriginPolicy) _connect;
  final DateTime Function() _now;
  NetworkClient? _pending;
  OriginPolicy? _active;
  VaultAccount? _library;
  VaultAccount? get library => _library;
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

  @override
  Future<bool> restore() async {
    try {
      final saved = await _vault.read(VaultKey.login);
      final login = Login(
        saved.server,
        saved.username,
        saved.password,
      ).validate();
      _active = _policy(login);
      _library = saved.library;
      _recovering = false;
      return true;
    } on VaultFailure catch (error) {
      if (error == VaultFailure.denied || error == VaultFailure.inaccessible) {
        _recovering = true;
        throw SignInFailure.accessDenied;
      }
      if (error == VaultFailure.missing) {
        if (_recovering) throw SignInFailure.storage;
        return false;
      }
      if (error == VaultFailure.cleanupRequired) {
        // Database deletion precedes vault cleanup. Complete an interrupted
        // vault clear before allowing another login.
        try {
          await _vault.clear();
          _recovering = false;
        } catch (_) {
          throw SignInFailure.storage;
        }
        return false;
      }
      throw SignInFailure.storage;
    } catch (_) {
      throw SignInFailure.storage;
    }
  }

  // Recovery may never create a new library or switch the saved identity.
  // Recheck before dispatch and after the network round trip.
  Future<ProviderCredentials> _savedLogin(ProviderLogin candidate) async {
    try {
      final saved = await _vault.read(VaultKey.login);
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
      throw SignInFailure.storage;
    } on VaultFailure catch (reason) {
      if (reason == VaultFailure.denied ||
          reason == VaultFailure.inaccessible) {
        throw SignInFailure.accessDenied;
      }
      throw SignInFailure.storage;
    } catch (_) {
      throw SignInFailure.storage;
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
      final target = login.server.replace(
        path: '${login.server.path}/player_api.php',
        queryParameters: {
          'username': login.username,
          'password': login.password,
        },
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
      if (_pending != client) throw SignInFailure.cancelled;
      if (saved != null) {
        final current = await _savedLogin(login);
        if (_pending != client) throw SignInFailure.cancelled;
        if (saved.library?.id != current.library?.id ||
            saved.password != current.password) {
          throw SignInFailure.storage;
        }
      }
      _writing = true;
      try {
        final library = saved == null ? VaultAccount.generate() : saved.library;
        if (saved == null || saved.password != login.password)
          await _vault.replace(
            ProviderCredentials(
              login.server.toString(),
              login.username,
              login.password,
              library: library,
            ),
          );
        _active = policy;
        _library = library;
        _recovering = false;
        _connectionInUse = activity.$1;
        _reportedConnections = activity.$2;
      } catch (_) {
        throw SignInFailure.storage;
      } finally {
        _writing = false;
      }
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
