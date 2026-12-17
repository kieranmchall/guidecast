import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'controls.dart';
import 'focus.dart';
import 'foundations.dart';
import 'layout.dart';

/// Supplied by the host. The engine owns only the pixels, never the controls.
typedef GcVideoSurface = Widget Function(BuildContext context);

enum GcPictureShape {
  automatic('Auto'),
  wide('16:9'),
  classic('4:3'),
  cinema('Cinema (2.39:1)');

  const GcPictureShape(this.label);
  final String label;
}

class _Shape extends InheritedWidget {
  const _Shape({required this.shape, required super.child});
  final GcPictureShape shape;
  @override
  bool updateShouldNotify(_Shape oldWidget) => shape != oldWidget.shape;
}

class GcVideoSlot extends StatefulWidget {
  static const inactivity = playbackInactivity;
  const GcVideoSlot({
    super.key,
    required this.surface,
    required this.label,
    required this.onPressed,
    this.controls,
    this.information,
    this.shape = GcPictureShape.automatic,
    this.focusNode,
    this.fullScreen = false,
    this.controlFocus = false,
  });

  final GcVideoSurface surface;
  final String label;
  final VoidCallback onPressed;
  final Widget? controls;
  final ({String title, String format})? information;
  final GcPictureShape shape;
  final FocusNode? focusNode;
  final bool fullScreen;
  final bool controlFocus;

  @override
  State<GcVideoSlot> createState() => _SlotState();
}

class _SlotState extends State<GcVideoSlot> {
  // Reparent the same video subtree, including its focused action.
  final _frameKey = GlobalKey();
  final _inputKey = GlobalKey();

  Object? _activate(Intent intent) {
    widget.onPressed();
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final fullScreen = widget.fullScreen;
    final roles = Roles.of(context);
    // Keep focus and activation when moving in or out of the preview
    // ring. Ink would tint the picture on hover, focus and press.
    final input = FocusableActionDetector(
      key: _inputKey,
      focusNode: widget.focusNode,
      autofocus: widget.focusNode != null,
      mouseCursor: SystemMouseCursors.click,
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: _activate),
        ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
          onInvoke: _activate,
        ),
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
      ),
    );
    final frame = Material(
      key: _frameKey,
      color: roles.scrim,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ExcludeFocus(
            child: ExcludeSemantics(
              child: IgnorePointer(
                child: _Shape(
                  shape: widget.shape,
                  child: Builder(builder: widget.surface),
                ),
              ),
            ),
          ),
          ExcludeFocus(
            excluding: widget.controlFocus,
            child: Semantics(
              label: widget.label,
              button: true,
              // The preview is an actionable tile. In full screen only
              // the controls should draw a ring over the picture.
              // On return the keyed input can already own focus.
              child: fullScreen
                  ? input
                  : FocusRing.retainActionFocus(FocusRing(child: input)),
            ),
          ),
          if (widget.information case final info?)
            IgnorePointer(
              child: SafeArea(
                minimum: roles.pageInsets,
                child: Align(
                  alignment: Alignment.topLeft,
                  // Keep the scrim's rounded edge on the spacing grid even
                  // when a title has a fractional intrinsic width.
                  child: IntrinsicWidth(
                    stepWidth: roles.metadataGap,
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: Opacity(
                            opacity: roles.transportOpacity,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: roles.scrim,
                                borderRadius: BorderRadius.all(roles.corner),
                              ),
                            ),
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.all(roles.panelInset),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            spacing: roles.metadataGap,
                            children: [
                              Text(
                                info.title,
                                maxLines: roles.informationLines,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                              Text(
                                info.format,
                                style: Theme.of(context).textTheme.bodyLarge,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (widget.controls case final controls?)
            SafeArea(
              minimum: fullScreen
                  ? roles.pageInsets
                  : EdgeInsets.all(roles.panelInset),
              child: Align(alignment: Alignment.bottomCenter, child: controls),
            ),
        ],
      ),
    );
    if (fullScreen) return frame;
    final viewport = pageViewportExtent(context);
    final preview = AspectRatio(aspectRatio: roles.videoRatio, child: frame);
    if (viewport == null) return preview;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: roles.previewLimit(viewport)),
        child: preview,
      ),
    );
  }
}

/// Source dimensions describe media data, independent of the layout.
abstract interface class GcVideoFeed {
  Stream<({Uint8List rgba, int columns, int rows})?> get frames;
}

/// The adapter supplies pixels. Sizing and aspect preservation live here.
final class GcVideoPicture extends StatefulWidget {
  const GcVideoPicture({super.key, required this.feed});
  final GcVideoFeed feed;
  @override
  State<GcVideoPicture> createState() => _PictureState();
}

