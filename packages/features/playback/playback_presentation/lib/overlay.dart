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
    this.selectTrack,
    this.announceEveryTune = true,
    this.terminal = false,
    this.submenu,
    this.closeSubmenu,
  }) : assert(submenu == null || closeSubmenu != null);
  final GcVideoSurface surface;
  final void Function() exit;
  final List<Widget> Function(FocusNode primary) controls;
  final String? message;
  final PlaybackInformation? information;
  final bool Function(PlaybackTrack)? selectTrack;

  /// Live switches announce each generation. A film or episode retry stays
  /// in the same full-screen presentation and does not consume an extra Back.
  final bool announceEveryTune;
  final bool terminal;
  final Widget? submenu;
  final void Function()? closeSubmenu;
  @override
  State<PlaybackOverlay> createState() => _OverlayState();
}

class _OverlayState extends State<PlaybackOverlay> {
  final _picture = FocusNode();
  final _primary = FocusNode();
  final _bloc = _OverlayBloc();
  final _launcher = FocusNode();
  final _choice = FocusNode();
  bool _choosing = false;
  bool _failed = false;

  late FocusNode _returnTo;
  void _openTracks(FocusNode opener) {
    _returnTo = opener;
    setState(() {
      _choosing = true;
      _failed = false;
    });
    _bloc.menu(true);
    GcFocus.afterLayout(_choice);
  }

  void _closeTracks({bool showPicture = false}) {
    setState(() => _choosing = false);
    _bloc.menu(false);
    if (showPicture) {
      _bloc.add(_OverlayIntent.dismiss);
    } else {
      GcFocus.afterLayout(_returnTo);
    }
  }

  Widget _trackMenu(List<PlaybackTrack> tracks) {
    final current =
        tracks.where((track) => track.selected).firstOrNull ??
        tracks.firstOrNull;
    return GcTransportBar(
      key: ValueKey(tracks),
      message: _failed ? 'Track unavailable. Choose another track.' : null,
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
              if (widget.selectTrack!(track)) {
                _closeTracks(showPicture: true);
              } else {
                setState(() => _failed = true);
              }
            },
          ),
        if (!tracks.any((track) => track.subtitle))
          const GcStatus(message: 'No embedded subtitles'),
        GcButton(
          label: 'Done',
          focusNode: current == null ? _choice : null,
          onPressed: _closeTracks,
        ),
      ],
    );
  }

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
    if (_choosing) {
      if (widget.submenu != null ||
          widget.message != null ||
          widget.selectTrack == null ||
          widget.information?.tracks == null ||
          widget.information?.generation != oldWidget.information?.generation) {
        _choosing = false;
        _bloc.menu(false);
      } else if (widget.information?.tracks != oldWidget.information?.tracks) {
        _failed = false;
        GcFocus.afterLayout(_choice);
      }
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
      if (widget.submenu == null) GcFocus.afterLayout(_primary);
    }
    if (widget.message != oldWidget.message) {
      if (widget.message != null) _bloc.add(_OverlayIntent.dismiss);
      GcFocus.afterLayout(widget.terminal ? _primary : _picture);
    }
  }

  @override
  void dispose() {
    _bloc.close();
    _launcher.dispose();
    _choice.dispose();
    _primary.dispose();
    _picture.dispose();
    super.dispose();
  }

  void _back() {
    if (_choosing) {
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
    listener: (_, layer) => GcFocus.afterLayout(
      layer == _Layer.controls || widget.terminal ? _primary : _picture,
    ),
    builder: (_, layer) {
      final visible = layer == _Layer.controls;
      final info = widget.terminal || layer == _Layer.hidden
          ? null
          : widget.information;
      final actions = widget.controls(_primary);
      final tracks = widget.message == null && widget.selectTrack != null
          ? widget.information?.tracks
          : null;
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
                (_choosing && tracks != null ? _trackMenu(tracks) : null) ??
                (visible || widget.message != null
                    ? GcTransportBar(
                        message: widget.message,
                        actions: [
                          ...actions,
                          if (tracks != null)
                            GcButton(
                              label: 'Audio and subtitles',
                              kind: GcButtonKind.secondary,
                              focusNode: actions.isEmpty ? _primary : _launcher,
                              onPressed: () => _openTracks(
                                actions.isEmpty ? _primary : _launcher,
                              ),
                            ),
                          GcButton(
                            label: 'Exit playback',
                            focusNode: actions.isEmpty && tracks == null
                                ? _primary
                                : null,
                            kind: GcButtonKind.secondary,
                            onPressed: widget.exit,
                          ),
                        ],
                      )
                    : null),
          ),
        ),
      );
    },
  );
}
