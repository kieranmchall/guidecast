part of 'guide_presentation.dart';

sealed class _Intent {}

final class _Refresh extends _Intent {}

final class _Move extends _Intent {
  _Move(this.direction);
  final GuideDirection direction;
}

final class _Point extends _Intent {
  _Point(this.id, this.at);
  final String id;
  final DateTime at;
}

final class _Activate extends _Intent {
  _Activate({required this.watch});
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
/// change can dispatch media. The list and timeline share a single group.
class ScheduleBrowser extends StatefulWidget {
  const ScheduleBrowser({
    super.key,
    required this.window,
    required this.navigation,
    required this.list,
    required this.onTune,
    required this.allowed,
  });
  final WatchGuideWindow window;
  final bool Function(String id) allowed;
  final ScheduleNavigation navigation;
  final Widget list;
  final void Function(String id, String label) onTune;
  @override
  State<ScheduleBrowser> createState() => _BrowserState();
}

class _BrowserState extends State<ScheduleBrowser> {
  final _open = FocusNode(), _grid = FocusNode(), _exit = FocusNode();
  _ScheduleBloc? _bloc;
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
    if (_bloc == null) return false;
    if (_grid.hasFocus && _today.context != null) {
      _today.requestFocus();
    } else {
      _close();
    }
    return true;
  }

  void _show() {
    widget.window.returnToNow();
    widget.navigation._back = _back;
    setState(() => _bloc = _ScheduleBloc(widget.window, _activate));
    GcFocus.afterLayout(_grid);
  }

  void _close() {
    _detailChannel = null;
    widget.navigation._back = null;
    _bloc?.close();
    setState(() => _bloc = null);
    GcFocus.afterLayout(_open);
  }

  @override
  void dispose() {
    widget.navigation._back = null;
    _bloc?.close();
    _open.dispose();
    _grid.dispose();
    _exit.dispose();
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
    if (bloc == null)
      return GcSectionsList(
        children: [
          widget.list,
          GcButton(label: 'Open TV guide', focusNode: _open, onPressed: _show),
        ],
      );
    return BlocBuilder<_ScheduleBloc, _GridState>(
      bloc: bloc,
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
          if (state.failed || view != null) GcFocus.afterLayout(_exit);
          return GcForm(
            children: [
              GcStatus(
                message: state.failed
                    ? 'Guide unavailable. Return to the channel list.'
                    : 'No visible channels in this group.',
              ),
              GcButton(
                label: 'Channel list',
                onPressed: _close,
                focusNode: _exit,
              ),
            ],
          );
        }
        final data = view!;
        if (_detailChannel != null)
          return GcPanel(
            title: 'Programme details',
            child: GcForm(
              children: [
                GcStatus(
                  message: current.id == _detailChannel
                      ? _detail(data)
                      : 'This programme is no longer available.',
                ),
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
              activate: () => bloc.add(_Activate(watch: data.live)),
              rows: [
                for (final row in data.channels)
                  GcTimeRow(
                    label: row.label,
                    logo: state.logos[row.id],
                    cells: [
                      for (final slot in row.slots)
                        GcTimeCell(
                          from: slot.from,
                          until: slot.until,
                          title: slot.show?.title ?? 'No listings',
                          selected:
                              row.id == data.channel &&
                              slot.contains(data.anchor),
                          unscheduled: slot.show == null,
                          choose: () => bloc.add(
                            _Point(
                              row.id,
                              slot.contains(data.now) ? data.now : slot.from,
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
            GcShelf(
              title: 'Guide controls · Back to reach Today / Now',
              fallback: _grid,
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
                  key: const ValueKey('up'),
                  label: 'Previous channel',
                  kind: GcButtonKind.secondary,
                  onPressed: previous ? () => move(GuideDirection.up) : null,
                ),
                GcButton(
                  key: const ValueKey('activate'),
                  label: data.live ? 'Watch channel' : 'Programme details',
                  onPressed: () => bloc.add(_Activate(watch: data.live)),
                ),
                GcButton(
                  key: const ValueKey('down'),
                  label: 'Next channel',
                  kind: GcButtonKind.secondary,
                  onPressed: next ? () => move(GuideDirection.down) : null,
                ),
              ],
            ),
            GcButton(
              label: 'Channel list',
              focusNode: _exit,
              onPressed: _close,
            ),
          ],
        );
      },
    );
  }
}
