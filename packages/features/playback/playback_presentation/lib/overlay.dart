part of 'playback_presentation.dart';

enum _Layer { hidden, information, controls, timeline }

enum _OverlayIntent {
  enter,
  reveal,
  timeline,
  dismiss,
  activity,
  hold,
  release,
  expire,
}

/// Visibility is independent of media events. Position ticks never extend
/// the deadline, and no overlay intent can send a playback command.
final class _OverlayBloc extends Bloc<_OverlayIntent, _Layer> {
  _OverlayBloc() : super(_Layer.hidden) {
    on<_OverlayIntent>((intent, emit) {
      switch (intent) {
        case _OverlayIntent.hold:
          _held = true;
        case _OverlayIntent.release:
          _held = false;
        case _OverlayIntent.enter:
          emit(_Layer.information);
        case _OverlayIntent.reveal:
          emit(_Layer.controls);
        case _OverlayIntent.timeline:
          emit(_Layer.timeline);
        case _OverlayIntent.dismiss:
          emit(_Layer.hidden);
        case _OverlayIntent.expire:
          if (!_held && !_menu) emit(_Layer.hidden);
        case _OverlayIntent.activity:
          break;
      }
      _timer?.cancel();
      if (state != _Layer.hidden && !_held && !_menu) {
        _timer = Timer(GcVideoSlot.inactivity, () {
          if (!isClosed) add(_OverlayIntent.expire);
        });
      }
    });
  }
  Timer? _timer;
  bool _held = false;
  bool _menu = false;
  void menu(bool open) {
    _menu = open;
    add(open ? _OverlayIntent.reveal : _OverlayIntent.activity);
  }

  @override
  Future<void> close() {
    _timer?.cancel();
    return super.close();
  }
}

/// Shared full-screen host. A selector occupies the same overlay as the
/// actions, with its own first Back. The picture stays mounted throughout.
class PlaybackOverlay extends StatefulWidget {
  const PlaybackOverlay({
    super.key,
    required this.surface,
    required this.exit,
    required this.controls,
    this.message,
    this.timeline,
    this.playback,
    this.playing = false,
    this.systemMedia = false,
    this.information,
    this.switching,
    this.selectTrack,
    this.search,
    this.announceEveryTune = true,
    this.shape = GcPictureShape.automatic,
    this.terminal = false,
    this.showGroup,
    this.submenu,
    this.closeSubmenu,
    this.returnFocus,
  }) : assert(submenu == null || closeSubmenu != null);
  final GcVideoSurface surface;
  final void Function() exit;
  final List<Widget> Function(FocusNode primary) controls;
  final String? message;
  final GcSeekBar? timeline;
  final void Function(bool? paused)? playback;
  final bool playing;
  final bool systemMedia;
  final PlaybackInformation? information;
  final ChannelSwitching? switching;
  final TrackResult Function(PlaybackTrack)? selectTrack;
  final SubtitleLookup? Function()? search;

  /// Live switches announce each generation. A film or episode retry stays
  /// in the same full-screen presentation and does not consume an extra Back.
  final bool announceEveryTune;
  final GcPictureShape shape;
  final bool terminal;
  final Future<bool> Function(BuildContext)? showGroup;
  final Widget? submenu;
  final void Function()? closeSubmenu;
  final FocusNode? returnFocus;
  @override
  State<PlaybackOverlay> createState() => _OverlayState();
}

class _OverlayState extends State<PlaybackOverlay> with WidgetsBindingObserver {
  final _picture = FocusNode();
  final _primary = FocusNode();
  final _bloc = _OverlayBloc();
  final _launcher = FocusNode();
  final _choice = FocusNode(), _lookupButton = FocusNode();
  SubtitleLookup? _lookup;
  bool get _searchFirst =>
      widget.search != null &&
      widget.information?.trackProblem == null &&
      (widget.information?.savedSubtitleProblem != null ||
          (widget.information?.tracks?.isEmpty ?? true));
  FocusNode get _firstTrack => _searchFirst ? _lookupButton : _choice;

  void _openSearch() {
    if (!mounted || !_choosing || _lookup != null) return;
    final lookup = widget.search?.call();
    setState(() {
      _lookup = lookup;
      if (lookup == null) _result = TrackResult.stale;
    });
  }

