import 'dart:async';

import 'package:protection_domain/protection_domain.dart';

/// The view never owns an unlock. Check the current membership again before
/// resolving any shortcut or handing an item to a player.
final class ManageProtection {
  ManageProtection(this._store, {required this.stop, this.now = DateTime.now});
  final ProtectionStore _store;
  final DateTime Function() now;
  final void Function() stop;
  static const timeout = Duration(minutes: 5);
  int _generation = 0;
  bool _closed = false;
  DateTime? _away;
  Timer? _expiry;
  Future<Decision>? _pending;
  Future<Decision>? get pending => _pending;
  Future<bool> configured() => _store.configured();

  Access access(GroupId group) {
    if (_closed) return Access.locked;
    try {
      return _store.access(group);
    } catch (_) {
      return Access.locked;
    }
  }

  bool mayOpen(GroupId item, Iterable<GroupId> memberships) =>
      _away == null && mayContinue(item, memberships);

  /// Recheck read-only projections and existing playback during suspension.
  /// New selections must still use mayOpen.
  bool mayContinue(GroupId item, Iterable<GroupId> memberships) {
    try {
      return !_closed &&
          allOpen(memberships.map(access)) &&
          _store.accessible(item);
    } catch (_) {
      return false;
    }
  }

  /// Permission to edit the account never grants access to a group.
  /// A background transition or relock retires even a completed PIN check.
  bool Function() accountGuard() {
    final generation = _generation;
    return () => !_closed && _away == null && generation == _generation;
  }

  Future<Decision> authorizeAccount(String current) {
    final valid = accountGuard();
    if (_pending != null || !valid()) return Future.value(Decision.cancelled);
    var step = PinStep.inspect;
    PinFailure? failure;
    Future<Decision> authorize() async {
      try {
        final required = await configured();
        if (!valid()) return Decision.cancelled;
        if (!required) return Decision.accepted;
        final result = await _verify(
          current,
          () => !valid(),
          checking: (value) => step = value,
        );
        if (!valid()) return Decision.cancelled;
        if (result == Decision.accepted) {
          step = PinStep.resetAttempts;
          _store.record((failures: 0, retryAfter: null));
        }
        return result;
      } catch (error) {
        failure = PinFailure(
          step,
          error is PinCause ? error : PinCause.unknown,
        );
        return Decision.unavailable;
      }
    }

    // Shutdown awaits the non-throwing drain. Only the account operation
    // receives the redacted failure after the shared challenge is released.
    final drain = _pending = authorize().whenComplete(() {
      _pending = null;
    });
    return drain.then((result) {
      if (failure case final issue?) throw issue;
      return result;
    });
  }

  Future<Decision> _verify(
    String current,
    bool Function() expired, {
    void Function(PinStep)? checking,
  }) async {
    if (!validPin(current)) return Decision.invalid;
    checking?.call(PinStep.attempts);
    final attempts = _store.attempts;
    if (attempts.retryAfter?.isAfter(now()) ?? false) return Decision.throttled;
    checking?.call(PinStep.verify);
    final valid = await _store.matches(current);
    if (expired()) return Decision.cancelled;
    if (!valid) {
      final updated = failedAttempt(attempts.failures, now());
      checking?.call(PinStep.recordFailure);
      _store.record(updated);
      return updated.retryAfter == null
          ? Decision.incorrect
          : Decision.throttled;
    }
    return Decision.accepted;
  }

  Future<Decision> submit(
    Challenge request, {
    String current = '',
    String next = '',
    String confirmation = '',
  }) {
    if (_pending != null || _closed || _away != null)
      return Future.value(Decision.cancelled);
    return _pending = _submit(request, current, next, confirmation, _generation)
        .whenComplete(() {
          _pending = null;
        });
  }

  Future<Decision> _submit(
    Challenge request,
    String current,
    String next,
    String confirmation,
    int generation,
  ) async {
    bool expired() => _closed || generation != _generation;
    try {
      final action = request.action;
      if (action == Action.setPin || action == Action.changePin) {
        if (!validPin(next)) return Decision.invalid;
        if (next != confirmation) return Decision.mismatch;
      } else if (request.group == null) {
        return Decision.invalid;
      }
      if (action == Action.setPin) {
        if (await configured()) return Decision.unavailable;
      } else {
        final result = await _verify(current, expired);
        if (result != Decision.accepted) return result;
      }
      if (expired()) return Decision.cancelled;
      _store.record((failures: 0, retryAfter: null));
      switch (action) {
        case Action.setPin:
        case Action.changePin:
          if (!await _store.replace(next, current: () => !expired()))
            return Decision.cancelled;
          if (!_closed) relock();
        case Action.protect:
        case Action.remove:
          stop();
          _store.protect(request.group!, enabled: action == Action.protect);
        case Action.unlock:
          _store.grant(request.group!);
      }
      return Decision.accepted;
    } catch (_) {
      return Decision.unavailable;
    }
  }

  /// Only the current item may survive expiry, and only after checking
  /// its current memberships with every temporary grant removed.
  bool relock({GroupId? playing}) {
    _generation++;
    var retained = false;
    try {
      _store.relock();
      // A failed optional read denies continuation. The grants are already
      // revoked and the viewer should not have to retry a successful lock.
      retained = playing != null && mayContinue(playing, const []);
      return retained;
    } catch (error) {
      throw PinFailure(
        PinStep.relock,
        error is PinCause ? error : PinCause.unknown,
      );
    } finally {
      if (!retained) stop();
    }
  }

  void background(void Function() expire) {
    if (_closed || _away != null) return;
    _generation++;
    _away = now().toUtc();
    _expiry = Timer(timeout, () {
      _expiry = null;
      expire();
    });
  }

  /// A suspended application can miss timer delivery. An uncovered window
  /// may paint before it regains focus, while new opens must stay suspended.
  bool checkExpiry() {
    final start = _away;
    if (start == null || _expiry == null) return false;
    final elapsed = now().toUtc().difference(start);
    if (!elapsed.isNegative && elapsed < timeout) return false;
    _expiry?.cancel();
    _expiry = null;
    return true;
  }

  bool resume() {
    final expired = checkExpiry();
    _expiry?.cancel();
    _expiry = null;
    _away = null;
    return expired;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _expiry?.cancel();
    relock();
  }
}
