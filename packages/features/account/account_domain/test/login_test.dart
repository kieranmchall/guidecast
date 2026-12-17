import 'package:account_domain/account_domain.dart';
import 'package:test/test.dart';

void main() {
  test('trim the address only, keep base paths, ports and exact secrets', () {
    const draft = Login(
      '  TV.Example:8090/a%20b/@portal/  ',
      ' test-user ',
      ' a+b?&=“” ',
    );
    final candidate = draft.validate();
    expect(
      candidate.server.toString(),
      'https://tv.example:8090/a%20b/@portal',
    );
    expect(candidate.username, draft.username);
    expect(candidate.password, draft.password);
    expect(candidate.insecureOrigin, isNull);
    expect('$draft $candidate', isNot(contains('test-user')));
    expect('$draft $candidate', isNot(contains('a+b')));
    expect(
      const Login('http://[::1]:9999/a', 'u', 'p').validate().insecureOrigin,
      'http://[::1]:9999',
    );
  });

  test('invalid credentials and unsafe addresses yield opaque failures', () {
    for (final input in [
      '',
      '  ',
      'https://',
      'ftp://test',
      'https:bad',
      '//test',
      'https:///bad',
      'http://one:',
      'https://a:65536',
      'http://invalid:0',
      'bad input',
      'a:b',
      'x@host',
      'a?token=secret',
      'host#test',
      r'a\bad',
      'https://bad..test',
    ]) {
      expect(
        () => Login(input, 'u', 'p').validate(),
        throwsA(SignInFailure.address),
        reason: input,
      );
    }
    expect(
      () => const Login('tv.example', 'u', '').validate(),
      throwsA(SignInFailure.fields),
    );
  });
}