  void _leaveSearch() {
    _lookup?.close();
    setState(() => _lookup = null);
    _focusAfterLayout(_lookupButton);
  }

  bool _choosing = false;
  TrackResult _result = TrackResult.accepted;

  String? get _pickerMessage {
    final messages = <String>{
      ?_trackIssue(_result),
      ?_subtitleMessage,
      ?_restoreMessage,
    };
    return messages.isEmpty ? null : messages.join('\n');
  }

  String? get _restoreMessage {
    final failures = widget.information?.restoreFailures;
    if (failures == null) return null;
    return [
      if (failures.audio case final failure?)
        'Couldn’t restore audio. ${_trackIssue(failure)}',
      if (failures.subtitle case final failure?)
        'Couldn’t restore subtitles. ${_trackIssue(failure)}',
    ].join('\n');
  }

  String? get _subtitleMessage {
    final track = widget.information?.trackProblem;
    final pause = widget.information?.pauseProblem;
    if (track != null || pause != null) {
      return [
        if (track != null) _trackIssue(track),
        if (pause != null) _trackIssue(pause),
      ].whereType<String>().join(' ');
    }
    final problem = widget.information?.savedSubtitleProblem;
    return problem == null ? null : _searchIssue(problem);
  }

  String? _trackIssue(TrackResult result) {
    final guidance = switch (result) {
      TrackResult.accepted => null,
      TrackResult.stale => 'Tracks changed. Choose from the current list.',
      TrackResult.denied =>
        'Access changed. Return to the library to check access.',
      TrackResult.inactive =>
        'Playback is waiting. Choose a track once it resumes.',
      TrackResult.cancelled =>
        'Track change cancelled. Check the current selection.',
      TrackResult.closed => 'Player closed. Return to the library.',
      TrackResult.unavailable =>
        'Player not ready. Wait for playback to resume.',
      TrackResult.unsupported => 'Track unavailable. Choose another track.',
      TrackResult.refused =>
        'Track request blocked. Check your server settings.',
      TrackResult.redirectBlocked =>
        'Track redirect blocked. Check your server settings.',
      TrackResult.providerLimit => 'Stream limit reached. Close other streams.',
      TrackResult.serverRejected =>
        'Server refused this track. Choose another track.',
      TrackResult.authentication =>
        'Login rejected. Check your account settings.',
      TrackResult.transport =>
        'Track connection failed. Check your connection.',
      TrackResult.decode => 'Cannot decode this track. Choose another track.',
      TrackResult.source => 'Track source unavailable. Choose another track.',
      TrackResult.videoRegistry ||
      TrackResult.videoContext ||
      TrackResult.videoTexture ||
      TrackResult.videoRenderer ||
      TrackResult.videoSurface ||
      TrackResult.videoDraw ||
      TrackResult.videoConversion ||
      TrackResult.videoOutput => "Video output failed. Retry playback or exit.",
      TrackResult.subtitleSubmission =>
        'Couldn’t send subtitle switch. Choose the track again.',
      TrackResult.pauseRejected => 'Couldn’t pause. Try Pause again.',
      TrackResult.resumeRejected => 'Couldn’t resume. Try Resume again.',
      TrackResult.subtitleRejected =>
        'Subtitle switch rejected. Choose another track.',
      TrackResult.subtitleUnconfirmed =>
        'Subtitle switch not confirmed. Check the current track.',
      TrackResult.subtitleTimeout =>
        'Subtitle switch timed out. Retry playback or exit.',
      TrackResult.subtitleOff =>
        'Couldn’t turn off subtitles. Choose Subtitles off again.',
      TrackResult.subtitleOffUnconfirmed =>
        'Couldn’t confirm subtitles are off. Check the picture or try again.',
      TrackResult.timing =>
        'Cannot clear subtitle timing. Reset timing and try again.',
      TrackResult.unknown =>
        'Cannot change track. Keep the current selection or choose another.',
    };
    return guidance == null ? null : '$guidance (${result.code})';
  }

  late FocusNode _returnTo;
  void _openTracks(FocusNode opener) {
    widget.timeline?.controller.cancel();
    _returnTo = opener;
    setState(() {
      _choosing = true;
      _result = TrackResult.accepted;
    });
    _bloc.menu(true);
    _focusAfterLayout(_firstTrack);
  }

