import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:account_domain/account_domain.dart' show EditError;
import 'package:account_domain/subtitles.dart';
import 'package:network_core/network_core.dart';
import 'package:vault_core/vault_core.dart';

/// Optional capability for an independently authenticated subtitle account.
/// No implementation is installed in the app. Tests supply a synthetic grant.
/// A future integration must own its own trust policy and bounded cancellation.
abstract interface class SubtitleAuthenticator {
  Future<OpenSubtitlesSession> authenticate(SubtitleLogin login);
  void cancel();
}

/// Receives a single already pending reply. The caller must establish trust
/// in the response source and supply an independently verified expiry.
/// This consumer cannot send a request or receive a sign-in draft.
final class OpenSubtitlesLoginResponse {
  OpenSubtitlesLoginResponse(
    NetworkCall call, {
    required DateTime expiresAt,
    required DateTime Function() now,
    Duration timeout = _maxWait,
  }) : _call = call {
    final budget = timeout < _maxWait ? timeout : _maxWait;
    _deadline = Timer(budget, () => _fail(SubtitleCause.timeout));
    unawaited(_receive(expiresAt.toUtc(), now, budget));
  }

  static const _maxWait = Duration(seconds: 15);
  static const _maxBytes = 64 * 1024;
  static const _fields = {'status', 'token', 'user', 'base_url'};
  static final _jsonType = RegExp(
    r'^application/json(?:[ \t]*;[ \t]*charset=(?:utf-8|"utf-8"))?$',
    caseSensitive: false,
  );
  static final _length = RegExp(r'^[0-9]{1,10}$');
  static final _bearer = RegExp(r'^[a-zA-Z0-9._~+/-]+=*$');

  NetworkCall? _call;
  StreamIterator<List<int>>? _body;
  late final Timer _deadline;
  final _result = Completer<OpenSubtitlesSession>();

  Future<OpenSubtitlesSession> get result => _result.future;

  void cancel() => _fail(SubtitleCause.cancelled);

  void _fail(SubtitleCause cause) {
    if (_result.isCompleted) return;
    _result.completeError(cause);
    _release();
  }

  void _release() {
    _deadline.cancel();
    try {
      _body?.cancel().ignore();
    } catch (_) {
      // A broken stream must not prevent cancellation of the call.
    }
    _body = null;
    try {
      _call?.cancel();
    } catch (_) {
      // The result is final. Never expose transport cleanup errors.
    }
    _call = null;
  }

  Future<void> _receive(
    DateTime expiry,
    DateTime Function() now,
    Duration budget,
  ) async {
    // Also check elapsed time inside the loop. A stream of microtasks can
    // otherwise delay the deadline timer, even when every chunk is empty.
    final elapsed = Stopwatch()..start();
    bool stopped() {
      if (elapsed.elapsed >= budget) _fail(SubtitleCause.timeout);
      return _result.isCompleted;
    }

    try {
      final reply = await _call!.response;
      if (stopped()) return;
      final failure = switch (reply.status) {
        200 => null,
        >= 300 && < 400 => SubtitleCause.refused,
        401 => SubtitleCause.rejected,
        403 => SubtitleCause.forbidden,
        408 || 504 => SubtitleCause.timeout,
        429 => SubtitleCause.limited,
        >= 500 && < 600 => SubtitleCause.server,
        _ => SubtitleCause.invalidResponse,
      };
      if (failure != null) return _fail(failure);
      final types = reply.headers['content-type'];
      if (types.length != 1 || !_jsonType.hasMatch(types.single)) {
        return _fail(SubtitleCause.invalidResponse);
      }
      // Only identity encoding has an unambiguous length after transport.
      final encodings = reply.headers['content-encoding'];
      if (encodings.isNotEmpty &&
          (encodings.length != 1 ||
              encodings.single.toLowerCase() != 'identity')) {
        return _fail(SubtitleCause.invalidResponse);
      }
      final lengths = reply.headers['content-length'];
      if (lengths.length > 1 ||
          lengths.isNotEmpty && !_length.hasMatch(lengths.single)) {
        return _fail(SubtitleCause.invalidResponse);
      }
      final declared = lengths.isEmpty ? null : int.parse(lengths.single);
      if (declared != null && declared > _maxBytes) {
        return _fail(SubtitleCause.malformed);
      }
      final bytes = BytesBuilder();
      final body = _body = StreamIterator(reply.bytes);
      while (await body.moveNext()) {
        if (stopped()) return;
        final chunk = body.current;
        if (chunk.length > _maxBytes - bytes.length ||
            chunk.any((byte) => byte < 0 || byte > 255)) {
          return _fail(SubtitleCause.malformed);
        }
        bytes.add(chunk);
      }
      if (stopped()) return;
      if (declared != null && bytes.length != declared) {
        return _fail(SubtitleCause.invalidResponse);
      }
      final token = _token(bytes.takeBytes());
      if (token == null) return _fail(SubtitleCause.malformed);
      final remaining = expiry.difference(now());
      if (remaining <= Duration.zero) return _fail(SubtitleCause.expired);
      if (remaining > const Duration(days: 1)) {
        return _fail(SubtitleCause.malformed);
      }
      if (stopped()) return;
      _result.complete(OpenSubtitlesSession(token, expiry));
      _release();
    } catch (error) {
      _fail(switch (error) {
        NetworkFailure.refused => SubtitleCause.refused,
        NetworkFailure.tls => SubtitleCause.tls,
        NetworkFailure.offline => SubtitleCause.offline,
        NetworkFailure.timeout => SubtitleCause.timeout,
        NetworkFailure.cancelled => SubtitleCause.cancelled,
        NetworkFailure.closed => SubtitleCause.closed,
        NetworkFailure.interrupted => SubtitleCause.interrupted,
        NetworkFailure.invalidResponse => SubtitleCause.invalidResponse,
        VaultFailure.invalid => SubtitleCause.malformed,
        _ => SubtitleCause.unknown,
      });
    }
  }

