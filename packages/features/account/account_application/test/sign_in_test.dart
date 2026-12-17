import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:test/test.dart';

class _Fake implements AccountRepository {
  int calls = 0;
  SignInFailure? failure;
  bool cancelled = false;
  @override
  Future<void> authenticate(
    ProviderLogin login, {
    String? approvedOrigin,
  }) async {
    calls++;
    if (failure case final reason?) throw reason;
  }

  @override
  void cancel() => cancelled = true;
  @override
  Future<bool> restore() async => false;
}

void main() {
  test('ambiguous destinations never reach a provider', () async {
    final repo = _Fake();
    final signIn = SignIn(repo);
    for (final address in [
      'https://host:0x40',
      'https://host:+123',
      'https://xx://host.test',
      'http//host',
      'https//host.example:8443',
      'http://[::1]:+80',
      'https://bad%2eexample',
      'https://[::1]:',
    ]) {
      final result =
          await signIn(Login(address, 'sample', 'test')) as SignInFailed;
      expect(result.reason, SignInFailure.address, reason: address);
    }
    expect(repo.calls, 0);
  });

  test('refusal and changed ports have no account side effects', () async {
    final repo = _Fake();
    final signIn = SignIn(repo);
    expect(await signIn.restore(), isA<NeedsSetup>());
    const draft = Login('http://tv.example:88/path', 'u', 'p');
    final prompt = await signIn(draft) as NeedsConsent;
    expect(prompt.origin, 'http://tv.example:88');
    expect(
      await signIn(draft, approvedOrigin: 'http://tv.example'),
      isA<NeedsConsent>(),
    );
    expect(await signIn(const Login('', 'u', 'p')), isA<SignInFailed>());
    expect(repo.calls, 0);
    expect(await signIn(draft, approvedOrigin: prompt.origin), isA<SignedIn>());
    expect(repo.calls, 1);
    repo.failure = SignInFailure.rejected;
    final error =
        await signIn(const Login('tv.example', 'u', 'p')) as SignInFailed;
    expect(error.reason, SignInFailure.rejected);
    signIn.cancel();
    expect(repo.cancelled, isTrue);
  });
}