  void _closeTracks({bool showPicture = false}) {
    _lookup?.close();
    _lookup = null;
    setState(() => _choosing = false);
    _bloc.menu(false);
    if (showPicture) {
      _bloc.add(_OverlayIntent.dismiss);
    } else {
      _focusAfterLayout(_returnTo);
    }
  }

  Widget _trackMenu(List<PlaybackTrack> tracks) {
    final current =
        tracks.where((track) => track.selected).firstOrNull ??
        tracks.firstOrNull;
    return GcTransportBar(
      key: ValueKey(tracks),
      message: _pickerMessage,
      actions: [
        if (!tracks.any((track) => !track.subtitle))
          const GcStatus(message: 'No embedded audio'),
        for (final track in tracks)
          GcButton(
            label: track.label,
            selected: track.selected,
            kind: GcButtonKind.secondary,
            focusNode: track == current ? _choice : null,
            onPressed: () {
              if (!mounted ||
                  !_choosing ||
                  widget.information?.tracks != tracks)
                return;
              final result = widget.selectTrack!(track);
              if (result == TrackResult.accepted) {
                _closeTracks(showPicture: true);
              } else {
                setState(() => _result = result);
                _focusAfterLayout(_firstTrack);
              }
            },
          ),
        if (!tracks.any((track) => track.subtitle))
          const GcStatus(message: 'No embedded subtitles'),
        if (widget.search != null)
          GcButton(
            label: 'Search OpenSubtitles',
            focusNode: _lookupButton,
            kind: GcButtonKind.secondary,
            onPressed: _openSearch,
          ),
        GcButton(
          label: 'Done',
          focusNode: current == null && !_searchFirst ? _choice : null,
          onPressed: _closeTracks,
        ),
      ],
    );
  }

  // Desktop Flutter parks focus at the root on deactivation. If the
  // controls time out, their old focus node disappears while we're away.
  bool _inactive = false;
  FocusNode? _deferredFocus;

