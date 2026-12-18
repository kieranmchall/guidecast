import 'dart:async';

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
          state.phase == AccountPhase.recovery)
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
      AccountPhase.recovery => GcPage(
        title: 'Access your saved account',
        body: GcForm(
          children: [
            GcStatus(
              kind: GcStatusKind.error,
              message: _message(state.failure ?? SignInFailure.storage),
            ),
            GcButton(
              label: 'Try again',
              autofocus: true,
              focusNode: _nodes[AccountFocus.submit],
              onPressed: () => widget.bloc.add(Restore()),
            ),
            if (state.failure == SignInFailure.accessDenied)
              GcButton(
                label: 'Sign in again',
                onPressed: () => widget.bloc.add(SignInAgain()),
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

  String _message(SignInFailure reason) {
    if (!widget.usesKeychain) {
      if (reason == SignInFailure.accessDenied) {
        return 'Guidecast can’t read your saved login. Try again or sign in again with your TV provider. Your library is still saved.';
      }
      if (reason == SignInFailure.storage) {
        return 'Guidecast can’t access secure storage. Unlock your device and try again. If the problem continues, restart your device.';
      }
    }
    return _signInMessage(reason);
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
              if (state.failure case final reason?)
                GcStatus(kind: GcStatusKind.error, message: _message(reason)),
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
