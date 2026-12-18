import 'dart:async';

import 'package:account_domain/account_domain.dart';
import 'package:account_domain/subtitles.dart';

/// One operation at a time. The host drains dispatched vault mutations
/// before clearing the account. No cancelled attempt can begin a new write.
final class ManageSubtitleAccount {
  ManageSubtitleAccount(
    this._account,
    this._now, {
    void Function(bool changing)? onCommit,
  }) : _onCommit = onCommit;

  /// Revoke consumers of the previous grant before dispatching a mutation.
  /// No fresh grant is safe to use until the vault acknowledges the write.
  final void Function(bool changing)? _onCommit;
  final SubtitleAccount _account;
  final DateTime Function() _now;
  Future<void>? _pending;
  bool _closed = false, _committing = false;
  Object? _attempt;

  bool get configured => _account.configured;
  Future<void>? get pending => _pending;
  Duration remaining(DateTime expiry) => expiry.difference(_now());

  void cancel() {
    if (_committing || _attempt == null) return;
    _attempt = null;
    _account.cancel();
  }

  void close() {
    _closed = true;
    cancel();
  }

  Future<DateTime?> inspect() =>
      _run(SubtitleStep.inspect, (_) => _account.expiry());

  Future<DateTime?> change({
    required SubtitleLogin? login,
    required Future<EditError?> Function() authorize,
    required bool Function() current,
    required void Function() committing,
  }) => _run(SubtitleStep.authorize, (check) async {
    void guard() {
      check();
      if (!current()) {
        throw const SubtitleFailure(
          SubtitleStep.authorize,
          SubtitleCause.cancelled,
        );
      }
    }

    void begin() {
      guard();
      _committing = true;
      final step = login == null ? SubtitleStep.remove : SubtitleStep.save;
      try {
        _onCommit?.call(true);
      } on SubtitleCause catch (cause) {
        throw SubtitleFailure(step, cause);
      } catch (_) {
        throw SubtitleFailure(step, SubtitleCause.archiveUnknown);
      }
      committing();
    }

    guard();
    if (login != null) {
      if (!configured) {
        throw const SubtitleFailure(
          SubtitleStep.login,
          SubtitleCause.unavailable,
        );
      }
      if (!login.valid) {
        throw const SubtitleFailure(
          SubtitleStep.login,
          SubtitleCause.invalidInput,
        );
      }
    }
    final issue = await authorize();
    guard();
    if (issue != null) throw issue;
    try {
      if (login == null) {
        begin();
        await _account.disconnect();
        return null;
      }
      return await _account.connect(login, begin);
    } finally {
      if (_committing) _onCommit?.call(false);
    }
  });

  Future<DateTime?> _run(
    SubtitleStep step,
    Future<DateTime?> Function(void Function() check) action,
  ) {
    if (_closed || _pending != null) {
      return Future.error(
        SubtitleFailure(
          step,
          _closed ? SubtitleCause.cancelled : SubtitleCause.busy,
        ),
      );
    }
    final done = Completer<void>();
    _pending = done.future;
    final token = _attempt = Object();
    void check() {
      if (_attempt != token || _closed) {
        throw SubtitleFailure(step, SubtitleCause.cancelled);
      }
    }

    Future<DateTime?> perform() async {
      try {
        final result = await action(check);
        if (!_committing) check();
        return result;
      } on EditError {
        rethrow;
      } on SubtitleFailure {
        rethrow;
      } catch (_) {
        throw SubtitleFailure(step, SubtitleCause.unknown);
      } finally {
        _attempt = null;
        _committing = false;
        _pending = null;
        done.complete();
      }
    }

    return perform();
  }
}
