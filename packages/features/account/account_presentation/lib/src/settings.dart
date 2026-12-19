import 'dart:async';

import 'package:account_application/account_application.dart';
import 'package:account_application/subtitles.dart';
import 'package:account_domain/account_domain.dart';
import 'package:account_domain/subtitles.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show
        AppLifecycleState,
        WidgetsBinding,
        WidgetsBindingObserver,
        BuildContext,
        FocusNode,
        State,
        StatefulWidget,
        UniqueKey,
        StatelessWidget,
        Widget;
import 'package:flutter_bloc/flutter_bloc.dart';

part 'subtitles.dart';

/// Keep the draft in the modal scope only. No saved password is read into
/// the editor and no field, PIN, origin or provider response enters state.
class AccountSettings extends StatelessWidget {
  const AccountSettings({
    super.key,
    required this.editor,
    required this.guard,
    required this.authorize,
    required this.clear,
    required this.complete,
    required this.interrupted,
  });
  final EditAccount editor;
  final bool Function() Function() guard;
  final Future<EditError?> Function(String) authorize;
  final ClearAccount clear;
  final void Function(AccountChange) complete;
  final void Function(EditError) interrupted;

  void _open(BuildContext context, bool signingOut) {
    final current = guard();
    GcTheatre.open(
      context,
      (close) => _AccountForm(
        settings: this,
        current: current,
        close: close,
        signingOut: signingOut,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => GcPanel(
    title: 'Provider login',
    child: GcForm(
      children: [
        GcButton(label: 'Edit login', onPressed: () => _open(context, false)),
        GcButton(
          label: 'Sign out',
          kind: GcButtonKind.secondary,
          onPressed: () => _open(context, true),
        ),
      ],
    ),
  );
}

enum _Phase { editing, checking, saving, saved, expired }

typedef _EditState = ({_Phase phase, EditError? issue});

final class _EditCubit extends Cubit<_EditState> {
  _EditCubit() : super((phase: _Phase.editing, issue: null));
  void show(_Phase phase, [EditError? issue]) {
    if (!isClosed) emit((phase: phase, issue: issue));
  }
}

class _AccountForm extends StatefulWidget {
  const _AccountForm({
    required this.settings,
    required this.current,
    required this.close,
    required this.signingOut,
  });
  final AccountSettings settings;
  final bool Function() current;
  final void Function() close;
  final bool signingOut;

  @override
  State<_AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<_AccountForm>
    with WidgetsBindingObserver {
  final _bloc = _EditCubit();
  final _submit = FocusNode();
  final _first = FocusNode();
  final _dialogs = GcConfirmationScope();
  UniqueKey _formKey = UniqueKey();
  bool _hidden = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    GcFocus.afterLayout(_first);
  }

  String _server = '', _username = '', _password = '', _pin = '';
  bool _closed = false;
  bool _clearing = false;

  void _leave() {
    if (_closed || _bloc.state.phase == _Phase.saving) return;
    _closed = true;
    if (_bloc.state.phase == _Phase.checking) widget.settings.editor.cancel();
    widget.close();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_closed || _bloc.state.phase == _Phase.saved) return;
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _hidden = true;
      _dialogs.dismiss();
      _server = _username = _password = _pin = '';
      if (_bloc.state.phase == _Phase.saving) return;
      widget.settings.editor.cancel();
      _bloc.show(_Phase.expired);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (!_closed && _bloc.state.phase == _Phase.checking) {
      widget.settings.editor.cancel();
    }
    _closed = true;
    _bloc.close();
    _first.dispose();
    _submit.dispose();
    super.dispose();
  }

  Future<bool> _confirm(bool signingOut) => _dialogs.ask(
    context,
    title: signingOut
        ? 'Sign out and erase this library?'
        : 'Replace this account?',
    message:
        'This permanently erases the current login, subtitle session, library, TV guide sources, '
        'guide corrections, artwork, favourites, viewing progress and history, '
        'settings, PIN and group restrictions on this device. This cannot be undone '
        'even if secure storage fails.',
    cancel: 'Keep current account',
    confirm: signingOut ? 'Erase and sign out' : 'Erase and replace',
  );

  Future<void> _apply() async {
    if (_closed || _bloc.state.phase != _Phase.editing) return;
    final settings = widget.settings;
    _bloc.show(_Phase.checking);
    try {
      final change = await settings.editor.run(
        input: widget.signingOut ? null : Login(_server, _username, _password),
        authorize: () => settings.authorize(_pin),
        current: () => mounted && !_closed && !_hidden && widget.current(),
        consent: (origin) => _dialogs.ask(
          context,
          title: 'Use an insecure connection?',
          message:
              'Anyone on the network could read your login and viewing activity. Allow HTTP for $origin only?',
          cancel: 'Go back',
          confirm: 'Allow HTTP',
        ),
        confirm: _confirm,
        committing: () {
          // A write can fail before the saving page paints. Retire the
          // field controllers together with their backing draft.
          _formKey = UniqueKey();
          _server = _username = _password = _pin = '';
          _bloc.show(_Phase.saving);
        },
        clear: () {
          _clearing = true;
          return settings.clear();
        },
      );
      if (!mounted || _closed) return;
      _bloc.show(_Phase.saved);
      if (change != AccountChange.rotated) {
        _leave();
        settings.complete(change);
      }
    } on EditError catch (issue) {
      if (!mounted || _closed || _bloc.state.phase == _Phase.expired) return;
      if (_hidden && !_clearing) {
        _bloc.show(_Phase.expired, issue);
        return;
      }
      final resetForm = _bloc.state.phase == _Phase.saving;
      _bloc.show(_Phase.editing, issue);
      if (_clearing) {
        _leave();
        settings.interrupted(issue);
      } else {
        GcFocus.afterLayout(resetForm ? _first : _submit);
      }
    }
  }

  @override
  Widget build(BuildContext context) => GcBack(
    onBack: _leave,
    child: BlocBuilder<_EditCubit, _EditState>(
      bloc: _bloc,
      builder: (_, state) {
        if (state.phase == _Phase.saving) {
          return const GcPage(
            title: 'Provider login',
            body: GcStatus(
              kind: GcStatusKind.loading,
              message: 'Saving changes…',
            ),
          );
        }
        if (state.phase == _Phase.expired) {
          return GcPage(
            title: state.issue == null
                ? 'Account change cancelled'
                : 'Could not save login',
            description: state.issue == null
                ? 'For your privacy, reopen this form from Settings.'
                : '${_message(state.issue!)} (${state.issue!.code}) Reopen this form from Settings.',
            body: GcButton(label: 'Close', autofocus: true, onPressed: _leave),
          );
        }
        final edit = state.phase == _Phase.editing;
        return GcPage(
          title: widget.signingOut ? 'Sign out' : 'Edit login',
          body: GcSections(
            secondary: GcPanel(
              title: 'Your data',
              child: GcForm(
                children: [
                  if (!widget.signingOut)
                    const GcStatus(
                      message: 'Use the same server and username to update only your password. Changing accounts erases this library.',
                    ),
                  const GcStatus(
                    message: 'If you forgot your PIN, choose Forgot PIN in Settings to erase all data on this device.',
                  ),
                ],
              ),
            ),
            primary: GcPanel(
              title: 'Provider login',
              child: GcForm(
                key: _formKey,
                children: [
                  if (state.phase == _Phase.saved) ...[
                    const GcStatus(
                      message: 'Login updated. Your library and settings are unchanged.',
                    ),
                    GcButton(label: 'Done', autofocus: true, onPressed: _leave),
                  ] else ...[
                    if (!widget.signingOut) ...[
                      GcTextField(
                        label: 'Server address',
                        focusNode: _first,
                        onChanged: edit ? (value) => _server = value : null,
                      ),
                      GcTextField(
                        label: 'Username',
                        onChanged: edit ? (value) => _username = value : null,
                      ),
                      GcPasswordField(
                        label: 'Password',
                        onChanged: edit ? (value) => _password = value : null,
                      ),
                    ],
                    GcPasswordField(
                      label: 'Current PIN (if set)',
                      focusNode: widget.signingOut ? _first : null,
                      onChanged: edit ? (value) => _pin = value : null,
                    ),
                    if (state.issue case final issue?)
                      GcStatus(
                        kind: GcStatusKind.error,
                        message: '${_message(issue)} (${issue.code})',
                      ),
                    if (edit)
                      GcButton(
                        focusNode: _submit,
                        label: widget.signingOut
                            ? 'Continue'
                            : 'Verify and save',
                        onPressed: _apply,
                      )
                    else
                      const GcStatus(
                        kind: GcStatusKind.loading,
                        message: 'Checking your account…',
                      ),
                    GcButton(
                      label: 'Cancel',
                      kind: GcButtonKind.secondary,
                      onPressed: _leave,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

String _message(EditError issue) => switch (issue.reason) {
  EditIssue.invalidAddress => 'Check the server address and port.',
  EditIssue.missingFields => 'Enter a username and password.',
  EditIssue.rejected => 'Login rejected. Check the username and password.',
  EditIssue.expired => 'Subscription expired. Contact your provider.',
  EditIssue.offline ||
  EditIssue.timeout ||
  EditIssue.interrupted ||
  EditIssue.clientClosed ||
  EditIssue.unreachable => 'Cannot reach the server. Check the connection.',
  EditIssue.certificate =>
    'Certificate not verified. Check the secure address.',
  EditIssue.redirect =>
    'Unsafe address or redirect. Ask for the direct secure address.',
  EditIssue.invalidResponse ||
  EditIssue.malformed => 'Unexpected response. Check the provider address.',
  EditIssue.cancelled => 'Change cancelled. Close this form and try again.',
  EditIssue.changed => 'The saved account changed. Reopen Guidecast.',
  EditIssue.pinRequired => 'Enter your current four-digit PIN.',
  EditIssue.wrongPin => 'Incorrect PIN. Please try again.',
  EditIssue.throttled => 'Too many attempts. Wait before trying again.',
  EditIssue.pinRecord =>
    'Cannot read the saved PIN. Use Forgot PIN in Settings for a full reset.',
  EditIssue.pinBusy => 'PIN attempts are busy. Wait and try again.',
  EditIssue.pinStorage =>
    'Cannot check PIN attempts. Check local storage and reopen Guidecast.',
  EditIssue.pinUnavailable =>
    'Cannot check the PIN. Check secure storage or use Forgot PIN in Settings.',
  EditIssue.readDenied ||
  EditIssue.writeDenied => 'Allow secure storage access and try again.',
  EditIssue.readInaccessible ||
  EditIssue.writeInaccessible ||
  EditIssue.readUnknown ||
  EditIssue.writeUnknown ||
  EditIssue.writeClosed ||
  EditIssue.readFailed ||
  EditIssue.writeFailed ||
  EditIssue.closed =>
    'Cannot access secure storage. Unlock it and reopen Guidecast.',
  EditIssue.writeMissing ||
  EditIssue.writeInvalid ||
  EditIssue.writeCleanup ||
  EditIssue.missing ||
  EditIssue.invalidRecord ||
  EditIssue.cleanup =>
    'Cannot verify the current account. Reopen Guidecast for recovery.',
  EditIssue.verification || EditIssue.unknown =>
    'Unable to check this change. Close this form and try again.',
};