  String? _token(List<int> bytes) {
    try {
      // jsonDecode normally keeps the last duplicate. Reject ambiguous
      // grants, including escaped spellings and shadowed grant fields.
      final seen = <String>{};
      final value = jsonDecode(
        utf8.decode(bytes),
        reviver: (key, value) {
          if (key is String && _fields.contains(key) && !seen.add(key)) {
            throw const FormatException();
          }
          return value;
        },
      );
      if (value is! Map<String, dynamic> ||
          !value.keys.every(_fields.contains) ||
          value['status'] is! int ||
          value['status'] != 200 ||
          value.containsKey('user') && value['user'] is! Map ||
          value.containsKey('base_url') && value['base_url'] is! String) {
        return null;
      }
      final token = value['token'];
      return token is String && _bearer.hasMatch(token) ? token : null;
    } catch (_) {
      // Both UTF-8 and JSON diagnostics can contain private response bytes.
      return null;
    }
  }
}

final class StoredSubtitleAccount implements SubtitleAccount {
  StoredSubtitleAccount(
    this._vault,
    this._now, {
    SubtitleAuthenticator? authenticator,
    SubtitleCommit? commit,
  }) : _authenticator = authenticator,
       _commit = commit;
  final SubtitleCommit? _commit;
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
  Future<void> disconnect([void Function()? committing]) => _mutate(
    SubtitleStep.remove,
    committing,
    () => _vault.delete(VaultKey.openSubtitles),
  );

  Future<void> _mutate(
    SubtitleStep step,
    void Function()? committing,
    Future<void> Function() mutation,
  ) async {
    Future<void> write() {
      // Retire existing replay permissions only after acquiring ownership.
      committing?.call();
      return _store(step, mutation);
    }

    try {
      await (_commit?.call(write) ?? write());
    } on SubtitleFailure {
      rethrow;
    } on EditError {
      rethrow;
    } on SubtitleCause catch (cause) {
      throw SubtitleFailure(step, cause);
    } catch (_) {
      throw SubtitleFailure(step, SubtitleCause.unknown);
    }
  }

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
    void Function() committing, {
    void Function()? checkCurrent,
  }) async {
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
      // A returned sign-in field cannot become a stored bearer token.
      if (grant.token == login.username || grant.token == login.password) {
        _fail(SubtitleCause.malformed);
      }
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
    // Even entering the host commit advances its generation. A relock can
    // invalidate the PIN guard without cancelling the authenticator.
    checkCurrent?.call();
    await _mutate(SubtitleStep.save, committing, () => _vault.replace(session));
    return session.expiresAt;
  }

  Never _fail(SubtitleCause cause) =>
      throw SubtitleFailure(SubtitleStep.login, cause);
}