final class _PictureState extends State<GcVideoPicture> {
  StreamSubscription<Object?>? _subscription;
  ui.Image? _image;
  Object? _decoding;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  @override
  void didUpdateWidget(GcVideoPicture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed != widget.feed) {
      _subscription?.cancel();
      _clear();
      _attach();
    }
  }

  void _clear() {
    _decoding = null;
    _image?.dispose();
    _image = null;
  }

  void _attach() {
    _subscription = widget.feed.frames.listen((frame) {
      if (frame == null) {
        setState(_clear);
        return;
      }
      // Drop excess frames instead of queuing unbounded decodes.
      if (_decoding != null) return;
      final pending = _decoding = Object();
      ui.decodeImageFromPixels(
        frame.rgba,
        frame.columns,
        frame.rows,
        ui.PixelFormat.rgba8888,
        (image) {
          if (!mounted || pending != _decoding) {
            image.dispose();
            return;
          }
          setState(() {
            _clear();
            _image = image;
          });
        },
      );
    }, onDone: () => setState(_clear));
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    final shape =
        context.dependOnInheritedWidgetOfExactType<_Shape>()?.shape ??
        GcPictureShape.automatic;
    // Auto uses decoded display dimensions, including pixel aspect. Only
    // the video raster changes shape. The feed and controls stay mounted.
    final ratio = switch (shape) {
      GcPictureShape.automatic => null,
      GcPictureShape.wide => roles.videoRatio,
      GcPictureShape.classic => roles.classicRatio,
      GcPictureShape.cinema => roles.cinemaRatio,
    };
    if (ratio == null) return RawImage(image: _image, fit: BoxFit.contain);
    return Center(
      child: AspectRatio(
        aspectRatio: ratio,
        child: RawImage(image: _image, fit: BoxFit.fill),
      ),
    );
  }
}

/// A modal surface above the existing route. The caller retains the sole
/// engine and decides when Back dismisses the controls or closes playback.
abstract final class GcTheatre {
  static Future<void> open(
    BuildContext context,
    Widget Function(VoidCallback close) build,
  ) => showGeneralDialog<void>(
    context: context,
    transitionDuration: Duration.zero,
    pageBuilder: (route, _, _) => build(() {
      if (route.mounted && ModalRoute.of(route)?.isCurrent == true)
        Navigator.of(route).pop();
    }),
  );
  static void dismissDetails(BuildContext context) =>
      Navigator.of(context).pop();
}

class GcTransportBar extends StatelessWidget {
  const GcTransportBar({super.key, required this.actions, this.message});
  final String? message;
  final List<Widget> actions;
  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: Opacity(
              opacity: roles.transportOpacity,
              child: ColoredBox(color: roles.scrim),
            ),
          ),
          SingleChildScrollView(
            padding: EdgeInsets.all(roles.panelInset),
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: roles.controlGap,
              runSpacing: roles.controlGap,
              children: [
                if (message case final value?) GcStatus(message: value),
                for (final action in actions) IntrinsicWidth(child: action),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Observe activity without competing with control gestures. The early
/// handler is active only while this player's subtree owns primary focus.
class GcPlaybackInput extends StatefulWidget {
  const GcPlaybackInput({
    super.key,
    required this.child,
    required this.activity,
  });
  final Widget child;
  final void Function(bool held) activity;
  @override
  State<GcPlaybackInput> createState() => _PlaybackInputState();
}

class _PlaybackInputState extends State<GcPlaybackInput> {
  final _focus = FocusNode(canRequestFocus: false);
  final _keys = <LogicalKeyboardKey>{};
  final _pointers = <int>{};
  void _notify() => widget.activity(_keys.isNotEmpty || _pointers.isNotEmpty);
  KeyEventResult _key(KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyUpEvent) {
      if (_keys.remove(key)) _notify();
    } else if (_focus.hasFocus) {
      _keys.add(key);
      _notify();
      if (event is KeyRepeatEvent &&
          {
            LogicalKeyboardKey.select,
            LogicalKeyboardKey.enter,
            LogicalKeyboardKey.numpadEnter,
            LogicalKeyboardKey.space,
            LogicalKeyboardKey.escape,
            LogicalKeyboardKey.goBack,
            LogicalKeyboardKey.browserBack,
          }.contains(key))
        return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_key);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_key);
    _focus.dispose();
    super.dispose();
  }

  void _release(int id) {
    _pointers.remove(id);
    _notify();
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _focus,
    canRequestFocus: false,
    child: Listener(
      onPointerDown: (event) {
        _pointers.add(event.pointer);
        _notify();
      },
      onPointerUp: (event) => _release(event.pointer),
      onPointerCancel: (event) => _release(event.pointer),
      onPointerHover: (_) => _notify(),
      onPointerSignal: (_) => _notify(),
      child: widget.child,
    ),
  );
}
