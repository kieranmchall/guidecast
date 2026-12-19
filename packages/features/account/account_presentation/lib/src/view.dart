import 'dart:async';

import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, State, StatefulWidget, Widget;
import 'package:flutter_bloc/flutter_bloc.dart';

import 'bloc.dart';

class SignInPage extends StatefulWidget {
  const SignInPage({
    super.key,
    required this.bloc,
    this.signedIn,
    this.usesKeychain = false,
  });
  final Widget? signedIn;
  final bool usesKeychain;
  final AccountBloc bloc;
  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  final _nodes = {for (final field in AccountFocus.values) field: FocusNode()};
  String _address = '', _username = '', _password = '';
  late final StreamSubscription<AccountEffect> _effects;

  @override
  void initState() {
    super.initState();
    _effects = widget.bloc.effects.listen(_handle);
    widget.bloc.add(Restore());
  }

  Future<void> _handle(AccountEffect effect) async {
    if (!mounted) return;
    switch (effect) {
      case ConfirmHttp(:final origin):
        final allowed = await GcConfirmation.ask(
          context,
          title: 'Use an insecure connection?',
          message:
              'Anyone on the network could read your username, password and viewing activity. Allow HTTP for $origin only?',
          cancel: 'Go back',
          confirm: 'Allow HTTP',
        );
        if (mounted) widget.bloc.add(Consent(allowed));
      case FocusField(:final field):
        GcFocus.afterLayout(_nodes[field]!);
    }
  }

  bool _asking = false;

  Future<void> _confirmReset(AccountState state) async {
    if (_asking) return;
    _asking = true;
    try {
      final erase = await GcConfirmation.ask(
        context,
        title: 'Sign out and erase all local data?',
        message: 'This is a full reset, like Forgot PIN. It permanently removes your saved login, subtitle session, PIN, restrictions, settings, favourites, history, artwork, listings and TV guides from this device. You will need to sign in again.',
        cancel: 'Cancel',
        confirm: 'Erase and sign out',
      );
      if (!mounted || !identical(widget.bloc.state, state)) return;
      if (erase) {
        GcArtwork.evictAll();
        widget.bloc.eraseAfterConfirmation(state);
      } else {
        GcFocus.afterLayout(_nodes[AccountFocus.submit]!);
      }
    } finally {
      _asking = false;
    }
  }

