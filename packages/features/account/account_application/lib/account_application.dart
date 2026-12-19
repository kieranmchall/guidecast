import 'package:account_domain/account_domain.dart';
import 'package:account_domain/subtitles.dart' show SubtitleCommit;

sealed class SignInResult {
  const SignInResult();
}

final class SignedIn extends SignInResult {
  const SignedIn();
}

final class NeedsSetup extends SignInResult {
  const NeedsSetup();
}

final class NeedsConsent extends SignInResult {
  const NeedsConsent(this.origin);
  final String origin;
}

final class SignInFailed extends SignInResult {
  const SignInFailed(this.reason, {this.storage});
  final LoginStorageError? storage;
  final SignInFailure reason;
}

/// The startup host has no open session. Only a confirmed, full local
/// reset may retire an unreadable login without first unlocking its library.
abstract interface class StartupReset {
  bool get pending;
  Future<void> erase();
}

enum ResetStage {
  interrupted('0'),
  inspect('1'),
  mark('2'),
  library('3'),
  vault('4'),
  verify('5'),
  finish('6'),
  unknown('9');

  const ResetStage(this.digit);
  final String digit;
}

enum ResetCause {
  pending('0'),
  denied('1'),
  unavailable('2'),
  invalid('3'),
  missing('4'),
  failed('5'),
  closed('6'),
  incomplete('7'),
  files('8'),
  unknown('9'),
  changed('10'),
  busy('11');

  const ResetCause(this.digit);
  final String digit;
}

final class ResetBlocked extends SignInResult implements Exception {
  const ResetBlocked(this.stage, this.cause);
  final ResetStage stage;
  final ResetCause cause;
  String get code => 'SR${stage.digit}${cause.digit}';
}

final class SignIn {
  const SignIn(this._repository, {StartupReset? reset}) : _reset = reset;
  final AccountRepository _repository;
  final StartupReset? _reset;

  bool get canReset => _reset != null;

  ResetBlocked? _blocked() {
    try {
      if (_reset?.pending ?? false) {
        return const ResetBlocked(ResetStage.interrupted, ResetCause.pending);
      }
      return null;
    } on ResetBlocked catch (failure) {
      return failure;
    } catch (_) {
      return const ResetBlocked(ResetStage.inspect, ResetCause.unknown);
    }
  }

  Future<SignInResult> eraseAfterConfirmation() async {
    try {
      final reset = _reset;
      if (reset == null) {
        return const ResetBlocked(ResetStage.mark, ResetCause.unavailable);
      }
      await reset.erase();
      return const NeedsSetup();
    } on SignInFailure catch (failure) {
      return ResetBlocked(
        ResetStage.inspect,
        failure == SignInFailure.cancelled
            ? ResetCause.changed
            : ResetCause.unknown,
      );
    } on ResetBlocked catch (failure) {
      return failure;
    } catch (_) {
      return const ResetBlocked(ResetStage.unknown, ResetCause.unknown);
    }
  }

  Future<SignInResult> restore() async {
    try {
      if (_blocked() case final blocked?) return blocked;
      final restored = await _repository.restore();
      if (_blocked() case final blocked?) return blocked;
      return restored ? const SignedIn() : const NeedsSetup();
    } on LoginStorageError catch (error) {
      return SignInFailed(error.reason, storage: error);
    } on SignInFailure catch (failure) {
      return SignInFailed(failure);
    } catch (_) {
      return const SignInFailed(SignInFailure.storage);
    }
  }

  Future<SignInResult> call(Login input, {String? approvedOrigin}) async {
    try {
      if (_blocked() case final blocked?) return blocked;
      final login = input.validate();
      final origin = login.insecureOrigin;
      if (origin != null && approvedOrigin != origin)
        return NeedsConsent(origin);
      await _repository.authenticate(login, approvedOrigin: approvedOrigin);
      return const SignedIn();
    } on LoginStorageError catch (error) {
      return SignInFailed(error.reason, storage: error);
    } on SignInFailure catch (reason) {
      return SignInFailed(reason);
    } catch (_) {
      return const SignInFailed(SignInFailure.unreachable);
    }
  }

  void cancel() => _repository.cancel();
}

/// A single attempt owns its short-lived candidate and consent. Cancellation
/// invalidates both pending verification and unanswered confirmations.
final class EditAccount {
  EditAccount(this._accounts, {this.bindSubtitleChanges});
  // Capture the current library once, before PIN entry or authentication.
  final SubtitleCommit Function()? bindSubtitleChanges;
  final AccountChanges _accounts;
  Object? _attempt;
  bool _committing = false;

  void cancel() {
    if (_committing || _attempt == null) return;
    _attempt = null;
    _accounts.cancel();
  }

  Future<AccountChange> run({
    required Login? input,
    required Future<EditError?> Function() authorize,
    required bool Function() current,
    required Future<bool> Function(String) consent,
    required Future<bool> Function(bool signingOut) confirm,
    required void Function() committing,
    required ClearAccount clear,
  }) async {
    if (_attempt != null || !current()) throw EditIssue.cancelled;
    final token = _attempt = Object();
    bool valid() => _attempt == token && current();
    void begin() {
      if (!valid()) throw EditIssue.cancelled;
      _committing = true;
      committing();
    }

    try {
      final login = input?.validate();
      final issue = await authorize();
      if (!valid()) throw EditIssue.cancelled;
      if (issue != null) throw issue;
      if (login == null) {
        if (!await confirm(true) || !valid()) throw EditIssue.cancelled;
        await _accounts.signOut(committing: begin, clear: clear);
        return AccountChange.signedOut;
      }
      final origin = login.insecureOrigin;
      if (origin != null && !await consent(origin)) throw EditIssue.cancelled;
      if (!valid()) throw EditIssue.cancelled;
      return await _accounts.change(
        login,
        approvedOrigin: origin,
        confirmReplacement: () => confirm(false),
        current: valid,
        committing: begin,
        clear: clear,
      );
    } on SignInFailure catch (failure) {
      throw switch (failure) {
        SignInFailure.address => EditIssue.invalidAddress,
        SignInFailure.fields => EditIssue.missingFields,
        SignInFailure.rejected => EditIssue.rejected,
        SignInFailure.expired => EditIssue.expired,
        SignInFailure.unreachable => EditIssue.unreachable,
        SignInFailure.certificate => EditIssue.certificate,
        SignInFailure.redirect => EditIssue.redirect,
        SignInFailure.malformed => EditIssue.malformed,
        SignInFailure.storage => EditIssue.readFailed,
        SignInFailure.accessDenied => EditIssue.readDenied,
        SignInFailure.differentAccount => EditIssue.changed,
        SignInFailure.cancelled => EditIssue.cancelled,
      };
    } on EditError {
      rethrow;
    } catch (_) {
      throw EditIssue.unknown;
    } finally {
      if (_attempt == token) {
        _attempt = null;
        _committing = false;
      }
    }
  }
}
