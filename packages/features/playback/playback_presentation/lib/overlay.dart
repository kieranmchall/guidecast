part of 'playback_presentation.dart';

enum _OverlayIntent { reveal, dismiss, activity, hold, release, expire }

/// Visibility is independent of media events. Position ticks never extend
/// the deadline, and no overlay intent can send a playback command.
final class _OverlayBloc extends Bloc<_OverlayIntent, bool> {
  _OverlayBloc() : super(false) {
    on<_OverlayIntent>((intent, emit) {
      switch (intent) {
        case _OverlayIntent.hold:
          _held = true;
        case _OverlayIntent.release:
          _held = false;
        case _OverlayIntent.reveal:
          emit(true);
        case _OverlayIntent.dismiss:
          emit(false);
        case _OverlayIntent.expire:
          if (!_held && !_menu) emit(false);
        case _OverlayIntent.activity:
          break;
      }
      _timer?.cancel();
      if (state && !_held && !_menu) {
        _timer = Timer(playbackInactivity, () {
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
    this.terminal = false,
    this.submenu,
    this.closeSubmenu,
  }) : assert(submenu == null || closeSubmenu != null);
  final GcVideoSurface surface;
  final void Function() exit;
  final List<Widget> Function(FocusNode primary) controls;
  final String? message;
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
  @override
  void initState() {
    super.initState();
    if (widget.submenu != null) _bloc.menu(true);
  }

  @override
  void didUpdateWidget(PlaybackOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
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
    _primary.dispose();
    _picture.dispose();
    super.dispose();
  }

  void _back() {
    if (widget.submenu != null) {
      widget.closeSubmenu!();
    } else if (_bloc.state && !widget.terminal) {
      _bloc.add(_OverlayIntent.dismiss);
    } else {
      widget.exit();
    }
  }

  @override
  Widget build(BuildContext context) => BlocConsumer<_OverlayBloc, bool>(
    bloc: _bloc,
    listener: (_, visible) =>
        GcFocus.afterLayout(visible || widget.terminal ? _primary : _picture),
    builder: (_, visible) {
      final actions = widget.controls(_primary);
      return GcBack(
        onBack: _back,
        child: GcPlaybackInput(
          activity: (held) =>
              _bloc.add(held ? _OverlayIntent.hold : _OverlayIntent.release),
          child: GcVideoSlot(
            surface: widget.surface,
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
                        message: widget.message,
                        actions: [
                          ...actions,
                          GcButton(
                            label: 'Exit playback',
                            focusNode: widget.terminal && actions.isEmpty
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
