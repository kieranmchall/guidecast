part of 'guide_presentation.dart';

sealed class _Intent {}

final class _Refresh extends _Intent {}

final class _Move extends _Intent {
  _Move(this.direction);
  final GuideDirection direction;
}

final class _Point extends _Intent {
  _Point(this.epoch, this.id, this.at);
  final Object epoch;
  final String id;
  final DateTime at;
}

final class _Activate extends _Intent {
  _Activate(this.epoch, {required this.watch});
  final Object epoch;
  final bool watch;
}

final class _Badge extends _Intent {
  _Badge(this.id, this.bytes, this.epoch);
  final String id;
  final Uint8List? bytes;
  final Object epoch;
}

typedef _GridState = ({
  ScheduleView? view,
  Map<String, Uint8List?> logos,
  bool failed,
});

final class _ScheduleBloc extends Bloc<_Intent, _GridState> {
  _ScheduleBloc(this._window, this._activate)
    : super((view: null, logos: const {}, failed: false)) {
    on<_Intent>(
      _handle,
      transformer: (events, mapper) => events.asyncExpand(mapper),
    );
    _groups = _window.groupChanges.listen((_) => _reload());
    _updates = _window.source.changes.listen((_) => _reload());
    _tick = Timer.periodic(RefreshGuide.clockStep, (_) => _send(_Refresh()));
    add(_Refresh());
  }
  final WatchGuideWindow _window;
  final void Function(ScheduleView, bool) _activate;
  late final StreamSubscription<void> _groups, _updates;
  late final Timer _tick;
  bool _closed = false;
  Object _epoch = Object();
  final _pending = <String>{};
  void _send(_Intent event) {
    if (!_closed) add(event);
  }

  void _reload() {
    _epoch = Object();
    _pending.clear();
    _send(_Refresh());
  }

  Future<void> _logo(String id, Object epoch) async {
    Uint8List? logo;
    try {
      logo = await _window.source.logo(id);
    } catch (_) {}
    _send(_Badge(id, logo, epoch));
  }

  void _handle(_Intent event, Emitter<_GridState> emit) {
    if (_closed) return;
    // Ignore old rendered actions even after a new row has taken the
    // same slot. Movement queued on this generation is still honoured.
    if (event is _Activate && event.epoch != _epoch ||
        event is _Point && event.epoch != _epoch)
      return;
    final previous = state.view;
    if (event is _Badge) {
      if (event.epoch != _epoch) return;
      _pending.remove(event.id);
      if (previous == null ||
          !previous.channels.any((row) => row.id == event.id))
        return;
      emit((
        view: previous,
        logos: Map.unmodifiable({...state.logos, event.id: event.bytes}),
        failed: false,
      ));
      return;
    }
    try {
      final view = switch (event) {
        _Move(:final direction) when previous != null => _window.move(
          previous,
          direction,
        ),
        _Point(:final id, :final at) => _window.point(id, at),
        _ => _window.read(),
      };
      final logos = <String, Uint8List?>{};
      for (final channel in view.channels) {
        final id = channel.id;
        if (event is! _Refresh && state.logos.containsKey(id)) {
          logos[id] = state.logos[id];
        } else if (_pending.add(id)) {
          unawaited(_logo(id, _epoch));
        }
      }
      emit((view: view, logos: Map.unmodifiable(logos), failed: false));
      // Handle activation after queued movement. A refresh that replaced
      // the channel or show must never activate a different item.
      if (event is _Activate &&
          previous != null &&
          previous.channel == view.channel &&
          previous.anchor == view.anchor &&
          previous.selected?.from == view.selected?.from &&
          previous.selected?.until == view.selected?.until &&
          previous.selected?.show?.title == view.selected?.show?.title) {
        // A clock boundary must never turn a displayed details-only action
        // into playback. Also account for movement queued before activation.
        _activate(view, event.watch && previous.live && view.live);
      }
    } on GuideFailure {
      emit((view: null, logos: const {}, failed: true));
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    _tick.cancel();
    _window.source.cancelLogos();
    await Future.wait([_updates.cancel(), _groups.cancel()]);
    await super.close();
  }
}

/// Share a single Back handler with the host's route. Nested pop handlers
/// would both fire on Android and dismiss two layers at once.
final class ScheduleNavigation {
  bool Function()? _back;
  bool back() => _back?.call() ?? false;
}

/// The host owns the tune action. Neither the schedule reducer nor a focus
/// change can dispatch media. The host supplies catalogue and refresh status.
class ScheduleBrowser extends StatefulWidget {
  const ScheduleBrowser({
    super.key,
    required this.window,
    required this.navigation,
    required this.status,
    required this.onTune,
    required this.allowed,
  });
  final WatchGuideWindow window;
  final bool Function(String id) allowed;
  final ScheduleNavigation navigation;
  final Widget status;
  final void Function(String id, String label) onTune;
  @override
  State<ScheduleBrowser> createState() => _BrowserState();
}

class _BrowserState extends State<ScheduleBrowser> {
  final _grid = FocusNode();
  late final _ScheduleBloc _bloc;
  final _today = FocusNode(), _closeDetails = FocusNode();

