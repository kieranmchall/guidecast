import 'dart:async';

import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:test/test.dart';

final class _Accounts implements AccountChanges {
  bool cancelled = false;
  int requests = 0;
  int signOutReads = 0;
  Object? error;
  @override
  void cancel() => cancelled = true;

  @override
  Future<void> signOut({
    required void Function() committing,
    required ClearAccount clear,
  }) async {
    signOutReads++;
    committing();
    await clear();
  }

  @override
  Future<AccountChange> change(
    ProviderLogin login, {
    required String? approvedOrigin,
    required Future<bool> Function() confirmReplacement,
    required bool Function() current,
    required void Function() committing,
    required ClearAccount clear,
  }) async {
    requests++;
    expect(approvedOrigin, login.insecureOrigin);
    if (error case final failure?) throw failure;
    committing();
    return AccountChange.rotated;
  }
}

void main() {
  late _Accounts accounts;
  late EditAccount editor;
  int commits = 0;
  int clears = 0;
  bool active = true;
  const draft = Login(
    'http://fixture.invalid:8080/path',
    'person',
    'synthetic',
  );
  setUp(() {
    accounts = _Accounts();
    editor = EditAccount(accounts);
    commits = clears = 0;
    active = true;
  });

  Future<AccountChange> run({
    Login? input = draft,
    EditIssue? issue,
    Future<bool> Function(String)? consent,
    Future<bool> Function(bool)? confirm,
  }) => editor.run(
    input: input,
    authorize: () async => issue,
    current: () => active,
    consent: consent ?? (_) => fail('unexpected consent'),
    confirm: confirm ?? (_) => fail('unexpected confirmation'),
    committing: () => commits++,
    clear: () async {
      clears++;
    },
  );

  test('PIN and origin approval precede dispatch on each edit', () async {
    for (final issue in [
      EditIssue.pinRequired,
      EditIssue.wrongPin,
      EditIssue.throttled,
      EditIssue.pinUnavailable,
    ]) {
      await expectLater(run(issue: issue), throwsA(issue));
      await expectLater(run(input: null, issue: issue), throwsA(issue));
    }
    await expectLater(
      run(consent: (_) async => false),
      throwsA(EditIssue.cancelled),
    );
    expect(accounts.requests, 0);
    expect(
      await run(
        consent: (origin) async => origin == 'http://fixture.invalid:8080',
      ),
      AccountChange.rotated,
    );
    expect(accounts.requests, 1);
    expect(commits, 1);
    expect(clears, 0);
  });

  test(
    'pending confirmation cannot be reused after cancellation or relock',
    () async {
      final answer = Completer<bool>();
      final ready = Completer<void>();
      final pending = expectLater(
        run(
          input: null,
          confirm: (signingOut) {
            expect(signingOut, isTrue);
            ready.complete();
            return answer.future;
          },
        ),
        throwsA(EditIssue.cancelled),
      );
      await ready.future;
      await expectLater(run(), throwsA(EditIssue.cancelled));
      editor.cancel();
      answer.complete(true);
      await pending;
      expect(accounts.cancelled, isTrue);
      await expectLater(
        run(
          input: null,
          confirm: (_) async {
            active = false;
            return true;
          },
        ),
        throwsA(EditIssue.cancelled),
      );
      expect(commits, 0);
      expect(clears, 0);
      expect(accounts.signOutReads, 0);
      active = true;
      expect(
        await run(input: null, confirm: (_) async => true),
        AccountChange.signedOut,
      );
      expect(commits, 1);
      expect(clears, 1);
      expect(accounts.requests, 0);
    },
  );

  test('only redacted failures leave the use case', () async {
    for (final (error, outcome) in <(Object, EditIssue)>[
      (StateError('synthetic input'), EditIssue.unknown),
      (SignInFailure.rejected, EditIssue.rejected),
      (EditIssue.readDenied, EditIssue.readDenied),
      (EditIssue.writeDenied, EditIssue.writeDenied),
    ]) {
      accounts.error = error;
      await expectLater(run(consent: (_) async => true), throwsA(outcome));
    }
    expect(commits, 0);
    expect(clears, 0);
  });
}
