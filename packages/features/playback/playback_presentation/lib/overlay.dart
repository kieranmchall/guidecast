part of 'playback_presentation.dart';

enum _Layer { hidden, information, controls }

enum _OverlayIntent { enter, reveal, dismiss, activity, hold, release, expire }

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
    this.information,
    this.switching,
    this.announceEveryTune = true,
    this.shape = GcPictureShape.automatic,
    this.terminal = false,
    this.submenu,
    this.closeSubmenu,
    this.returnFocus,
  }) : assert(submenu == null || closeSubmenu != null);
  final GcVideoSurface surface;
  final void Function() exit;
  final List<Widget> Function(FocusNode primary) controls;
  final String? message;
  final PlaybackInformation? information;
  final ChannelSwitching? switching;

  /// Live switches announce each generation. A film or episode retry stays
  /// in the same full-screen presentation and does not consume an extra Back.
  final bool announceEveryTune;
  final GcPictureShape shape;
  final bool terminal;
  final Widget? submenu;
  final void Function()? closeSubmenu;
  final FocusNode? returnFocus;
  @override
  State<PlaybackOverlay> createState() => _OverlayState();
}

class _OverlayState extends State<PlaybackOverlay> {
  final _picture = FocusNode();
  final _primary = FocusNode();
  final _bloc = _OverlayBloc();
  bool _announced = false;
  void _announce() {
    if (widget.information == null || (_announced && !widget.announceEveryTune))
      return;
    _announced = true;
    _bloc.add(_OverlayIntent.enter);
  }

  @override
  void initState() {
    super.initState();
    _announce();
    // A refusal can arrive before the modal's first frame.
    if (widget.terminal) GcFocus.afterLayout(_primary);
    if (widget.submenu != null) _bloc.menu(true);
  }

  @override
  void didUpdateWidget(PlaybackOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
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
        GcFocus.afterLayout(widget.returnFocus ?? _primary);
    }
    if (widget.message != oldWidget.message) {
      if (widget.message != null) _bloc.add(_OverlayIntent.dismiss);
      GcFocus.afterLayout(widget.terminal ? _primary : _picture);
    }
  }

  @override
  void dispose() {
    _bloc.close();
    _primary.dispose();
    _picture.dispose();
    super.dispose();
  }

  String? _programme() {
    final banner = widget.switching?.banner;
    if (banner == null) return null;
    final progress = banner.progress;
    return [
      'Now · ${banner.current ?? 'No listing'}',
      if (progress != null) '${(progress * 100).floor()}%',
      'Next · ${banner.next ?? 'No listing'}',
    ].join('   ');
  }

  void _back() {
    if (widget.submenu != null) {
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
    listener: (_, layer) => GcFocus.afterLayout(
      layer == _Layer.controls || widget.terminal ? _primary : _picture,
    ),
    builder: (_, layer) {
      final visible = layer == _Layer.controls;
      final info = widget.terminal || layer == _Layer.hidden
          ? null
          : widget.information;
      final actions = widget.controls(_primary);
      final programme = info == null ? null : _programme();
      return GcBack(
        onBack: _back,
        child: GcPlaybackInput(
          activity: (held) =>
              _bloc.add(held ? _OverlayIntent.hold : _OverlayIntent.release),
          child: GcVideoSlot(
            surface: widget.surface,
            information: info == null
                ? null
                : (title: info.identity, format: info.format),
            shape: widget.shape,
            label: 'Show playback controls',
            fullScreen: true,
            focusNode: _picture,
            controlFocus:
                widget.terminal || (visible && widget.message == null),
            onPressed: () {
              if (widget.message == null) _bloc.add(_OverlayIntent.reveal);
            },
            controls:
                widget.submenu ??
                (visible || widget.message != null
                    ? GcTransportBar(
                        key: const ValueKey('transport-controls'),
                        message: widget.message ?? programme,
                        actions: [
                          ...actions,
                          GcButton(
                            label: 'Exit playback',
                            focusNode: actions.isEmpty ? _primary : null,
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
  PlaybackAspect() : super(GcPictureShape.automatic) {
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
    this.information,
    this.switching,
    this.announceEveryTune = true,
    this.terminal = false,
  });
  final PlaybackAspect aspect;
  final GcVideoSurface surface;
  final List<Widget> Function(FocusNode primary) controls;
  final void Function() exit;
  final String? message;
  final PlaybackInformation? information;
  final ChannelSwitching? switching;
  final bool announceEveryTune;
  final bool terminal;
  @override
  State<AspectPlayback> createState() => _AspectState();
}

class _AspectState extends State<AspectPlayback> {
  bool _choosing = false;
  final _launcher = FocusNode(), _chosen = FocusNode();

  @override
  void dispose() {
    _launcher.dispose();
    _chosen.dispose();
    super.dispose();
  }

  void _open() {
    setState(() => _choosing = true);
    GcFocus.afterLayout(_chosen);
  }

  void _close() => setState(() => _choosing = false);
  @override
  void didUpdateWidget(AspectPlayback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.message != null || oldWidget.aspect != widget.aspect)
      _choosing = false;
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
          information: widget.information,
          switching: widget.switching,
          announceEveryTune: widget.announceEveryTune,
          terminal: widget.terminal,
          returnFocus: _launcher,
          controls: (primary) {
            final controls = widget.controls(primary);
            return [
              ...controls,
              if (widget.message == null)
                GcButton(
                  label: 'Aspect ratio · ${shape.label}',
                  kind: GcButtonKind.secondary,
                  autofocus: controls.isEmpty,
                  focusNode: _launcher,
                  onPressed: _open,
                ),
            ];
          },
          submenu: _choosing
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
