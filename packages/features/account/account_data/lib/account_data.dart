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
      return true;
    } on VaultFailure catch (error) {
      if (error == VaultFailure.missing) return false;
      if (error == VaultFailure.cleanupRequired) {
        // Database deletion precedes vault cleanup. Complete an interrupted
        // vault clear before allowing another login.
        try {
          await _vault.clear();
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
      _writing = true;
      try {
        final library = VaultAccount.generate();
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
      final count = num.tryParse(info['active_cons'].toString());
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
