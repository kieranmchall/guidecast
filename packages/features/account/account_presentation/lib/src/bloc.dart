import 'dart:async';

import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:bloc/bloc.dart';

sealed class AccountIntent {}

final class Restore extends AccountIntent {}

final class SignInAgain extends AccountIntent {}

final class _EraseConfirmed extends AccountIntent {
  _EraseConfirmed(this.expected);
  final AccountState expected;
}

final class BackToRecovery extends AccountIntent {}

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

enum AccountPhase {
  opening,
  recovery,
  resetting,
  blocked,
  editing,
  confirming,
  checking,
  ready,
}

enum AccountFocus { address, username, password, submit }

final class AccountState {
  const AccountState(
    this.phase, {
    this.failure,
    this.storage,
    this.blocked,
    this.recovering = false,
    this.focus = AccountFocus.address,
  });
  final AccountPhase phase;
  final bool recovering;
  final SignInFailure? failure;
  final LoginStorageError? storage;
  final ResetBlocked? blocked;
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
    ResetBlocked() => AccountState(
      AccountPhase.blocked,
      blocked: result,
      focus: AccountFocus.submit,
    ),
    SignedIn() => const AccountState(AccountPhase.ready),
    NeedsSetup() => const AccountState(AccountPhase.editing),
    NeedsConsent() => AccountState(
      AccountPhase.confirming,
      recovering: current.recovering,
      focus: AccountFocus.submit,
    ),
    SignInFailed(:final reason, :final storage)
        when current.phase == AccountPhase.opening =>
      AccountState(
        AccountPhase.recovery,
        failure: reason,
        storage: storage,
        focus: AccountFocus.submit,
      ),
    SignInFailed(:final reason, :final storage) => AccountState(
      AccountPhase.editing,
      recovering: current.recovering,
      failure: reason,
      storage: storage,
      focus: switch (reason) {
        SignInFailure.differentAccount ||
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
  LoginStorageError? _recoveryStorage;
  String? _origin;
  Object? _operation;
  bool _closed = false;

  bool get canReset => _signIn.canReset;

  void eraseAfterConfirmation(AccountState expected) {
    if (!_closed) add(_EraseConfirmed(expected));
  }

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
      case _EraseConfirmed(:final expected):
        if (!canReset ||
            _operation != null ||
            !identical(expected, state) ||
            (state.phase != AccountPhase.recovery &&
                state.phase != AccountPhase.blocked) ||
            state.blocked?.stage == ResetStage.inspect)
          return;
        _candidate = null;
        _origin = null;
        _recoveryStorage = null;
        emit(const AccountState(AccountPhase.resetting));
        _launch(_signIn.eraseAfterConfirmation());
      case SignInAgain():
        if (state.phase != AccountPhase.recovery ||
            state.failure != SignInFailure.accessDenied)
          return;
        _recoveryStorage = state.storage;
        emit(const AccountState(AccountPhase.editing, recovering: true));
        _effects.add(FocusField(AccountFocus.address));
      case BackToRecovery():
        if (state.phase != AccountPhase.editing ||
            !state.recovering ||
            _candidate != null)
          return;
        emit(
          AccountState(
            AccountPhase.recovery,
            storage: _recoveryStorage,
            failure: SignInFailure.accessDenied,
            focus: AccountFocus.submit,
          ),
        );
        _effects.add(FocusField(AccountFocus.submit));
      case LocalResetCompleted():
        if (state.phase != AccountPhase.ready) return;
        _candidate = null;
        _origin = null;
        emit(const AccountState(AccountPhase.editing));
        _effects.add(FocusField(AccountFocus.address));
      case Restore():
        if (state.blocked?.stage == ResetStage.inspect) {
          emit(const AccountState(AccountPhase.opening));
          _launch(_signIn.restore());
          return;
        }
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
          AccountState(
            AccountPhase.checking,
            recovering: state.recovering,
            focus: AccountFocus.submit,
          ),
        );
        _launch(_signIn(_candidate!));
      case Consent(:final allowed):
        if (state.phase != AccountPhase.confirming) return;
        if (allowed) {
          emit(
            AccountState(
              AccountPhase.checking,
              recovering: state.recovering,
              focus: AccountFocus.submit,
            ),
          );
          _launch(_signIn(_candidate!, approvedOrigin: _origin));
        } else {
          _candidate = null;
          emit(
            AccountState(AccountPhase.editing, recovering: state.recovering),
          );
          _effects.add(FocusField(AccountFocus.address));
        }
        _origin = null;
      case _Completed(:final operation, :final result):
        if (_operation != operation) return;
        _operation = null;
        final next = _reduce(state, result);
        if (!next.recovering) _recoveryStorage = null;
        emit(next);
        if (result is NeedsConsent) {
          _origin = result.origin;
          _effects.add(ConfirmHttp(result.origin));
        } else {
          _candidate = null;
          if (next.failure != null || next.blocked != null) {
            _effects.add(FocusField(next.focus));
          }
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
