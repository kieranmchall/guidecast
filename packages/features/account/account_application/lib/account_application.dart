import 'package:account_domain/account_domain.dart';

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
  const SignInFailed(this.reason);
  final SignInFailure reason;
}

final class SignIn {
  const SignIn(this._repository);
  final AccountRepository _repository;

  Future<SignInResult> restore() async {
    try {
      return await _repository.restore()
          ? const SignedIn()
          : const NeedsSetup();
    } on SignInFailure catch (failure) {
      return SignInFailed(failure);
    } catch (_) {
      return const SignInFailed(SignInFailure.storage);
    }
  }

  Future<SignInResult> call(Login input, {String? approvedOrigin}) async {
    try {
      final login = input.validate();
      final origin = login.insecureOrigin;
      if (origin != null && approvedOrigin != origin)
        return NeedsConsent(origin);
      await _repository.authenticate(login, approvedOrigin: approvedOrigin);
      return const SignedIn();
    } on SignInFailure catch (reason) {
      return SignInFailed(reason);
    } catch (_) {
      return const SignInFailed(SignInFailure.unreachable);
    }
  }

  void cancel() => _repository.cancel();
}
