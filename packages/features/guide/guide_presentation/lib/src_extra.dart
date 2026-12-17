part of 'guide_presentation.dart';

sealed class ExtraIntent {}

final class ChangeExtra extends ExtraIntent {
  ChangeExtra(this.action, {String? input}) : _input = input;
  final ExtraAction action;
  String? _input;
  String? _take() {
    final value = _input;
    _input = null;
    return value;
  }

  @override
  String toString() => 'ChangeExtra($action)';
}

final class _Finished extends ExtraIntent {
  _Finished(this.action, this.saved, this.failure);
  final DateTime? saved;
  final ExtraAction action;
  final GuideFailure? failure;
}

typedef ExtraState = ({
  DateTime? saved,
  bool busy,
  ExtraAction? completed,
  GuideFailure? error,
});

ExtraState _initial(ManageExtraGuide guide) {
  try {
    return (saved: guide.saved, busy: false, completed: null, error: null);
  } on GuideFailure catch (error) {
    return (saved: null, busy: false, completed: null, error: error);
  }
}

final class ExtraGuideBloc extends Bloc<ExtraIntent, ExtraState> {
  ExtraGuideBloc(this._guide, this._changed) : super(_initial(_guide)) {
    on<ExtraIntent>(
      _handle,
      transformer: (events, mapper) => events.asyncExpand(mapper),
    );
  }
  final ManageExtraGuide _guide;
  final void Function() _changed;
  bool _closed = false;
  Future<void>? _pending;
  Future<void>? get pending => _pending;
  void _handle(ExtraIntent event, Emitter<ExtraState> emit) {
    if (_closed) return;
    switch (event) {
      case ChangeExtra():
        if (state.busy) return;
        emit((saved: state.saved, busy: true, completed: null, error: null));
        _pending = _run(event);
      case _Finished():
        emit((
          saved: event.saved,
          busy: false,
          completed: event.failure == null ? event.action : null,
          error: event.failure,
        ));
        if (event.failure == null) _changed();
    }
  }

  Future<void> _run(ChangeExtra event) async {
    try {
      await _guide.run(event.action, input: event._take());
      if (!_closed) add(_Finished(event.action, _guide.saved, null));
    } on GuideFailure catch (error) {
      if (!_closed) add(_Finished(event.action, state.saved, error));
    }
  }

  @override
  Future<void> close() {
    _closed = true;
    _guide.dispose();
    return super.close();
  }
}

class ExtraGuideSettings extends StatefulWidget {
  const ExtraGuideSettings({super.key, required this.bloc});
  final ExtraGuideBloc bloc;
  @override
  State<ExtraGuideSettings> createState() => _SettingsState();
}

class _SettingsState extends State<ExtraGuideSettings> {
  FocusNode _input = FocusNode();
  String? _candidate;
  @override
  void dispose() {
    _candidate = null;
    _input.dispose();
    super.dispose();
  }

  Future<void> _remove() async {
    final yes = await GcConfirmation.ask(
      context,
      title: 'Remove extra guide?',
      message: 'Delete its saved address and listings. Provider matches stay available.',
      cancel: 'Cancel',
      confirm: 'Remove guide',
    );
    if (mounted && yes) widget.bloc.add(ChangeExtra(ExtraAction.remove));
  }

  String _message(ExtraState state) {
    if (state.busy) return 'Updating extra guide…';
    if (state.error != null)
      return switch (state.error) {
        GuideFailure.invalid => 'Check the HTTPS address and XMLTV format.',
        GuideFailure.storage =>
          'Check local storage and secure account access.',
        GuideFailure.denied => 'The extra guide refused access.',
        _ => 'Could not update the extra guide. Try again later.',
      };
    if (state.completed == ExtraAction.remove)
      return 'Extra guide removed. Using provider matches only.';
    final saved = state.saved;
    if (saved == null)
      return 'Add an HTTPS XMLTV feed for channels missing from the provider guide.';
    return 'Extra guide updated ${saved.toLocal().toIso8601String().split('.').first}. Provider matches take priority.';
  }

  @override
  Widget build(BuildContext context) =>
      BlocConsumer<ExtraGuideBloc, ExtraState>(
        bloc: widget.bloc,
        listener: (_, state) {
          // A fast failure can skip the loading frame. Replace the editable
          // field even when Flutter coalesces both state changes.
          if (_candidate != null) {
            _input.dispose();
            _input = FocusNode();
          }
          _candidate = null;
          if (!state.busy) GcFocus.afterLayout(_input);
        },
        builder: (_, state) => GcPanel(
          title: 'Extra TV guide',
          child: GcForm(
            children: [
              GcStatus(
                message: _message(state),
                kind: state.busy
                    ? GcStatusKind.loading
                    : state.error != null
                    ? GcStatusKind.error
                    : GcStatusKind.info,
              ),
              if (!state.busy) ...[
                GcPasswordField(
                  key: ValueKey(_input),
                  label: 'Private XMLTV address',
                  focusNode: _input,
                  onChanged: (value) => _candidate = value,
                ),
                GcButton(
                  label: state.saved == null ? 'Add guide' : 'Replace guide',
                  onPressed: () => widget.bloc.add(
                    ChangeExtra(ExtraAction.save, input: _candidate),
                  ),
                ),
                if (state.saved != null) ...[
                  GcButton(
                    label: 'Refresh extra guide',
                    kind: GcButtonKind.secondary,
                    onPressed: () =>
                        widget.bloc.add(ChangeExtra(ExtraAction.refresh)),
                  ),
                  GcButton(
                    label: 'Remove extra guide',
                    kind: GcButtonKind.secondary,
                    onPressed: _remove,
                  ),
                ],
              ],
            ],
          ),
        ),
      );
}
