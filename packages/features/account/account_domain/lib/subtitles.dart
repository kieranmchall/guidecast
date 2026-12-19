/// A transient draft. Do not put either field in state, effects or diagnostics.
final class SubtitleLogin {
  const SubtitleLogin(this.username, this.password);
  final String username, password;

  bool get valid =>
      username.trim().isNotEmpty &&
      username.length <= 512 &&
      password.isNotEmpty &&
      password.length <= 4096;

  @override
  String toString() => '[redacted]';
}

enum SubtitleStep {
  inspect('OS1'),
  authorize('OS2'),
  login('OS3'),
  save('OS4'),
  remove('OS5');

  const SubtitleStep(this.prefix);
  final String prefix;
}

enum SubtitleCause implements Exception {
  unavailable('01'),
  invalidInput('02'),
  cancelled('03'),
  busy('04'),
  rejected('05'),
  limited('06'),
  malformed('07'),
  expired('08'),
  refused('09'),
  tls('10'),
  offline('11'),
  timeout('12'),
  closed('13'),
  interrupted('14'),
  invalidResponse('15'),
  server('16'),
  forbidden('17'),
  missing('20'),
  inaccessible('21'),
  denied('22'),
  storage('23'),
  invalid('24'),
  cleanup('25'),
  vaultClosed('26'),
  archiveUnknown('30'),
  archiveInvalid('31'),
  archiveBusy('32'),
  archiveClosed('33'),
  archiveFinished('34'),
  archiveStorage('35'),
  archiveMigration('36'),
  unknown('99');

  const SubtitleCause(this.suffix);
  final String suffix;
}

final class SubtitleFailure implements Exception {
  const SubtitleFailure(this.step, this.cause);
  final SubtitleStep step;
  final SubtitleCause cause;
  String get code => '${step.prefix}${cause.suffix}';
  @override
  String toString() => code;
}

/// One library's authority to mutate its subtitle grant. The host checks
/// ownership before invoking the write and holds it until acknowledgement.
typedef SubtitleCommit = Future<void> Function(Future<void> Function() write);

/// Only local expiry crosses the repository boundary. No account identifier,
/// service token or response metadata may enter the UI.
abstract interface class SubtitleAccount {
  bool get configured;
  Future<DateTime?> expiry();

  /// After authentication, check the request without side effects before
  /// acquiring write authority. Recheck inside [committing] before mutation.
  Future<DateTime> connect(
    SubtitleLogin login,
    void Function() committing, {
    required void Function() checkCurrent,
  });
  Future<void> disconnect([void Function()? committing]);
  void cancel();
}
