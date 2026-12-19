part of 'guide_presentation.dart';

sealed class _Intent {}

final class _Refresh extends _Intent {}

final class _StepBack extends _Intent {}

enum _ScheduleEffect { focusGroup }

final class _Move extends _Intent {
  _Move(this.direction);
  final GuideDirection direction;
}

final class _Point extends _Intent {
  _Point(this.epoch, this.id, this.at, this.liveSlot);
  final Object epoch;
  final String id;
  final DateTime at;
  final GuideSlot? liveSlot;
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
  GuideFailure? failure,
});

final class _ScheduleBloc extends Bloc<_Intent, _GridState> {
  _ScheduleBloc(this._window, this._activate)
    : super((view: null, logos: const {}, failure: null)) {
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
  final _effects = StreamController<_ScheduleEffect>.broadcast();
  Stream<_ScheduleEffect> get effects => _effects.stream;
  final void Function(ScheduleView, bool) _activate;
  late final StreamSubscription<void> _groups, _updates;
  late final Timer _tick;
  bool _closed = false;
  Object _epoch = Object();
  final _pending = <String, Object>{};
  final _missingLogos = <String>{};
  void _send(_Intent event) {
    if (!_closed) add(event);
  }

  void _reload() {
    _epoch = Object();
    _pending.clear();
    _missingLogos.clear();
    _send(_Refresh());
  }

  Future<void> _logo(String id, Object epoch) async {
    Uint8List? logo;
    try {
      logo = await _window.source.logo(id);
    } catch (_) {}
    _send(_Badge(id, logo, epoch));
  }

  ScheduleView _stepBack(ScheduleView previous) {
    final next = _window.stepBack(previous);
    if (next != null) return next;
    // The clock may have crossed a boundary since the last minute tick.
    // Restore the same selection with a current live marker.
    final current = _window.read();
    _effects.add(_ScheduleEffect.focusGroup);
    return current;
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
      if (event.epoch != _pending[event.id]) return;
      _pending.remove(event.id);
      if (previous == null ||
          !previous.channels.any((row) => row.id == event.id))
        return;
      // A row starts with a fallback. An absent logo needs no new
      // projection or access checks for every other visible channel.
      if (event.bytes == null) {
        _missingLogos.add(event.id);
        return;
      }
      emit((
        view: previous,
        logos: Map.unmodifiable({...state.logos, event.id: event.bytes}),
        failure: state.failure,
      ));
      return;
    }
    try {
      final view = switch (event) {
        _StepBack() when previous != null => _stepBack(previous),
        _Move(:final direction) when previous != null => _window.move(
          previous,
          direction,
        ),
        _Point(:final id, :final at) => _window.point(id, at),
        _ => _window.read(),
      };
      final visible = view.channels.map((channel) => channel.id).toSet();
      _pending.removeWhere((id, _) => !visible.contains(id));
      if (event is _Refresh) _missingLogos.clear();
      _missingLogos.removeWhere((id) => !visible.contains(id));
      final logos = <String, Uint8List?>{};
      for (final channel in view.channels) {
        final id = channel.id;
        if (event is! _Refresh && state.logos.containsKey(id)) {
          logos[id] = state.logos[id];
        } else if (!_pending.containsKey(id) && !_missingLogos.contains(id)) {
          // Returning to a recently evicted channel must not accept its
          // original, cancelled image request.
          final request = _pending[id] = Object();
          unawaited(_logo(id, request));
        }
      }
      emit((
        view: view,
        logos: Map.unmodifiable(logos),
        failure: _window.source.readFailure,
      ));
      // Clicking an unfocused current cell is already a tune request.
      // Revalidate the displayed interval after reading the new selection.
      if (event case _Point(:final id, liveSlot: final slot?)) {
        if (view.channel == id &&
            view.live &&
            view.selected?.from == slot.from &&
            view.selected?.until == slot.until &&
            view.selected?.show?.title == slot.show?.title) {
          _activate(view, true);
        }
      }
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
    } on GuideFailure catch (error) {
      emit((view: null, logos: const {}, failure: _readFailure(error)));
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    _tick.cancel();
    _window.source.cancelLogos();
    await Future.wait([_updates.cancel(), _groups.cancel(), _effects.close()]);
    await super.close();
  }
}

/// Share a single Back handler with the host's route. Nested pop handlers
/// would both fire on Android and dismiss two layers at once.
final class ScheduleNavigation {
  bool Function()? _back;
  void Function(String, String, int, DateTime)? _reveal;

