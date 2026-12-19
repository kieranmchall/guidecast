part of 'settings.dart';

class SubtitleSettings extends StatelessWidget {
  const SubtitleSettings({
    super.key,
    required this.account,
    required this.guard,
    required this.authorize,
  });
  final ManageSubtitleAccount account;
  final bool Function() Function() guard;
  final Future<EditError?> Function(String) authorize;

  @override
  Widget build(BuildContext context) => GcPanel(
    title: 'Subtitles',
    child: GcButton(
      label: 'OpenSubtitles account',
      kind: GcButtonKind.secondary,
      onPressed: () {
        final current = guard();
        GcTheatre.open(
          context,
          (close) =>
              _SubtitleForm(settings: this, current: current, close: close),
        );
      },
    ),
  );
}

enum _Mode {
  checking,
  status,
  connected,
  expired,
  connect,
  disconnect,
  authenticating,
  saving,
  hidden,
}

typedef _SessionView = ({_Mode mode, SubtitleFailure? failure, EditError? pin});

class _SessionCubit extends Cubit<_SessionView> {
  _SessionCubit() : super((mode: _Mode.checking, failure: null, pin: null));
  void show(_Mode mode, {SubtitleFailure? failure, EditError? pin}) {
    if (!isClosed) emit((mode: mode, failure: failure, pin: pin));
  }
}

class _SubtitleForm extends StatefulWidget {
  const _SubtitleForm({
    required this.settings,
    required this.current,
    required this.close,
  });
  final SubtitleSettings settings;
  final bool Function() current;
  final void Function() close;
  @override
  State<_SubtitleForm> createState() => _SubtitleFormState();
}

