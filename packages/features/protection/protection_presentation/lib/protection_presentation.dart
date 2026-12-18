import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, State, StatefulWidget, StatelessWidget, ValueKey, Widget;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder;
import 'package:protection_application/protection_application.dart';
import 'package:protection_domain/protection_domain.dart';

sealed class _Intent {}

final class _Ask extends _Intent {
  _Ask(this.request);
  final Challenge request;
}

final class _Available extends _Intent {
  _Available(this.configured);
  final bool? configured;
}

final class _Clear extends _Intent {}

final class _Started extends _Intent {}

final class _Finished extends _Intent {
  _Finished(this.decision);
  final Decision decision;
}

typedef _State = ({Challenge? request, bool busy, Decision? error});
const _idle = (request: null, busy: false, error: null);

/// Only challenges and outcomes enter the reducer. Never enqueue PIN text.
final class ProtectionBloc extends Bloc<_Intent, _State> {
  ProtectionBloc(this.policy) : super(_idle) {
    on<_Intent>(
      _handle,
      transformer: (events, mapper) => events.asyncExpand(mapper),
    );
  }
  final ManageProtection policy;
  bool _closed = false;
  bool _working = false;

  /// Discard any partially entered PIN when the app leaves the foreground.
  void dismissInput() {
    if (!_closed) add(_Clear());
  }

  void ask(Action action, [GroupId? group]) {
    if (!_closed) add(_Ask((action: action, group: group)));
  }

  void _handle(_Intent event, Emitter<_State> emit) {
    if (_closed) return;
    final request = state.request;
    switch (event) {
      case _Ask():
        if (request != null) return;
        emit((request: event.request, busy: true, error: null));
        _check();
      case _Available(:final configured):
        if (request == null) return;
        if (configured == false &&
            (request.action == Action.changePin ||
                request.action == Action.protect)) {
          emit((
            request: (action: Action.setPin, group: request.group),
            busy: false,
            error: null,
          ));
        } else {
          emit((
            request: request,
            busy: false,
            error: configured == true ? null : Decision.unavailable,
          ));
        }
      case _Clear():
        if (!state.busy && !_working) emit(_idle);
      case _Started():
        emit((request: request, busy: true, error: null));
      case _Finished(:final decision):
        _working = false;
        if (decision != Decision.accepted) {
          emit((request: request, busy: false, error: decision));
        } else if (request?.action == Action.setPin && request?.group != null) {
          emit((
            request: (action: Action.protect, group: request!.group),
            busy: false,
            error: null,
          ));
        } else {
          emit(_idle);
        }
    }
  }

  Future<void> _check() async {
    bool? configured;
    try {
      configured = await policy.configured();
    } catch (_) {
      // An unavailable verifier must never lead to the setup path.
    }
    if (!_closed) add(_Available(configured));
  }

  Future<void> _submit(String current, String next, String confirmation) async {
    final request = state.request;
    if (_closed || _working || state.busy || request == null) return;
    _working = true;
    add(_Started());
    final decision = await policy.submit(
      request,
      current: current,
      next: next,
      confirmation: confirmation,
    );
    if (!_closed) add(_Finished(decision));
  }

  @override
  Future<void> close() {
    _closed = true;
    return super.close();
  }
}

Future<void> _forgot(BuildContext context, void Function() reset) async {
  final confirmed = await GcConfirmation.ask(
    context,
    title: 'Erase all Guidecast data?',
    message: 'This permanently deletes your login, subtitle session, PIN, group restrictions, favourites, settings, viewing history, cached artwork, listings and TV guides on this device. You will need to sign in again.',
    cancel: 'Cancel',
    confirm: 'Erase all data',
  );
  if (confirmed && context.mounted) reset();
}