  void _focusAfterLayout(FocusNode node, {bool restoring = false}) {
    _deferredFocus = null;
    bool active() {
      if (!mounted) return false;
      if (_inactive) _deferredFocus = node;
      return !_inactive;
    }

    // Check again at dispatch. A second app switch can arrive before
    // layout, even during a previously deferred restoration.
    if (!active()) return;
    GcFocus.afterLayout(
      node,
      when: () =>
          active() &&
          // Desktop parks focus at the root. A disappearing timeline on
          // mobile can instead leave the playback route itself focused.
          (!restoring ||
              FocusManager.instance.rootScope.hasPrimaryFocus ||
              node.nearestScope?.hasPrimaryFocus == true),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _inactive = state != AppLifecycleState.resumed;
    final target = _deferredFocus;
    if (!_inactive && target != null) {
      // Let Flutter restore any surviving control before the fallback.
      _focusAfterLayout(target, restoring: true);
    }
  }

  bool _announced = false;
  void _announce() {
    if (widget.information == null || (_announced && !widget.announceEveryTune))
      return;
    _announced = true;
    _bloc.add(_OverlayIntent.enter);
  }

  // Visiting the timeline from a submenu launcher should return there on
  // Down. A direct seek from the picture still opens the primary action.
  FocusNode? _timelineOrigin;
  void _rememberOption() {
    final focused = FocusManager.instance.primaryFocus;
    if (focused != widget.timeline?.controller.focus) {
      _timelineOrigin = focused == widget.returnFocus ? focused : null;
    }
  }

  bool _keysHeld = false, _seeking = false;
  void _activity() {
    if (!_bloc.isClosed) {
      _bloc.add(
        _keysHeld || _seeking ? _OverlayIntent.hold : _OverlayIntent.release,
      );
    }
  }

  void _timelineChanged() {
    final holding = widget.timeline?.controller.holding == true;
    if (_seeking == holding) return;
    _seeking = holding;
    _activity();
    if (holding &&
        !_choosing &&
        widget.submenu == null &&
        (_bloc.state == _Layer.hidden || _bloc.state == _Layer.information)) {
      _bloc.add(_OverlayIntent.timeline);
    }
  }

  @override
  void initState() {
    super.initState();
    widget.timeline?.controller.addListener(_timelineChanged);
    FocusManager.instance.addListener(_rememberOption);
    WidgetsBinding.instance.addObserver(this);
    _announce();
    // A refusal can arrive before the modal's first frame.
    if (widget.terminal) _focusAfterLayout(_primary);
    if (widget.submenu != null) _bloc.menu(true);
  }

  @override
  void didUpdateWidget(PlaybackOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.timeline?.controller != widget.timeline?.controller) {
      _timelineOrigin = null;
      oldWidget.timeline?.controller.removeListener(_timelineChanged);
      widget.timeline?.controller.addListener(_timelineChanged);
      _timelineChanged();
    }
    if (_choosing) {
      if (widget.submenu != null ||
          widget.message != null ||
          widget.selectTrack == null ||
          (widget.information?.tracks == null && widget.search == null) ||
          (_lookup != null && widget.search == null) ||
          widget.information?.identity != oldWidget.information?.identity ||
          widget.information?.generation != oldWidget.information?.generation) {
        _lookup?.close();
        _lookup = null;
        _choosing = false;
        _bloc.menu(false);
      } else if (_lookup == null &&
          widget.information?.tracks != oldWidget.information?.tracks) {
        // A refreshed track snapshot follows a rejected or uncertain Off.
        // Keep the recovery visible until the viewer acts.
        if (_result != TrackResult.subtitleOff &&
            _result != TrackResult.subtitleOffUnconfirmed &&
            _result != TrackResult.subtitleSubmission) {
          _result = TrackResult.accepted;
        }
        _focusAfterLayout(_firstTrack);
      }
    }
    final newWarning =
        (widget.information?.savedSubtitleProblem != null &&
            widget.information?.savedSubtitleProblem !=
                oldWidget.information?.savedSubtitleProblem) ||
        ((widget.information?.trackProblem != null ||
                widget.information?.pauseProblem != null) &&
            widget.information?.tracks != oldWidget.information?.tracks);
    if (newWarning &&
        _bloc.state == _Layer.hidden &&
        !_choosing &&
        widget.submenu == null) {
      _bloc.add(_OverlayIntent.enter);
    }
    if (widget.information?.generation != oldWidget.information?.generation) {
      if (widget.information == null) {
        _bloc.add(_OverlayIntent.dismiss);
      } else {
        _announce();
      }
    }
    if ((widget.submenu == null) != (oldWidget.submenu == null)) {
      _bloc.menu(widget.submenu != null);
      if (widget.submenu == null)
        _focusAfterLayout(widget.returnFocus ?? _primary);
    }
    if (widget.message != oldWidget.message) {
      if (widget.message != null) _bloc.add(_OverlayIntent.dismiss);
      _focusAfterLayout(widget.terminal ? _primary : _picture);
    } else if (oldWidget.timeline != null &&
        widget.timeline == null &&
        (_bloc.state == _Layer.controls || _bloc.state == _Layer.timeline) &&
        !_choosing &&
        widget.submenu == null) {
      // The seek control and both skip actions may have lost focus together.
      _focusAfterLayout(_primary);
    }
  }

  @override
  void dispose() {
    widget.timeline?.controller.removeListener(_timelineChanged);
    FocusManager.instance.removeListener(_rememberOption);
    WidgetsBinding.instance.removeObserver(this);
    _lookup?.close();
    _lookupButton.dispose();
    _bloc.close();
    _launcher.dispose();
    _choice.dispose();
    _primary.dispose();
    _picture.dispose();
    super.dispose();
  }

  String? _programme() {
    final banner = widget.switching?.banner;
    if (banner == null) return null;
    final progress = banner.percentage;
    return [
      'Now · ${banner.current ?? 'No listing'}',
      if (progress != null) '$progress%',
      'Next · ${banner.next ?? 'No listing'}',
    ].join('   ');
  }

  bool _openingGroup = false;
  Future<void> _showGroup() async {
    final show = widget.showGroup;
    if (show == null || _openingGroup) return;
    _openingGroup = true;
    widget.switching?.cancel();
    _bloc.menu(true);
    try {
      if (await show(context) && mounted) widget.exit();
    } finally {
      _openingGroup = false;
      if (mounted) _bloc.menu(false);
    }
  }