  @override
  void dispose() {
    _effects.cancel();
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocConsumer<AccountBloc, AccountState>(
    bloc: widget.bloc,
    listener: (_, state) {
      if (state.phase == AccountPhase.ready ||
          state.phase == AccountPhase.recovery ||
          state.phase == AccountPhase.blocked ||
          state.phase == AccountPhase.resetting)
        _address = _username = _password = '';
    },
    builder: (_, state) => switch (state.phase) {
      AccountPhase.opening => const GcPage(
        title: 'Guidecast',
        body: GcStatus(
          kind: GcStatusKind.loading,
          message: 'Opening your account…',
        ),
      ),
      AccountPhase.resetting => const GcPage(
        title: 'Sign out',
        body: GcStatus(
          kind: GcStatusKind.loading,
          message: 'Clearing local data…',
        ),
      ),
      AccountPhase.blocked => GcPage(
        title: 'Sign-out incomplete',
        body: GcForm(
          children: [
            GcStatus(
              kind: GcStatusKind.error,
              message: _resetMessage(state.blocked!),
            ),
            GcButton(
              label: state.blocked!.stage == ResetStage.inspect
                  ? 'Try again'
                  : 'Resume sign-out',
              autofocus: true,
              focusNode: _nodes[AccountFocus.submit],
              onPressed: state.blocked!.stage == ResetStage.inspect
                  ? () => widget.bloc.add(Restore())
                  : () => _confirmReset(state),
            ),
          ],
        ),
      ),
      AccountPhase.recovery => GcPage(
        title: 'Access your saved account',
        body: GcForm(
          children: [
            GcStatus(kind: GcStatusKind.error, message: _message(state)),
            GcButton(
              label: 'Try again',
              autofocus: true,
              focusNode: _nodes[AccountFocus.submit],
              onPressed: () => widget.bloc.add(Restore()),
            ),
            if (state.failure == SignInFailure.accessDenied &&
                (widget.usesKeychain ||
                    state.storage?.cause != LoginStorageCause.unavailable))
              GcButton(
                label: 'Sign in again',
                onPressed: () => widget.bloc.add(SignInAgain()),
              ),
            if (widget.bloc.canReset)
              GcButton(
                label: 'Sign out',
                kind: GcButtonKind.secondary,
                onPressed: () => _confirmReset(state),
              ),
          ],
        ),
      ),
      AccountPhase.ready =>
        widget.signedIn ??
            const GcPage(
              title: 'Guidecast',
              body: GcStatus(message: 'Signed in on this device.'),
            ),
      _ when state.recovering => GcBack(
        onBack: () => widget.bloc.add(BackToRecovery()),
        child: _form(state),
      ),
      _ => _form(state),
    },
  );

  String _resetMessage(ResetBlocked failure) {
    final stage = switch (failure.stage) {
      ResetStage.interrupted => 'Sign-out was interrupted.',
      ResetStage.inspect =>
        'Guidecast could not check for an unfinished sign-out.',
      ResetStage.mark => 'Guidecast could not save the reset request.',
      ResetStage.library => 'Guidecast could not remove the local library.',
      ResetStage.vault => 'Guidecast could not clear secure storage.',
      ResetStage.verify =>
        'Guidecast could not confirm that all data was cleared.',
      ResetStage.finish => 'Guidecast could not finish the reset.',
      ResetStage.unknown => 'Guidecast could not complete sign-out.',
    };
    final guidance = switch (failure.cause) {
      ResetCause.busy => 'Another account change is in progress. Wait for it to finish and try again.',
      ResetCause.changed =>
        'The account changed. Reopen Guidecast before trying again.',
      ResetCause.pending => 'Resume sign-out to finish the reset.',
      ResetCause.denied => 'Allow storage access and try again.',
      ResetCause.unavailable => 'Unlock secure storage and try again.',
      ResetCause.closed => 'Reopen Guidecast and try again.',
      ResetCause.files =>
        'Check available space and storage access, then try again.',
      ResetCause.incomplete => 'Check secure storage and resume sign-out.',
      ResetCause.invalid ||
      ResetCause.missing ||
      ResetCause.failed ||
      ResetCause.unknown =>
        'Try again. If this continues, request help with this code.',
    };
    return '$stage Your library is locked. $guidance (${failure.code})';
  }

  String _message(AccountState state) {
    final reason = state.failure ?? SignInFailure.storage;
    if ((widget.usesKeychain && state.storage == null) ||
        (reason != SignInFailure.accessDenied &&
            reason != SignInFailure.storage)) {
      return _signInMessage(reason);
    }
    final problem =
        state.storage ??
        LoginStorageError(
          state.phase == AccountPhase.recovery
              ? LoginStorageStep.restore
              : LoginStorageStep.save,
          reason == SignInFailure.accessDenied
              ? LoginStorageCause.denied
              : LoginStorageCause.unknown,
        );
    final action = switch (problem.step) {
      LoginStorageStep.restore => 'read your saved login',
      LoginStorageStep.recheck => 'confirm your saved login',
      LoginStorageStep.save => 'save your login',
      LoginStorageStep.cleanup => 'finish clearing your saved login',
    };
    final guidance = switch (problem.cause) {
      LoginStorageCause.denied
          when widget.usesKeychain &&
              problem.step == LoginStorageStep.restore =>
        'Allow Keychain access and try again, or sign in again with your TV provider. Your library is still saved.',
      LoginStorageCause.denied when widget.usesKeychain =>
        'Allow Keychain access and try again.',
      LoginStorageCause.unavailable when widget.usesKeychain =>
        'Unlock your login keychain and try again.',
      LoginStorageCause.denied when problem.step == LoginStorageStep.restore => 'Allow access and try again, or sign in again with your TV provider. Your library is still saved.',
      LoginStorageCause.denied =>
        'Allow access to secure storage and try again.',
      LoginStorageCause.unavailable => 'Unlock your device and try again.',
      LoginStorageCause.missing || LoginStorageCause.invalid =>
        'Keep your app data and request help with this code.',
      LoginStorageCause.channel || LoginStorageCause.reply => 'The storage service did not respond correctly. Reopen Guidecast and try again.',
      LoginStorageCause.fileAccess ||
      LoginStorageCause.fileRead ||
      LoginStorageCause.fileWrite =>
        'Check available device storage and try again. Keep your app data.',
      LoginStorageCause.fileDenied || LoginStorageCause.keyDenied =>
        'Unlock your device profile and try again. Keep your app data.',
      LoginStorageCause.keyAccess ||
      LoginStorageCause.keyCreate ||
      LoginStorageCause.decrypt ||
      LoginStorageCause.encrypt =>
        'Secure storage is unavailable. Unlock your device and try again.',
      LoginStorageCause.keyMissing ||
      LoginStorageCause.envelope ||
      LoginStorageCause.authentication ||
      LoginStorageCause.decode => 'The saved login could not be verified. Keep your app data and request help with this code.',
      LoginStorageCause.changed =>
        'Your saved login changed. Reopen Guidecast and try again.',
      LoginStorageCause.pending => 'Reopen Guidecast to finish the reset.',
      LoginStorageCause.closed => 'Reopen Guidecast and try again.',
      LoginStorageCause.failed =>
        'Check storage access and available space, then try again.',
      LoginStorageCause.unknown =>
        'Try again. If this continues, request help with this code.',
    };
    return 'Guidecast can’t $action. $guidance (${problem.code})';
  }

  Widget _form(AccountState state) {
    final editable = state.phase == AccountPhase.editing;
    return GcPage(
      title: state.recovering ? 'Sign in again' : 'Sign in to Guidecast',
      description: state.recovering
          ? 'Use the same TV provider, server and username to reopen your saved library.'
          : 'Use the Xtream Codes login from your TV provider.',
      body: GcSections(
        primary: GcPanel(
          title: 'Provider details',
          child: GcForm(
            children: [
              GcTextField(
                label: 'Server address',
                autofocus: true,
                focusNode: _nodes[AccountFocus.address],
                onChanged: editable ? (value) => _address = value : null,
              ),
              GcTextField(
                label: 'Username',
                focusNode: _nodes[AccountFocus.username],
                onChanged: editable ? (value) => _username = value : null,
              ),
              GcPasswordField(
                label: 'Password',
                focusNode: _nodes[AccountFocus.password],
                onChanged: editable ? (value) => _password = value : null,
              ),
              GcButton(
                label: state.failure == null ? 'Sign in' : 'Try again',
                focusNode: _nodes[AccountFocus.submit],
                onPressed: editable
                    ? () => widget.bloc.submit(
                        Login(_address, _username, _password),
                      )
                    : null,
              ),
              if (state.recovering)
                GcButton(
                  label: 'Back',
                  onPressed: editable
                      ? () => widget.bloc.add(BackToRecovery())
                      : null,
                ),
              if (state.failure != null)
                GcStatus(kind: GcStatusKind.error, message: _message(state)),
              if (state.phase == AccountPhase.checking)
                const GcStatus(
                  kind: GcStatusKind.loading,
                  message: 'Checking your account…',
                ),
            ],
          ),
        ),
        secondary: const GcPanel(
          title: 'Connection and privacy',
          child: GcForm(
            children: [
              GcStatus(
                message: 'Include the port and path if your provider gave you one. Guidecast uses HTTPS by default.',
              ),
              GcStatus(
                message: 'After sign-in, your login stays in the secure storage on this device.',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _signInMessage(SignInFailure reason) => switch (reason) {
  SignInFailure.address =>
    'Enter a valid server address without a username, password or query.',
  SignInFailure.fields => 'Enter both your username and password.',
  SignInFailure.rejected =>
    'Sign-in rejected. Check your username and password.',
  SignInFailure.expired =>
    'Your subscription has expired. Contact your provider to renew it.',
  SignInFailure.unreachable =>
    'Server unreachable. Check your connection and server address.',
  SignInFailure.certificate => 'The server certificate could not be verified. Check the address or contact your provider.',
  SignInFailure.redirect => 'Unsafe redirect blocked. Ask your provider for the correct secure address.',
  SignInFailure.malformed =>
    'Unexpected server response. Check the Xtream Codes address.',
  SignInFailure.accessDenied => 'Guidecast can’t read your saved login. Allow Keychain access and try again, or sign in again with your TV provider. Your library is still saved.',
  SignInFailure.differentAccount =>
    'Use the same server and username as your saved account.',
  SignInFailure.storage => 'Guidecast can’t access secure storage. Unlock your login keychain and check that you’re using a trusted version of Guidecast. Then try again.',
  SignInFailure.cancelled => 'Sign-in cancelled. Try again.',
};
