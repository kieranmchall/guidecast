/// Short-lived input. Do not put the draft or its fields in state or effects.
final class Login {
  const Login(this.address, this.username, this.password);
  final String address, username, password;

  @override
  String toString() => 'Login(redacted)';

  ProviderLogin validate() {
    final raw = address.trim();
    if (raw.isEmpty ||
        raw.contains(RegExp(r'[\s\\?#\x00-\x1f\x7f]')) ||
        raw.startsWith('/') ||
        RegExp(r'%(?![0-9a-fA-F]{2})').hasMatch(raw)) {
      throw SignInFailure.address;
    }
    // Uri.parse normalises signed and hexadecimal ports. Verify the literal
    // destination first so a typo cannot route a password to another port.
    final scheme = RegExp(r'^https?://', caseSensitive: false).firstMatch(raw);
    if (scheme == null &&
        RegExp(r'^https?[:/]', caseSensitive: false).hasMatch(raw)) {
      throw SignInFailure.address;
    }
    final authority = raw.substring(scheme?.end ?? 0).split('/').first;
    if (!RegExp(r'^(?:\[[0-9a-fA-F:.]+\]|[a-zA-Z0-9.-]+)(?::[0-9]+)?$')
        .hasMatch(authority)) {
      throw SignInFailure.address;
    }
    try {
      final uri = Uri.parse(scheme == null ? 'https://$raw' : raw);
      if (uri.port <= 0 ||
          uri.port > 65535 ||
          uri.host.isEmpty ||
          (!uri.host.contains(':') &&
              uri.host
                  .split('.')
                  .any(
                    (part) =>
                        !RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$')
                            .hasMatch(part),
                  ))) {
        throw SignInFailure.address;
      }
      if (username.trim().isEmpty || password.isEmpty)
        throw SignInFailure.fields;
      return ProviderLogin._(
        uri.replace(path: uri.path.replaceFirst(RegExp(r'/+$'), '')),
        username,
        password,
      );
    } on SignInFailure {
      rethrow;
    } catch (_) {
      throw SignInFailure.address;
    }
  }
}

final class ProviderLogin {
  const ProviderLogin._(this.server, this.username, this.password);
  final Uri server;
  final String username, password;
  String? get insecureOrigin => server.scheme == 'http' ? server.origin : null;
  @override
  String toString() => 'ProviderLogin(redacted)';
}

enum SignInFailure implements Exception {
  address,
  fields,
  rejected,
  expired,
  unreachable,
  certificate,
  redirect,
  malformed,
  storage,
  accessDenied,
  differentAccount,
  cancelled,
}

/// Stable sign-in diagnostics. Values contain no account or native data.
enum LoginStorageStep {
  restore('1'),
  recheck('2'),
  save('3'),
  cleanup('4');

  const LoginStorageStep(this.digit);
  final String digit;
}

enum LoginStorageCause {
  denied('01'),
  unavailable('02'),
  invalid('03'),
  missing('04'),
  failed('05'),
  closed('06'),
  pending('07'),
  changed('08'),
  channel('10'),
  reply('11'),
  fileAccess('12'),
  fileDenied('13'),
  fileRead('14'),
  fileWrite('15'),
  envelope('16'),
  keyMissing('17'),
  keyDenied('18'),
  keyAccess('19'),
  keyCreate('20'),
  authentication('21'),
  decrypt('22'),
  encrypt('23'),
  decode('24'),
  unknown('99');

  const LoginStorageCause(this.digits);
  final String digits;
}

final class LoginStorageError implements Exception {
  const LoginStorageError(this.step, this.cause);
  final LoginStorageStep step;
  final LoginStorageCause cause;
  String get code => 'SI${step.digit}${cause.digits}';

  SignInFailure get reason => switch ((step, cause)) {
    (
      LoginStorageStep.restore || LoginStorageStep.recheck,
      LoginStorageCause.denied || LoginStorageCause.unavailable,
    ) =>
      SignInFailure.accessDenied,
    _ => SignInFailure.storage,
  };
}

abstract interface class AccountRepository {
  Future<bool> restore();
  Future<void> authenticate(ProviderLogin login, {String? approvedOrigin});
  void cancel();
}

/// Editing is separate from first sign-in. A successful check never permits
/// the setup path to silently allocate a second library.
enum AccountChange { rotated, replaced, signedOut }

abstract interface class EditError implements Exception {
  String get code;
  EditIssue get reason;
}

enum EditIssue implements EditError {
  invalidAddress('AC101'),
  missingFields('AC102'),
  rejected('AC103'),
  expired('AC104'),
  unreachable('AC105'),
  certificate('AC106'),
  redirect('AC107'),
  malformed('AC108'),
  cancelled('AC109'),
  changed('AC110'),
  offline('AC111'),
  timeout('AC112'),
  interrupted('AC113'),
  invalidResponse('AC114'),
  clientClosed('AC115'),
  pinRequired('AC201'),
  wrongPin('AC202'),
  throttled('AC203'),
  pinUnavailable('AC204'),
  pinRecord('AC205'),
  pinBusy('AC206'),
  pinStorage('AC207'),
  readDenied('AC301'),
  readFailed('AC302'),
  writeDenied('AC303'),
  writeFailed('AC304'),
  missing('AC305'),
  invalidRecord('AC306'),
  cleanup('AC307'),
  closed('AC308'),
  readInaccessible('AC309'),
  writeInaccessible('AC310'),
  writeMissing('AC311'),
  writeInvalid('AC312'),
  writeCleanup('AC313'),
  writeClosed('AC314'),
  readUnknown('AC315'),
  writeUnknown('AC316'),
  verification('AC399'),
  unknown('AC999');

  const EditIssue(this.code);
  @override
  final String code;
  @override
  EditIssue get reason => this;
}

/// Only this operation may cross the boundary into a destructive change.
/// The host invalidates old producers and clears local and secure data.
typedef ClearAccount = Future<void> Function();

abstract interface class AccountChanges {
  Future<void> signOut({
    required void Function() committing,
    required ClearAccount clear,
  });
  Future<AccountChange> change(
    ProviderLogin login, {
    required String? approvedOrigin,
    required Future<bool> Function() confirmReplacement,
    required bool Function() current,
    required void Function() committing,
    required ClearAccount clear,
  });
  void cancel();
}