  void _back() {
    widget.timeline?.controller.cancel();
    if (_lookup != null) {
      _leaveSearch();
    } else if (_choosing) {
      _closeTracks();
    } else if (widget.submenu != null) {
      widget.closeSubmenu!();
    } else if (_bloc.state != _Layer.hidden && !widget.terminal) {
      _bloc.add(_OverlayIntent.dismiss);
    } else {
      widget.exit();
    }
  }

  @override
  Widget build(BuildContext context) => BlocConsumer<_OverlayBloc, _Layer>(
    bloc: _bloc,
    listener: (_, layer) => _focusAfterLayout(switch (layer) {
      _Layer.timeline => widget.timeline?.controller.focus ?? _primary,
      _Layer.controls => _primary,
      _ => widget.terminal ? _primary : _picture,
    }),
    builder: (_, layer) {
      final visible = layer == _Layer.controls || layer == _Layer.timeline;
      final info = widget.terminal || layer == _Layer.hidden
          ? null
          : widget.information;
      final actions = widget.controls(_primary);
      final programme = info == null ? null : _subtitleMessage ?? _programme();
      final tracks = widget.message == null && widget.selectTrack != null
          ? widget.information?.tracks ??
                (widget.search != null ? const <PlaybackTrack>[] : null)
          : null;
      final switching = widget.switching;
      final allowStep =
          switching != null &&
          !widget.terminal &&
          widget.submenu == null &&
          !_choosing;
      final playback = widget.playback;
      void options() {
        if (visible) {
          final origin = _timelineOrigin;
          if (layer == _Layer.controls &&
              origin != null &&
              origin == widget.returnFocus &&
              origin.context?.mounted == true &&
              origin.canRequestFocus) {
            origin.requestFocus();
          } else {
            _primary.requestFocus();
          }
        } else {
          _bloc.add(_OverlayIntent.reveal);
        }
      }

      return GcBack(
        onBack: _back,
        child: GcPlaybackInput(
          fullScreenPlaying: widget.playing,
          onDemand: playback == null || _choosing || widget.submenu != null
              ? null
              : (
                  picture: _picture,
                  timeline: widget.timeline?.controller,
                  playback: playback,
                  options: options,
                  systemMedia: widget.systemMedia,
                ),
          stepChannel: allowStep && !visible
              ? (forward) {
                  if (_picture.hasFocus) switching.step(forward: forward);
                }
              : null,
          activity: (held) {
            _keysHeld = held;
            _activity();
          },
          child: GcVideoSlot(
            surface: widget.surface,
            information: info == null || _lookup != null
                ? null
                : (title: info.identity, format: info.format),
            shape: widget.shape,
            label: 'Show playback controls',
            fullScreen: true,
            focusNode: _picture,
            controlFocus:
                widget.terminal ||
                (visible && (widget.message == null || allowStep)),
            onPressed: () {
              if (widget.message == null || allowStep)
                _bloc.add(_OverlayIntent.reveal);
            },
            controls:
                widget.submenu ??
                (_lookup != null
                    ? _SubtitleSearch(
                        key: ValueKey(_lookup),
                        lookup: _lookup!,
                        back: _leaveSearch,
                        chosen: () => _closeTracks(showPicture: true),
                      )
                    : _choosing && tracks != null
                    ? _trackMenu(tracks)
                    : null) ??
                (visible || widget.message != null
                    ? GcTransportBar(
                        key: const ValueKey('transport-controls'),
                        message: widget.message ?? programme,
                        timeline: widget.timeline,
                        actions: [
                          ...actions,
                          if (widget.showGroup != null)
                            GcButton(
                              key: ValueKey((
                                'show-group',
                                widget.information?.generation,
                              )),
                              label: 'Show in channel group',
                              kind: GcButtonKind.secondary,
                              onPressed: _showGroup,
                            ),
                          if (tracks != null)
                            GcButton(
                              key: const ValueKey('track-selector'),
                              label: 'Audio and subtitles',
                              kind: GcButtonKind.secondary,
                              focusNode: actions.isEmpty ? _primary : _launcher,
                              onPressed: () => _openTracks(
                                actions.isEmpty ? _primary : _launcher,
                              ),
                            ),
                          GcButton(
                            key: const ValueKey('exit-playback'),
                            label: 'Exit playback',
                            focusNode: actions.isEmpty && tracks == null
                                ? _primary
                                : null,
                            kind: GcButtonKind.secondary,
                            onPressed: widget.exit,
                          ),
                        ],
                      )
                    : programme == null
                    ? null
                    : GcTransportBar(message: programme, actions: const [])),
          ),
        ),
      );
    },
  );
}