class _SubtitleFormState extends State<_SubtitleForm>
    with WidgetsBindingObserver {
  final _bloc = _SessionCubit();
  ManageSubtitleAccount get _account => widget.settings.account;
  bool _closed = false, _hidden = false;
  Timer? _timer;
  String _name = '', _password = '', _pin = '';
  UniqueKey _fields = UniqueKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check(initial: true);
  }

  void _wipe() {
    _fields = UniqueKey();
    _name = _password = _pin = '';
  }

  bool get _active => mounted && !_closed && !_hidden;
  void _cancel() {
    _timer?.cancel();
    _wipe();
    if (_bloc.state.mode == _Mode.authenticating ||
        _bloc.state.mode == _Mode.checking) {
      _account.cancel();
    }
  }

  void _leave() {
    if (_closed || _bloc.state.mode == _Mode.saving) return;
    _cancel();
    _closed = true;
    widget.close();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_active) return;
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _cancel();
      _hidden = true;
      if (_bloc.state.mode != _Mode.saving) {
        _bloc.show(_Mode.hidden);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (!_closed) _cancel();
    _closed = true;
    _bloc.close();
    super.dispose();
  }

  void _status(DateTime? expiry, {SubtitleFailure? failure}) {
    if (!mounted || _closed) return;
    _timer?.cancel();
    _wipe();
    if (_hidden) {
      _bloc.show(_Mode.hidden, failure: failure);
    } else if (expiry == null) {
      _bloc.show(_Mode.status, failure: failure);
    } else {
      final remaining = _account.remaining(expiry);
      if (remaining <= Duration.zero) {
        _bloc.show(_Mode.expired);
      } else {
        _bloc.show(_Mode.connected);
        _timer = Timer(remaining, () {
          if (_active) _check();
        });
      }
    }
  }

  Future<void> _check({bool initial = false}) async {
    if (!_active || (!initial && _account.pending != null)) return;
    _timer?.cancel();
    _wipe();
    _bloc.show(_Mode.checking);
    try {
      final expiry = await _account.inspect();
      if (_active) _status(expiry);
    } on SubtitleFailure catch (issue) {
      if (_active) _status(null, failure: issue);
    }
  }

  void _edit(_Mode mode, {SubtitleFailure? failure, EditError? pin}) {
    _timer?.cancel();
    _wipe();
    _bloc.show(mode, failure: failure, pin: pin);
  }

  Future<void> _apply() async {
    final mode = _bloc.state.mode;
    if (!_active || (mode != _Mode.connect && mode != _Mode.disconnect)) return;
    final login = mode == _Mode.connect
        ? SubtitleLogin(_name, _password)
        : null;
    final pin = _pin;
    _wipe();
    _bloc.show(_Mode.authenticating);
    try {
      final expiry = await _account.change(
        login: login,
        authorize: () => widget.settings.authorize(pin),
        current: () => _active && widget.current(),
        committing: () => _bloc.show(_Mode.saving),
      );
      _status(expiry);
    } on EditError catch (error) {
      if (_active) _edit(mode, pin: error);
    } on SubtitleFailure catch (issue) {
      if (_active) {
        _edit(mode, failure: issue);
      } else if (_bloc.state.mode == _Mode.saving) {
        _status(null, failure: issue);
      }
    }
  }

  Widget _actions(_SessionView view, FocusNode first) {
    final expired = view.mode == _Mode.expired;
    final saved = view.mode == _Mode.connected || expired;
    final connect = view.mode == _Mode.connect;
    final form = connect || view.mode == _Mode.disconnect;
    final configured = _account.configured;
    // A corrupt subtitle record can be replaced or deleted after the
    // normal PIN check. A locked or inaccessible vault grants neither action.
    final invalid =
        view.mode == _Mode.status &&
        view.failure?.step == SubtitleStep.inspect &&
        view.failure?.cause == SubtitleCause.invalid;
    final canConnect =
        configured && (invalid || view.failure == null && (!saved || expired));
    return GcForm(
      children: [
        if (view.failure case final issue?)
          GcStatus(
            message: _subtitleMessage(issue, configured: configured),
            kind: GcStatusKind.error,
          ),
        if (view.pin case final pin?)
          GcStatus(
            message: '${_message(pin)} (${pin.code})',
            kind: GcStatusKind.error,
          ),
        if (form) ...[
          if (connect) ...[
            GcTextField(
              label: 'OpenSubtitles username',
              focusNode: first,
              onChanged: (text) => _name = text,
            ),
            GcPasswordField(
              label: 'OpenSubtitles password',
              onChanged: (text) => _password = text,
            ),
          ] else
            const GcStatus(
              message: 'Remove the saved subtitle session from this device? Your provider login will stay unchanged.',
            ),
          GcPasswordField(
            label: 'Guidecast PIN (if set)',
            focusNode: connect ? null : first,
            onChanged: (text) => _pin = text,
          ),
          GcButton(
            label: connect ? 'Connect' : 'Remove session',
            onPressed: _apply,
          ),
          GcButton(
            label: 'Cancel',
            kind: GcButtonKind.secondary,
            onPressed: _check,
          ),
        ] else if (view.mode == _Mode.status || saved) ...[
          if (view.failure == null)
            GcStatus(
              message: !saved
                  ? 'Not connected.'
                  : expired
                  ? _subtitleMessage(
                      const SubtitleFailure(
                        SubtitleStep.inspect,
                        SubtitleCause.expired,
                      ),
                    )
                  : 'Session saved on this device.',
            ),
          if (!configured)
            GcStatus(
              message: _subtitleMessage(
                const SubtitleFailure(
                  SubtitleStep.login,
                  SubtitleCause.unavailable,
                ),
              ),
            ),
          if (canConnect)
            GcButton(
              label: 'Connect OpenSubtitles',
              focusNode: first,
              onPressed: () => _edit(_Mode.connect),
            ),
          GcButton(
            label: 'Check status',
            focusNode: canConnect || invalid ? null : first,
            kind: GcButtonKind.secondary,
            onPressed: _check,
          ),
          if (saved || invalid)
            GcButton(
              label: 'Disconnect',
              focusNode: invalid && !canConnect ? first : null,
              kind: GcButtonKind.secondary,
              onPressed: () => _edit(_Mode.disconnect),
            ),
          GcButton(
            label: 'Close',
            kind: GcButtonKind.secondary,
            onPressed: _leave,
          ),
        ] else if (view.mode == _Mode.hidden) ...[
          const GcStatus(
            message: 'For your privacy, reopen this screen from Settings.',
          ),
          GcButton(label: 'Close', focusNode: first, onPressed: _leave),
        ] else ...[
          GcStatus(
            kind: GcStatusKind.loading,
            message: switch (view.mode) {
              _Mode.saving => 'Saving changes…',
              _Mode.authenticating => 'Checking sign-in…',
              _ => 'Checking saved session…',
            },
          ),
          if (view.mode != _Mode.saving)
            GcButton(
              label: 'Cancel',
              autofocus: true,
              kind: GcButtonKind.secondary,
              onPressed: _leave,
            ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => GcBack(
    onBack: _leave,
    child: BlocBuilder<_SessionCubit, _SessionView>(
      bloc: _bloc,
      builder: (_, view) => GcPage(
        title: 'OpenSubtitles',
        body: GcSections(
          primary: GcPanel(
            title: switch (view.mode) {
              _Mode.connect => 'Connect your account',
              _Mode.disconnect => 'Disconnect OpenSubtitles',
              _ => 'Connection status',
            },
            child: _SessionFields(
              key: _fields,
              actions: (first) => _actions(view, first),
            ),
          ),
          secondary: const GcPanel(
            title: 'About this connection',
            child: GcStatus(
              message: 'OpenSubtitles uses a separate account. Guidecast saves only the session in secure storage. Checking status uses the saved expiry on this device.',
            ),
          ),
        ),
      ),
    ),
  );
}

/// Each keyed replacement owns its initial focus. Moving the same node
/// between forms can transfer focus without notifying the new focus ring.
class _SessionFields extends StatefulWidget {
  const _SessionFields({super.key, required this.actions});
  final Widget Function(FocusNode) actions;

  @override
  State<_SessionFields> createState() => _SessionFieldsState();
}

class _SessionFieldsState extends State<_SessionFields> {
  final _first = FocusNode();
  @override
  void initState() {
    super.initState();
    GcFocus.afterLayout(_first);
  }

  @override
  void dispose() {
    _first.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.actions(_first);
}

String _subtitleMessage(SubtitleFailure issue, {bool configured = false}) {
  final message = switch (issue.cause) {
    SubtitleCause.unavailable =>
      'OpenSubtitles sign-in is unavailable in this build.',
    SubtitleCause.invalidInput =>
      'Check your OpenSubtitles username and password.',
    SubtitleCause.cancelled => 'Cancelled. Reopen this screen from Settings.',
    SubtitleCause.busy => 'Another change is in progress. Try again shortly.',
    SubtitleCause.rejected =>
      'Sign-in rejected. Check your OpenSubtitles login.',
    SubtitleCause.limited => 'Request limit reached. Try again later.',
    SubtitleCause.expired when issue.step == SubtitleStep.login =>
      'The new session expired before it could be saved. Sign in again.',
    SubtitleCause.expired => 'The saved sign-in has expired.',
    SubtitleCause.refused || SubtitleCause.tls =>
      'A secure connection could not be verified. Try again later.',
    SubtitleCause.forbidden =>
      'OpenSubtitles refused access. Check your account.',
    SubtitleCause.offline ||
    SubtitleCause.timeout ||
    SubtitleCause.interrupted ||
    SubtitleCause.closed => 'Check your connection and try again.',
    SubtitleCause.server ||
    SubtitleCause.malformed ||
    SubtitleCause.invalidResponse =>
      'Unexpected service response. Try again later.',
    SubtitleCause.denied => 'Allow secure storage access and try again.',
    SubtitleCause.inaccessible ||
    SubtitleCause.storage ||
    SubtitleCause.vaultClosed => 'Unlock secure storage and reopen Guidecast.',
    SubtitleCause.invalid when issue.step == SubtitleStep.inspect =>
      configured
          ? 'Invalid saved sign-in. Connect again or disconnect to remove it.'
          : 'Invalid saved sign-in. Disconnect to remove it.',
    SubtitleCause.missing || SubtitleCause.cleanup || SubtitleCause.invalid =>
      'Check secure storage and reopen Guidecast for recovery.',
    SubtitleCause.archiveBusy =>
      'Subtitle storage is busy. Account unchanged. Try again shortly.',
    SubtitleCause.archiveUnknown ||
    SubtitleCause.archiveInvalid ||
    SubtitleCause.archiveClosed ||
    SubtitleCause.archiveFinished ||
    SubtitleCause.archiveStorage ||
    SubtitleCause.archiveMigration => 'Could not revoke saved subtitles. Account unchanged. Reopen Guidecast and retry.',
    SubtitleCause.unknown =>
      'Unable to complete this step. Reopen Settings and try again.',
  };
  return '$message (${issue.code})';
}