  String? _detailChannel;
  void _dismiss() {
    setState(() => _detailChannel = null);
    GcFocus.afterLayout(_grid);
  }

  bool _back() {
    if (_detailChannel != null) {
      _dismiss();
      return true;
    }
    if (!_grid.hasFocus || _today.context == null) return false;
    _today.requestFocus();
    return true;
  }

  @override
  void initState() {
    super.initState();
    widget.window.returnToNow();
    widget.navigation._back = _back;
    _bloc = _ScheduleBloc(widget.window, _activate);
  }

  @override
  void dispose() {
    widget.navigation._back = null;
    _bloc.close();
    _grid.dispose();
    _today.dispose();
    _closeDetails.dispose();
    super.dispose();
  }

  String _detail(ScheduleView view) {
    final show = view.selected?.show;
    final label = view.current?.label ?? '';
    return show == null
        ? '$label · No listings · ${view.date}'
        : '$label · ${show.title} · ${show.datedTime}';
  }

  void _activate(ScheduleView view, bool watch) {
    final row = view.current;
    if (row == null || !widget.allowed(row.id)) return;
    if (watch) {
      widget.onTune(row.id, row.label);
    } else {
      // Keep details inside the live projection. A modal carrying a snapshot
      // could outlive a relock or a provider refresh.
      setState(() => _detailChannel = row.id);
      GcFocus.afterLayout(_closeDetails);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bloc = _bloc;
    return BlocConsumer<_ScheduleBloc, _GridState>(
      bloc: bloc,
      listener: (_, state) {
        if (_detailChannel != state.view?.channel) _detailChannel = null;
      },
      builder: (_, state) {
        final view = state.view;
        void move(GuideDirection direction) {
          bloc.add(_Move(direction));
          GcFocus.afterLayout(_grid);
        }

        final current = view?.current;
        if (view != null &&
            view.channels.any((row) => !widget.allowed(row.id))) {
          return const GcStatus(message: 'Updating visible channels…');
        }
        if (current == null) {
          return GcSectionsList(
            children: [
              if (state.failed)
                const GcStatus(
                  message: 'Guide unavailable. Check local storage.',
                ),
              widget.status,
            ],
          );
        }
        final data = view!;
        final epoch = bloc._epoch;
        void activate() => bloc._send(_Activate(epoch, watch: data.live));
        if (_detailChannel == current.id)
          return GcPanel(
            title: 'Programme details',
            child: GcForm(
              children: [
                GcStatus(message: _detail(data)),
                GcButton(
                  label: 'Close',
                  focusNode: _closeDetails,
                  autofocus: true,
                  onPressed: _dismiss,
                ),
              ],
            ),
          );
        final previous = data.above || current.id != data.channels.first.id;
        final next = data.below || current.id != data.channels.last.id;
        final description = _detail(data);
        return GcSectionsList(
          children: [
            GcTimeline(
              focusNode: _grid,
              start: data.from,
              end: data.until,
              now: data.now,
              description: description,
              up: previous ? () => move(GuideDirection.up) : null,
              down: next ? () => move(GuideDirection.down) : null,
              earlier: () => move(GuideDirection.earlier),
              later: () => move(GuideDirection.later),
              activate: activate,
              rows: [
                for (final row in data.channels)
                  GcTimeRow(
                    label: row.label,
                    logo: state.logos[row.id],
                    cells: [
                      for (final slot in row.slots)
                        GcTimeCell(
                          key: ValueKey((
                            epoch,
                            row.id,
                            slot.from,
                            slot.until,
                            row.id == data.channel &&
                                slot.contains(data.anchor),
                            slot.contains(data.now),
                          )),
                          from: slot.from,
                          until: slot.until,
                          title: slot.show?.title ?? 'No listings',
                          selected:
                              row.id == data.channel &&
                              slot.contains(data.anchor),
                          unscheduled: slot.show == null,
                          choose: () => bloc._send(
                            _Point(
                              epoch,
                              row.id,
                              slot.contains(data.now) ? data.now : slot.from,
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
            GcGuideActions(
              children: [
                GcButton(
                  key: const ValueKey('earlier'),
                  label: 'Earlier',
                  kind: GcButtonKind.secondary,
                  onPressed: () => move(GuideDirection.earlier),
                ),
                GcButton(
                  key: const ValueKey('now'),
                  label: 'Today / Now',
                  focusNode: _today,
                  onPressed: () => move(GuideDirection.now),
                ),
                GcButton(
                  key: const ValueKey('later'),
                  label: 'Later',
                  kind: GcButtonKind.secondary,
                  onPressed: () => move(GuideDirection.later),
                ),
                GcButton(
                  key: ValueKey((
                    epoch,
                    data.channel,
                    data.selected?.from,
                    data.selected?.until,
                    data.live,
                  )),
                  label: data.live ? 'Watch channel' : 'Programme details',
                  onPressed: activate,
                ),
              ],
            ),
            widget.status,
          ],
        );
      },
    );
  }
}