/// Owned by one selected item. Reuse it across preview, full screen and
/// reconnect. A newly selected item receives a fresh store.
final class PlaybackAspect extends Bloc<GcPictureShape, GcPictureShape> {
  PlaybackAspect() : this._restore(GcPictureShape.automatic);
  PlaybackAspect._restore(GcPictureShape initial) : super(initial) {
    on<GcPictureShape>(
      (choice, emit) => emit(choice),
      transformer: (events, mapper) => events.asyncExpand(mapper),
    );
  }
}

class AspectPlayback extends StatefulWidget {
  const AspectPlayback({
    super.key,
    required this.aspect,
    required this.surface,
    required this.controls,
    required this.exit,
    this.message,
    this.timeline,
    this.favourite,
    this.showGroup,
    this.playback,
    this.playing = false,
    this.systemMedia = false,
    this.information,
    this.switching,
    this.selectTrack,
    this.search,
    this.timing,
    this.announceEveryTune = true,
    this.terminal = false,
  });
  final PlaybackAspect aspect;
  final GcVideoSurface surface;
  final List<Widget> Function(FocusNode primary) controls;
  final void Function() exit;
  final String? message;
  final GcSeekBar? timeline;
  final Widget? favourite;
  final Future<bool> Function(BuildContext)? showGroup;
  final void Function(bool? paused)? playback;
  final bool playing;
  final bool systemMedia;
  final PlaybackInformation? information;
  final ChannelSwitching? switching;
  final TrackResult Function(PlaybackTrack)? selectTrack;
  final SubtitleLookup? Function()? search;
  final TimingResult Function(PlaybackTrack, TimingAction)? timing;
  final bool announceEveryTune;
  final bool terminal;
  @override
  State<AspectPlayback> createState() => _AspectState();
}

class _AspectState extends State<AspectPlayback> {
  bool _choosing = false;
  final _launcher = FocusNode(), _chosen = FocusNode();
  final _timingLauncher = FocusNode(), _earlier = FocusNode();
  PlaybackTrack? _adjusting;
  TimingResult? _result;

  PlaybackTrack? get _active => widget.timing == null
      ? null
      : widget.information?.tracks
            ?.where(
              (track) => track.selected && track.subtitle && track.canTime,
            )
            .firstOrNull;

  void _adjust(PlaybackTrack track, TimingAction action) {
    if (!mounted ||
        !identical(track, _active) ||
        (action != TimingAction.read && !identical(track, _adjusting)))
      return;
    final result = widget.timing!(track, action);
    setState(() {
      _adjusting = track;
      _result = result;
    });
    if (action == TimingAction.read) GcFocus.afterLayout(_earlier);
  }

  String get _timingMessage {
    final result = _result!;
    final error = result.problem;
    if (error != null) {
      final guidance = switch (error) {
        TimingProblem.stale => 'Tracks changed. Reopen subtitle timing.',
        TimingProblem.inactive => 'Wait for playback to resume.',
        TimingProblem.denied => 'Access changed. Return to the library.',
        TimingProblem.invalid =>
          'Timing limit reached. Adjust toward zero or reset.',
        TimingProblem.rejected => 'Cannot adjust captions. Try again or reset.',
        TimingProblem.restore =>
          'Could not restore timing. Reset to try again.',
        TimingProblem.readInvalid => 'Saved timing is invalid. Reset timing.',
        TimingProblem.readBusy => 'Library busy. Re-enable subtitles later.',
        TimingProblem.readClosed =>
          'Library closed. Reopen the app to restore timing.',
        TimingProblem.readFinished =>
          'Timing read expired. Re-enable subtitles.',
        TimingProblem.readStorage => 'Cannot read timing. Check local storage.',
        TimingProblem.readMigration =>
          'Cannot restore timing. Check the library update.',
        TimingProblem.readUnknown =>
          'Cannot restore timing. Re-enable subtitles.',
        TimingProblem.saveInvalid => 'Timing not saved. Reset timing.',
        TimingProblem.saveBusy =>
          'Library busy. Timing not saved. Adjust again later.',
        TimingProblem.saveClosed =>
          'Library closed. Timing not saved. Reopen the app.',
        TimingProblem.saveFinished => 'Save expired. Adjust timing again.',
        TimingProblem.saveStorage => 'Timing not saved. Check local storage.',
        TimingProblem.saveMigration =>
          'Timing not saved. Check the library update.',
        TimingProblem.saveUnknown => 'Timing not saved. Adjust again later.',
        TimingProblem.unknown =>
          'Cannot change timing. Reopen subtitle timing.',
      };
      final offset = result.offset;
      final applied = offset == null ? '' : '${signedSeconds(offset)} s · ';
      return '$applied$guidance (${error.code})';
    }
    final offset = result.offset!;
    final direction = offset == Duration.zero
        ? 'Original'
        : offset.isNegative
        ? 'Earlier'
        : 'Later';
    return 'Subtitle timing · ${signedSeconds(offset)} s · $direction';
  }