class ProtectionSettings extends StatelessWidget {
  const ProtectionSettings({
    super.key,
    required this.bloc,
    required this.reset,
    required this.relock,
  });
  final ProtectionBloc bloc;
  final void Function() reset, relock;
  @override
  Widget build(BuildContext context) => GcPanel(
    title: 'Group protection',
    child: GcForm(
      children: [
        GcButton(
          label: 'Set or change PIN',
          onPressed: () => bloc.ask(Action.changePin),
        ),
        GcButton(
          label: 'Lock all groups',
          kind: GcButtonKind.secondary,
          onPressed: relock,
        ),
        GcButton(
          label: 'Forgot PIN',
          kind: GcButtonKind.secondary,
          onPressed: () => _forgot(context, reset),
        ),
      ],
    ),
  );
}

class ProtectionGate extends StatelessWidget {
  const ProtectionGate({
    super.key,
    required this.bloc,
    required this.builder,
    required this.reset,
  });
  final ProtectionBloc bloc;
  final void Function() reset;
  final Widget Function(Widget? challenge) builder;
  @override
  Widget build(BuildContext context) => BlocBuilder<ProtectionBloc, _State>(
    bloc: bloc,
    builder: (_, state) {
      final request = state.request;
      if (request == null) return builder(null);
      if (state.busy)
        return builder(
          const GcPage(
            title: 'Group protection',
            body: GcStatus(
              kind: GcStatusKind.loading,
              message: 'Checking secure storage…',
            ),
          ),
        );
      return builder(
        _Form(
          key: ValueKey(state),
          request: request,
          error: state.error,
          bloc: bloc,
          reset: reset,
        ),
      );
    },
  );
}

class _Form extends StatefulWidget {
  const _Form({
    super.key,
    required this.request,
    required this.error,
    required this.bloc,
    required this.reset,
  });
  final Challenge request;
  final Decision? error;
  final ProtectionBloc bloc;
  final void Function() reset;
  @override
  State<_Form> createState() => _FormState();
}

class _FormState extends State<_Form> {
  String _current = '', _next = '', _confirmation = '';
  // Rotate the field subtree even if the progress frame is coalesced.
  Object _fields = Object();
  void _clear() {
    _current = _next = _confirmation = '';
  }

  void _submit() {
    widget.bloc._submit(_current, _next, _confirmation);
    _clear();
    setState(() => _fields = Object());
  }

  void _cancel() => widget.bloc.add(_Clear());
  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final action = widget.request.action;
    final label = switch (action) {
      Action.setPin => 'Set PIN',
      Action.changePin => 'Change PIN',
      Action.unlock => 'Unlock group',
      Action.protect => 'Protect group',
      Action.remove => 'Remove protection',
    };
    final error = switch (widget.error) {
      Decision.incorrect => 'Incorrect PIN. Try again.',
      Decision.throttled => 'Too many attempts. Wait before trying again.',
      Decision.invalid => 'Enter exactly four digits in each field.',
      Decision.mismatch => 'The new PINs do not match.',
      Decision.unavailable => 'Cannot access protection. Check secure storage.',
      Decision.cancelled => 'Access changed. Enter your PIN again.',
      _ => null,
    };
    return GcBack(
      onBack: _cancel,
      child: GcPage(
        title: label,
        description: action == Action.setPin
            ? 'Choose four digits for all protected groups.'
            : 'Enter your four-digit PIN to continue.',
        body: GcForm(
          key: ValueKey(_fields),
          children: [
            if (error != null)
              GcStatus(kind: GcStatusKind.error, message: error),
            if (action != Action.setPin)
              GcPasswordField(
                label: 'Current PIN',
                autofocus: true,
                onChanged: (value) => _current = value,
              ),
            if (action == Action.changePin || action == Action.setPin) ...[
              GcPasswordField(
                label: 'New PIN',
                autofocus: action == Action.setPin,
                onChanged: (value) => _next = value,
              ),
              GcPasswordField(
                label: 'Confirm new PIN',
                onChanged: (value) => _confirmation = value,
              ),
            ],
            GcButton(label: label, onPressed: _submit),
            GcButton(
              label: 'Cancel',
              kind: GcButtonKind.secondary,
              onPressed: _cancel,
            ),
            if (action != Action.setPin)
              GcButton(
                label: 'Forgot PIN',
                kind: GcButtonKind.secondary,
                onPressed: () => _forgot(context, widget.reset),
              ),
          ],
        ),
      ),
    );
  }
}