  bool get mounted => _reveal != null;

  /// Move an existing guide, without consuming the Home autoplay shortcut.
  bool reveal(String group, String channel, int index, DateTime now) {
    final move = _reveal;
    if (move == null) return false;
    move(group, channel, index, now);
    return true;
  }

  ({String id, String title, int index, DateTime at, bool previewOnly})?
  _shortcut;

  /// Consumed by the next guide mount, never by a later refresh.
  void openChannel(
    String id,
    String title,
    int index,
    DateTime at, {
    bool previewOnly = false,
  }) {
    final request = _shortcut = (
      id: id,
      title: title,
      index: index,
      at: at,
      previewOnly: previewOnly,
    );
    // Another navigation or a PIN challenge may replace this destination
    // before the guide mounts. Never play on a subsequent ordinary visit.
    GcFrame.afterLayout(() {
      if (_shortcut == request) _shortcut = null;
    });
  }

  bool back() => _back?.call() ?? false;
}

/// The host owns the tune action. Neither the schedule reducer nor a focus
/// change can dispatch media. The host supplies catalogue and refresh status.
class ScheduleBrowser extends StatefulWidget {
  const ScheduleBrowser({
    super.key,
    required this.window,
    this.initialSlot,
    this.exitToLibrary,
    this.playFullScreen,
    this.preview,
    this.openPreview,
    this.corrections,
    required this.navigation,
    this.notice,
    required this.onTune,
    required this.allowed,
    this.favourite,
    this.channelGroup,
  });
  final WatchGuideWindow window;
  final void Function()? exitToLibrary;
  final void Function(String, String)? playFullScreen;
  final ({String id, DateTime at})? initialSlot;
  final GcVideoSurface? preview;
  final ({String channelId, Object generation, void Function() open})?
  openPreview;
  final CorrectSchedule? corrections;
  final bool Function(String id) allowed;
  final Widget Function(String id, String title, {required bool compact})?
  favourite;
  final ({String label, bool returning, void Function() open})? Function(
    BuildContext,
    String,
    bool Function(),
  )?
  channelGroup;
  final ScheduleNavigation navigation;
  final GuideNotice? notice;
  final void Function(String id, String label) onTune;
  @override
  State<ScheduleBrowser> createState() => _BrowserState();
}

class _BrowserState extends State<ScheduleBrowser> {
  final _grid = FocusNode();
  bool _available = false;
  ({String id, String title, bool previewOnly})? _shortcut;
  late final _ScheduleBloc _bloc;
  late final StreamSubscription<_ScheduleEffect> _effects;
  final _closeDetails = FocusNode();

  String? _detailChannel;
  String? _editing;
  void _closeEditor() {
    setState(() => _editing = null);
    GcFocus.afterLayout(_grid);
  }

  void _dismiss() {
    setState(() => _detailChannel = null);
    GcFocus.afterLayout(_grid);
  }

  bool _back() {
    if (_editing != null) {
      _closeEditor();
      return true;
    }
    if (_detailChannel != null) {
      _dismiss();
      return true;
    }
    if (!_grid.hasPrimaryFocus || widget.exitToLibrary != null) return false;
    final pane = context.findAncestorWidgetOfExactType<GcGroupsPane>();
    if (pane == null || pane.failure != null) {
      final view = _bloc.state.view;
      if (view == null || !widget.window.canStepBack(view)) return false;
    }
    _bloc._send(_StepBack());
    return true;
  }

  void _reveal(String group, String channel, int index, DateTime now) {
    setState(() {
      _detailChannel = null;
      _editing = null;
      _shortcut = null;
    });
    widget.window.revealInGroup(group, channel, index, now);
    GcFrame.afterLayout(() {
      if (!mounted) return;
      GcGroupsPane.revealSelected(context);
      if (_grid.canRequestFocus) _grid.requestFocus();
    });
  }

  void _onEffect(_ScheduleEffect effect) {
    if (!mounted || !_grid.hasPrimaryFocus) return;
    switch (effect) {
      case _ScheduleEffect.focusGroup:
        GcGroupsPane.focusSelected(context);
    }
  }

  @override
  void initState() {
    super.initState();
    final slot = widget.initialSlot;
    final shortcut = widget.navigation._shortcut;
    widget.navigation._shortcut = null;
    if (shortcut != null) {
      _shortcut = (
        id: shortcut.id,
        title: shortcut.title,
        previewOnly: shortcut.previewOnly,
      );
      widget.window.startAt(shortcut.id, shortcut.at, index: shortcut.index);
    } else if (slot == null) {
      widget.window.returnToNow();
    } else {
      widget.window.startAt(slot.id, slot.at);
    }
    widget.navigation._back = _back;
    widget.navigation._reveal = _reveal;
    _bloc = _ScheduleBloc(widget.window, _activate);
    _effects = _bloc.effects.listen(_onEffect);
  }