  Widget _timingMenu(PlaybackTrack track) => GcTransportBar(
    key: const ValueKey('timing-options'),
    message: _timingMessage,
    actions: [
      for (final (action, label) in const [
        (TimingAction.earlier, 'Earlier'),
        (TimingAction.later, 'Later'),
        (TimingAction.reset, 'Reset'),
      ])
        GcButton(
          label: label,
          focusNode: action == TimingAction.earlier ? _earlier : null,
          kind: GcButtonKind.secondary,
          onPressed: () => _adjust(track, action),
        ),
      GcButton(label: 'Done', onPressed: _close),
    ],
  );

  @override
  void dispose() {
    _timingLauncher.dispose();
    _earlier.dispose();
    _launcher.dispose();
    _chosen.dispose();
    super.dispose();
  }

  void _open() {
    setState(() {
      _choosing = true;
      _result = null;
    });
    GcFocus.afterLayout(_chosen);
  }

  void _close() => setState(() {
    _choosing = false;
    _adjusting = null;
  });
  @override
  void didUpdateWidget(AspectPlayback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.message != null || oldWidget.aspect != widget.aspect) {
      _choosing = false;
      _adjusting = null;
    }
    if (!identical(_adjusting, _active) ||
        widget.information?.generation != oldWidget.information?.generation) {
      _adjusting = null;
    }
  }

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<PlaybackAspect, GcPictureShape>(
        bloc: widget.aspect,
        builder: (_, shape) => PlaybackOverlay(
          shape: shape,
          surface: widget.surface,
          exit: widget.exit,
          message: widget.message,
          timeline: widget.timeline,
          playing: widget.playing,
          playback: widget.playback,
          systemMedia: widget.systemMedia,
          information: widget.information,
          switching: widget.switching,
          showGroup: widget.showGroup,
          selectTrack: widget.selectTrack,
          search: widget.search,
          announceEveryTune: widget.announceEveryTune,
          terminal: widget.terminal,
          returnFocus: _result != null && _active != null
              ? _timingLauncher
              : _launcher,
          controls: (primary) {
            final controls = widget.controls(primary);
            return [
              ...controls,
              if (widget.message == null)
                if (_active case final track?)
                  GcButton(
                    label: 'Subtitle timing',
                    kind: GcButtonKind.secondary,
                    focusNode: _timingLauncher,
                    onPressed: () => _adjust(track, TimingAction.read),
                  ),
              if (widget.message == null)
                GcButton(
                  key: const ValueKey('aspect-selector'),
                  label: 'Aspect ratio · ${shape.label}',
                  kind: GcButtonKind.secondary,
                  autofocus: controls.isEmpty,
                  focusNode: _launcher,
                  onPressed: _open,
                ),
              ?widget.favourite,
            ];
          },
          submenu: _adjusting != null
              ? _timingMenu(_adjusting!)
              : _choosing
              ? GcTransportBar(
                  key: const ValueKey('aspect-options'),
                  actions: [
                    for (final option in GcPictureShape.values)
                      GcButton(
                        label: option.label,
                        kind: GcButtonKind.secondary,
                        focusNode: option == shape ? _chosen : null,
                        selected: option == shape,
                        onPressed: () {
                          widget.aspect.add(option);
                          _close();
                        },
                      ),
                  ],
                )
              : null,
          closeSubmenu: _close,
        ),
      );
}
