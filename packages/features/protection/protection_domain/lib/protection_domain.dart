enum Family { live, movies, series }

typedef GroupId = ({Family family, String id});

enum Access { unprotected, locked, unlocked }

enum Action { setPin, changePin, protect, remove, unlock }

typedef Challenge = ({Action action, GroupId? group});

enum Decision {
  accepted,
  invalid,
  mismatch,
  incorrect,
  throttled,
  unavailable,
  cancelled,
}

typedef Attempts = ({int failures, DateTime? retryAfter});

abstract interface class ProtectionStore {
  Access access(GroupId group);
  bool accessible(GroupId item);
  void protect(GroupId group, {required bool enabled});
  void grant(GroupId group);
  void relock();
  Attempts get attempts;
  void record(Attempts attempts);
  Future<bool> configured();
  Future<bool> matches(String pin);

  /// Recheck authority after derivation, immediately before dispatch to
  /// secure storage. A dispatched write reports its actual result.
  Future<bool> replace(String pin, {required bool Function() current});
}

bool validPin(String value) =>
    value.length == 4 && RegExp(r'^[0-9]{4}$').hasMatch(value);

Attempts failedAttempt(int previous, DateTime now) {
  final count = previous + 1;
  final delay = count < 3
      ? null
      : Duration(seconds: 30 << (count - 3).clamp(0, 5));
  return (
    failures: count,
    retryAfter: delay == null ? null : now.toUtc().add(delay),
  );
}

bool allOpen(Iterable<Access> memberships) =>
    !memberships.contains(Access.locked);

/// Private PIN reports contain only an allowlisted operation and cause.
enum PinStep {
  inspect('AC21'),
  attempts('AC22'),
  verify('AC23'),
  recordFailure('AC24'),
  resetAttempts('AC25'),
  relock('AC26');

  const PinStep(this.prefix);
  final String prefix;
}

enum PinCause implements Exception {
  denied('01'),
  inaccessible('02'),
  missing('03'),
  invalid('04'),
  cleanup('05'),
  closed('06'),
  failed('07'),
  invalidDatabase('11'),
  busy('12'),
  closedDatabase('13'),
  finished('14'),
  storage('15'),
  migration('16'),
  unknown('99');

  const PinCause(this.suffix);
  final String suffix;
}

final class PinFailure implements Exception {
  const PinFailure(this.step, this.cause);
  final PinStep step;
  final PinCause cause;
  String get code => '${step.prefix}${cause.suffix}';

  @override
  String toString() => code;
}