  @override
  void didUpdateWidget(ScheduleBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.openPreview == null &&
        widget.openPreview != null &&
        _bloc.state.view?.channels.isEmpty == true) {
      GcFocus.afterLayout(_grid);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final count = GcGuideViewport.capacityOf(context);
    if (count != widget.window.visibleRows) {
      final view = _bloc.state.view;
      widget.window.resize(count, view);
      if (view != null) _bloc._reload();
    }
  }

  @override
  void dispose() {
    widget.navigation._back = null;
    widget.navigation._reveal = null;
    _effects.cancel();
    _bloc.close();
    _grid.dispose();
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
    if (_editing != null ||
        _detailChannel != null ||
        row == null ||
        !widget.allowed(row.id))
      return;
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
        if (widget.exitToLibrary != null) {
          final view = state.view;
          final row = view?.current;
          final visible = row != null && widget.allowed(row.id);
          // Restore keyboard Back when the unavailable-state button leaves.
          if (visible && !_available) GcFocus.afterLayout(_grid);
          _available = visible;
        }
        if (_shortcut case final target?) {
          _shortcut = null;
          final row = state.view?.current;
          if (row != null &&
              row.id == target.id &&
              row.label == target.title &&
              widget.allowed(row.id)) {
            GcFocus.afterLayout(_grid);
            if (target.previewOnly) {
              GcFrame.afterLayout(() {
                if (mounted) GcGroupsPane.revealSelected(context);
              });
            } else {
              widget.playFullScreen?.call(row.id, row.label);
            }
          }
        }
        if (_editing != state.view?.channel) _editing = null;
        if (_detailChannel != state.view?.channel) _detailChannel = null;
      },
      builder: (_, state) {
        final view = state.view;
        void move(GuideDirection direction) {
          bloc.add(_Move(direction));
        }

        final current = view?.current;
        final exit = widget.exitToLibrary;
        if (exit != null &&
            view != null &&
            (current == null || !widget.allowed(current.id))) {
          return GcForm(
            children: [
              const GcStatus(message: 'This listing is no longer available.'),
              GcButton(
                label: 'Back to Search',
                autofocus: true,
                onPressed: exit,
              ),
            ],
          );
        }
        if (view != null &&
            view.channels.any((row) => !widget.allowed(row.id))) {
          return const GcStatus(message: 'Updating visible channels…');
        }
        var notice =
            widget.notice ??
            (state.failure == null
                ? null
                : (
                    text: _explain(_readFailure(state.failure!)),
                    retry: () => bloc._send(_Refresh()),
                  ));
        if (current == null) {
          // The final favourite may disappear behind the theatre. Keep
          // the real preview, Back shortcut and focus target without
          // projecting a removed listing or offering a new tune.
          final action = widget.openPreview;
          if (view != null &&
              view.channels.isEmpty &&
              action != null &&
              widget.preview != null &&
              widget.allowed(action.channelId)) {
            const label = 'Expand live preview';
            return GcTimeline(
              focusNode: _grid,
              start: view.from,
              end: view.until,
              now: view.now,
              description: 'No channels in this group.',
              notice: notice?.text,
              retryGuide: notice?.retry,
              preview: widget.preview,
              openPreview: (
                key: ValueKey(action.generation),
                open: action.open,
              ),
              shortBack: () => GcGroupsPane.focusSelected(context),
              earlier: () {},
              later: () {},
              up: null,
              down: null,
              activate: action.open,
              rows: [
                GcTimeRow(
                  label: 'Now playing',
                  playing: true,
                  cells: [
                    GcTimeCell(
                      key: ValueKey(action.generation),
                      from: view.from,
                      until: view.until,
                      title: label,
                      selected: true,
                      unscheduled: true,
                      choose: action.open,
                    ),
                  ],
                ),
              ],
            );
          }
          return GcSectionsList(
            children: [
              if (notice != null) GcStatus(message: notice.text),
              if (notice?.retry case final retry?)
                GcButton(label: 'Retry guide', onPressed: retry),
            ],
          );
        }
        final data = view!;
        final epoch = bloc._epoch;
        final corrections = widget.corrections;
        if (corrections != null && _editing == current.id) {
          return _CorrectionEditor(
            key: ValueKey(current.id),
            channel: current,
            at: data.anchor,
            actions: corrections,
            close: _closeEditor,
          );
        }
        void activate() => bloc._send(_Activate(epoch, watch: data.live));
        final group = widget.channelGroup?.call(
          context,
          current.id,
          () =>
              mounted &&
              bloc.state.view?.channel == current.id &&
              widget.allowed(current.id),
        );
        final details = _detailChannel != current.id
            ? null
            : GcPanel(
                title: _detail(data),
                child: GcForm(
                  children: [
                    if (data.selected?.show?.description case final text?)
                      GcStatus(message: text),
                    if (group != null)
                      GcButton(
                        key: ValueKey((current.id, group.label)),
                        label: group.label,
                        kind: GcButtonKind.secondary,
                        onPressed: group.open,
                      ),
                    if (corrections != null)
                      GcButton(
                        key: ValueKey(('correct', current.id)),
                        label: 'Correct guide',
                        kind: GcButtonKind.secondary,
                        onPressed: () {
                          if (widget.allowed(current.id)) {
                            setState(() {
                              _detailChannel = null;
                              _editing = current.id;
                            });
                          }
                        },
                      ),
                    if (widget.favourite case final save?)
                      save(current.id, current.label, compact: false),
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
        var description = _detail(data);
        try {
          if (corrections?.read(current.id).missing == true)
            description =
                '${current.label} · Mapped station missing. Choose Correct guide.';
        } catch (error) {
          // A missing access grant invalidates this projection. A failure to
          // read an optional mapping must leave authorised channels tunable.
          if (error == GuideFailure.denied || !widget.allowed(current.id))
            return const GcStatus(message: 'Updating visible channels…');
          notice ??= (
            text: _explain(_readFailure(error)),
            retry: () => bloc._send(_Refresh()),
          );
        }
        final previewAction = widget.openPreview;
        return GcTimeline(
          focusNode: _grid,
          start: data.from,
          end: data.until,
          now: data.now,
          description: description,
          synopsis: data.selected?.show?.description,
          notice: notice?.text,
          retryGuide: notice?.retry,
          preview: widget.preview,
          openPreview: previewAction == null
              ? null
              : (
                  key: ValueKey(previewAction.generation),
                  open: previewAction.open,
                ),
          channelGroup: group == null
              ? null
              : (
                  key: ValueKey((current.id, group.label)),
                  label: group.label,
                  returning: group.returning,
                  open: group.open,
                ),
          favourite: widget.favourite?.call(
            current.id,
            current.label,
            compact: true,
          ),
          detailsPanel: details,
          returnToNow: () => move(GuideDirection.now),
          shortBack: widget.exitToLibrary ?? _back,
          details: () => bloc._send(_Activate(epoch, watch: false)),
          up: previous ? () => move(GuideDirection.up) : null,
          down: next ? () => move(GuideDirection.down) : null,
          canMoveEarlier: () {
            // Repeats can advance the selection between rendered frames.
            final latest = bloc.state.view;
            return latest != null && widget.window.canMoveEarlier(latest);
          },
          earlier: () => move(GuideDirection.earlier),
          later: () => move(GuideDirection.later),
          activate: activate,
          rows: [
            for (final row in data.channels)
              GcTimeRow(
                key: ValueKey((epoch, row.id)),
                label: row.label,
                playing: row.id == previewAction?.channelId,
                quality: row.quality,
                logo: state.logos[row.id],
                cells: [
                  for (final slot in row.slots)
                    GcTimeCell(
                      key: ValueKey((
                        epoch,
                        row.id,
                        slot.from,
                        slot.until,
                        row.id == data.channel && slot.contains(data.anchor),
                        slot.contains(data.now),
                      )),
                      from: slot.from,
                      until: slot.until,
                      title: slot.show?.title ?? 'No listings',
                      selected:
                          row.id == data.channel && slot.contains(data.anchor),
                      unscheduled: slot.show == null,
                      description: slot.show == null
                          ? '${row.label} · No listings'
                          : '${row.label} · ${slot.show!.title} · ${slot.show!.datedTime}',
                      synopsis: slot.show?.description,
                      choose: () => bloc._send(
                        _Point(
                          epoch,
                          row.id,
                          slot.contains(data.now) ? data.now : slot.from,
                          slot.contains(data.now) ? slot : null,
                        ),
                      ),
                    ),
                ],
              ),
          ],
        );
      },
    );
  }
}
