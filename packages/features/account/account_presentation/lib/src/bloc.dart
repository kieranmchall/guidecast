import 'dart:async';

import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:bloc/bloc.dart';

sealed class AccountIntent {}

final class Restore extends AccountIntent {}

final class LocalResetCompleted extends AccountIntent {}

final class _Submit extends AccountIntent {}

final class Consent extends AccountIntent {
  Consent(this.allowed);
  final bool allowed;
}

final class _Completed extends AccountIntent {
  _Completed(this.operation, this.result);
  final Object operation;
  final SignInResult result;
}

enum AccountPhase { opening, recovery, editing, confirming, checking, ready }

enum AccountFocus { address, username, password, submit }

final class AccountState {
  const AccountState(
    this.phase, {
    this.failure,
    this.focus = AccountFocus.address,
  });
  final AccountPhase phase;
  final SignInFailure? failure;
  final AccountFocus focus;
}

sealed class AccountEffect {}

final class ConfirmHttp extends AccountEffect {
  ConfirmHttp(this.origin);
  final String origin;
}

final class FocusField extends AccountEffect {
  FocusField(this.field);
  final AccountFocus field;
}

AccountState _reduce(AccountState current, SignInResult result) {
  return switch (result) {
    SignedIn() => const AccountState(AccountPhase.ready),
    NeedsSetup() => const AccountState(AccountPhase.editing),
    NeedsConsent() => const AccountState(
      AccountPhase.confirming,
      focus: AccountFocus.submit,
    ),
    SignInFailed(:final reason) when current.phase == AccountPhase.opening =>
      AccountState(
        AccountPhase.recovery,
        failure: reason,
        focus: AccountFocus.submit,
      ),
    SignInFailed(:final reason) => AccountState(
      AccountPhase.editing,
      failure: reason,
      focus: switch (reason) {
        SignInFailure.address ||
        SignInFailure.redirect ||
        SignInFailure.certificate => AccountFocus.address,
        SignInFailure.fields => AccountFocus.username,
        SignInFailure.rejected => AccountFocus.password,
        _ => AccountFocus.submit,
      },
    ),
  };
}

/// Only opaque intents cross BlocObserver. The candidate exists for one
/// attempt, including its modal consent decision, never in state or events.
final class AccountBloc extends Bloc<AccountIntent, AccountState> {
  AccountBloc(this._signIn) : super(const AccountState(AccountPhase.opening)) {
    on<AccountIntent>(
      _handle,
      transformer: (events, mapper) => events.asyncExpand(mapper),
    );
  }
  final SignIn _signIn;
  final _effects = StreamController<AccountEffect>.broadcast();
  Stream<AccountEffect> get effects => _effects.stream;
  Login? _candidate;
  String? _origin;
  Object? _operation;
  bool _closed = false;

  void submit(Login input) {
    if (_closed || state.phase != AccountPhase.editing || _candidate != null)
      return;
    _candidate = input;
    add(_Submit());
  }

  void _launch(Future<SignInResult> work) {
    final id = _operation = Object();
    unawaited(
      work.then((result) {
        if (!_closed && _operation == id) add(_Completed(id, result));
      }),
    );
  }

  void _handle(AccountIntent intent, Emitter<AccountState> emit) {
    if (_closed) return;
    switch (intent) {
      case LocalResetCompleted():
        if (state.phase != AccountPhase.ready) return;
        _candidate = null;
        _origin = null;
        emit(const AccountState(AccountPhase.editing));
        _effects.add(FocusField(AccountFocus.address));
      case Restore():
        if (_operation != null ||
            !{
              AccountPhase.opening,
              AccountPhase.recovery,
            }.contains(state.phase))
          return;
        emit(const AccountState(AccountPhase.opening));
        _launch(_signIn.restore());
      case _Submit():
        emit(
          const AccountState(AccountPhase.checking, focus: AccountFocus.submit),
        );
        _launch(_signIn(_candidate!));
      case Consent(:final allowed):
        if (state.phase != AccountPhase.confirming) return;
        if (allowed) {
          emit(
            const AccountState(
              AccountPhase.checking,
              focus: AccountFocus.submit,
            ),
          );
          _launch(_signIn(_candidate!, approvedOrigin: _origin));
        } else {
          _candidate = null;
          emit(const AccountState(AccountPhase.editing));
          _effects.add(FocusField(AccountFocus.address));
        }
        _origin = null;
      case _Completed(:final operation, :final result):
        if (_operation != operation) return;
        _operation = null;
        final next = _reduce(state, result);
        emit(next);
        if (result is NeedsConsent) {
          _origin = result.origin;
          _effects.add(ConfirmHttp(result.origin));
        } else {
          _candidate = null;
          if (next.failure != null) _effects.add(FocusField(next.focus));
        }
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    _candidate = null;
    _operation = null;
    _signIn.cancel();
    await _effects.close();
    await super.close();
  }
}
