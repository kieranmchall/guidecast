import 'dart:async';
import 'dart:typed_data' show Uint32List;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'controls.dart';
import 'focus.dart';
import 'foundations.dart';
import 'layout.dart';
import 'seek_bar.dart';

/// Supplied by the host. The engine owns only the pixels, never the controls.
typedef GcVideoSurface = Widget Function(BuildContext context);

enum GcPictureShape {
  automatic('Auto'),
  wide('16:9'),
  classic('4:3'),
  cinema('Cinema (2.39:1)');

  const GcPictureShape(this.label);
  final String label;
  double? get ratio => switch (this) {
    automatic => null,
    wide => Roles.wideRatio,
    classic => Roles.classicRatio,
    cinema => Roles.cinemaRatio,
  };

  /// A guide preview borrows the same fitted picture without the transport.
  GcVideoSurface preview(GcVideoSurface surface) =>
      (_) => _Shape(
        shape: this,
        area: null,
        child: Builder(builder: surface),
      );
}

typedef _CaptionArea = ({Size viewport, double bottom});

class _Shape extends InheritedWidget {
  const _Shape({required this.shape, required this.area, required super.child});
  final _CaptionArea? area;
  final GcPictureShape shape;
  @override
  bool updateShouldNotify(_Shape oldWidget) =>
      shape != oldWidget.shape || area != oldWidget.area;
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
  final _controlsKey = GlobalKey();
  _CaptionArea? _area;
  bool _measuring = false;

  // The bar can wrap, resize, or move above a safe inset. Use its actual
  // top edge rather than guessing how many lines of controls are visible.
  void _measure() {
    if (_measuring || widget.controls == null) return;
    _measuring = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measuring = false;
      if (!mounted || widget.controls == null) return;
      final frame = _frameKey.currentContext?.findRenderObject();
      final bar = _controlsKey.currentContext?.findRenderObject();
      if (frame is! RenderBox ||
          bar is! RenderBox ||
          !frame.hasSize ||
          !bar.hasSize)
        return;
      final top = bar.localToGlobal(Offset.zero, ancestor: frame).dy;
      final next = (
        viewport: frame.size,
        bottom: top - Roles.of(context).controlGap,
      );
      if (next != _area) setState(() => _area = next);
    });
  }

  Object? _activate(Intent intent) {
    widget.onPressed();
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final fullScreen = widget.fullScreen;
    final window = MediaQuery.sizeOf(context);
    final inset = MediaQuery.paddingOf(context).bottom;
    // The transport includes its own SafeArea. When it is dismissed, only
    // system padding can obscure a full-screen picture. The page already
    // places its preview inside the safe area.
    final safeArea = fullScreen && inset > EdgeInsets.zero.bottom
        ? (viewport: window, bottom: window.height - inset)
        : null;
    _measure();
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
                  area: widget.controls == null ? safeArea : _area ?? safeArea,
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
              child: Align(
                alignment: Alignment.bottomCenter,
                child: NotificationListener<SizeChangedLayoutNotification>(
                  onNotification: (_) {
                    _measure();
                    return false;
                  },
                  child: SizeChangedLayoutNotifier(
                    key: _controlsKey,
                    child: controls,
                  ),
                ),
              ),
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

/// Supply exactly one of a native texture ID or a software RGBA buffer.
/// Texture updates are signalled by the platform. The feed only changes
/// when the texture or its dimensions change. Null clears the last picture.
/// Frame dimensions describe the composed pixels, never the coded source.
abstract interface class GcVideoFeed {
  Stream<({Uint8List? rgba, int? textureId, int columns, int rows})?>
  get frames;
}

enum GcVideoConversion { presented, cancelled, failed }

/// Optional feedback for a software renderer. Acknowledge the exact buffer
/// once the picture has converted, replaced or abandoned it.
abstract interface class GcSoftwareVideoFeed implements GcVideoFeed {
  bool Function(Uint8List) get valid;
  void Function(Uint8List, GcVideoConversion) get complete;
}

final class _SoftwarePicture {
  _SoftwarePicture(this.pixels, this.columns, this.rows, this.feed);
  final Uint8List pixels;
  final int columns, rows;
  final GcSoftwareVideoFeed? feed;
  bool get valid => feed?.valid(pixels) ?? true;

  void release([GcVideoConversion result = GcVideoConversion.cancelled]) =>
      feed?.complete(pixels, result);

  // Use the same raw RGBA conversion as decodeImageFromPixels, but observe
  // its Future so an unsuccessful conversion cannot leave the feed waiting.
  Future<ui.Image> convert() async {
    if (Size(columns.toDouble(), rows.toDouble()).isEmpty ||
        pixels.lengthInBytes < columns * rows * Uint32List.bytesPerElement) {
      throw StateError('Invalid video frame');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
    try {
      final descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: columns,
        height: rows,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      try {
        final codec = await descriptor.instantiateCodec();
        try {
          return (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }
}

/// Playback adapters compose the requested shape before adding captions.
/// A fixed preview only needs [GcVideoFeed].
abstract interface class GcVideoComposer implements GcVideoFeed {
  void compose(GcPictureShape shape);

  /// Lower edge within the fitted picture. Null restores default placement.
  void Function(double? fraction) get positionCaptions;
}

/// The adapter supplies pixels. Sizing and aspect preservation live here.
final class GcVideoPicture extends StatefulWidget {
  const GcVideoPicture({
    super.key,
    required this.feed,
    this.waiting,
    this.onFirstImage,
  });
  final GcVideoFeed feed;
  final String? waiting;
  final VoidCallback? onFirstImage;

  static Widget placeholder(String message) => Builder(
    builder: (context) => SafeArea(
      minimum: Roles.of(context).pageInsets,
      child: Center(
        child: Text(
          message,
          maxLines: Roles.of(context).informationLines,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleLarge,
        ),
      ),
    ),
  );

  @override
  State<GcVideoPicture> createState() => _PictureState();
}

final class _PictureState extends State<GcVideoPicture> {
  StreamSubscription<Object?>? _subscription;
  ui.Image? _image;
  ({int id, int columns, int rows})? _texture;
  _SoftwarePicture? _decoding, _queued;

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
      _shape = null;
      _configure();
    }
  }

  GcPictureShape? _shape;
  _CaptionArea? _area;

  void _place() {
    final feed = widget.feed;
    if (feed is! GcVideoComposer) return;
    final area = _area;
    final width = _texture?.columns ?? _image?.width;
    final height = _texture?.rows ?? _image?.height;
    if (area == null ||
        width == null ||
        height == null ||
        area.viewport.isEmpty) {
      feed.positionCaptions(null);
      return;
    }
    final source = Size(width.toDouble(), height.toDouble());
    final fitted = applyBoxFit(
      BoxFit.contain,
      source,
      area.viewport,
    ).destination;
    final bounds = Alignment.center.inscribe(
      fitted,
      Offset.zero & area.viewport,
    );
    // A bar or system inset wholly in the letterbox needs no lift.
    feed.positionCaptions(
      area.bottom >= bounds.bottom
          ? null
          : (area.bottom - bounds.top) / bounds.height,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _configure();
  }

  void _configure() {
    final layout = context.dependOnInheritedWidgetOfExactType<_Shape>();
    final shape = layout?.shape ?? GcPictureShape.automatic;
    _area = layout?.area;
    _place();
    if (_shape == shape) return;
    _shape = shape;
    _cancelPictures();
    if (widget.feed case final GcVideoComposer feed) feed.compose(shape);
  }

  void _cancelPictures() {
    _decoding?.release();
    _queued?.release();
    _decoding = null;
    _queued = null;
  }

  void _clear() {
    _texture = null;
    _cancelPictures();
    _image?.dispose();
    _image = null;
  }

  void _attach() {
    _subscription = widget.feed.frames.listen((frame) {
      if (frame == null || (frame.textureId == null && frame.rgba == null)) {
        setState(_clear);
        return;
      }
      if (frame.textureId case final int id) {
        final first = _image == null && _texture == null;
        setState(() {
          _clear();
          _texture = (id: id, columns: frame.columns, rows: frame.rows);
        });
        _place();
        if (first) widget.onFirstImage?.call();
        return;
      }
      final feed = widget.feed;
      final picture = _SoftwarePicture(
        frame.rgba!,
        frame.columns,
        frame.rows,
        feed is GcSoftwareVideoFeed ? feed : null,
      );
      if (_decoding != null) {
        // A paused resize or caption change may be the final redraw.
        // Keep only the latest replacement from a paced software feed.
        if (picture.feed != null && picture.valid) {
          _queued?.release();
          _queued = picture;
        }
        return;
      }
      unawaited(_decode(picture));
    }, onDone: () => setState(_clear));
  }

  Future<void> _decode(_SoftwarePicture picture) async {
    _decoding = picture;
    var result = GcVideoConversion.cancelled;
    try {
      if (!picture.valid) return;
      final ui.Image image;
      try {
        image = await picture.convert();
      } catch (_) {
        if (picture.feed == null) rethrow;
        if (mounted && picture == _decoding && picture.valid) {
          // Report only the failed buffer. Never pass raw decoder errors.
          result = GcVideoConversion.failed;
          setState(() {
            _texture = null;
            _image?.dispose();
            _image = null;
          });
        }
        return;
      }
      if (!mounted || picture != _decoding || !picture.valid) {
        image.dispose();
        return;
      }
      final first = _image == null && _texture == null;
      final resized =
          image.width != _image?.width || image.height != _image?.height;
      setState(() {
        _texture = null;
        _image?.dispose();
        _image = image;
      });
      result = GcVideoConversion.presented;
      if (resized) _place();
      if (first) widget.onFirstImage?.call();
    } finally {
      if (picture == _decoding) {
        _decoding = null;
        picture.release(result);
        final next = _queued;
        _queued = null;
        if (next != null) unawaited(_decode(next));
      }
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final texture = _texture;
    if (texture == null) {
      if (_image == null) {
        if (widget.waiting case final message?)
          return GcVideoPicture.placeholder(message);
      }
      return RawImage(image: _image, fit: BoxFit.contain);
    }
    return FittedBox(
      fit: BoxFit.contain,
      child: SizedBox(
        width: texture.columns.toDouble(),
        height: texture.rows.toDouble(),
        child: Texture(textureId: texture.id),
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
  const GcTransportBar({
    super.key,
    required this.actions,
    this.message,
    this.timeline,
  });
  final Widget? timeline;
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
            child: ListFocus.row(
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: roles.controlGap,
                runSpacing: roles.controlGap,
                children: [
                  ?timeline,
                  if (message case final value?) GcStatus(message: value),
                  // Keep action state (including the painted focus ring) with
                  // its button when a late duration adds or removes seeking.
                  for (final action in actions)
                    // A transport error needs its own line so it cannot split
                    // the buttons that share horizontal focus traversal.
                    if (action is GcStatus && action.kind == GcStatusKind.error)
                      action
                    else
                      IntrinsicWidth(
                        key: action.key == null ? null : ValueKey(action.key),
                        child: action,
                      ),
                ],
              ),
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
  /// Current foreground eligibility, including when an observer joins after
  /// the app last changed focus. An unknown lifecycle is not active.
  static bool get appIsActive =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  const GcPlaybackInput({
    super.key,
    required this.child,
    required this.activity,
    this.fullScreenPlaying = false,
    this.stepChannel,
    this.onDemand,
  });

  /// Supplied only during active movie or episode playback. The platform
  /// session owns dedicated media keys if one has been registered.
  final ({
    FocusNode picture,
    GcSeekController? timeline,
    void Function(bool? paused) playback,
    VoidCallback options,
    bool systemMedia,
  })?
  onDemand;

  /// The expanded player is actively playing. Its window may still occupy
  /// only part of the display.
  final bool fullScreenPlaying;

  /// Set only for a live picture without an open controls menu.
  final void Function(bool forward)? stepChannel;
  final Widget child;
  final void Function(bool held) activity;
  @override
  State<GcPlaybackInput> createState() => _PlaybackInputState();
}

class _PlaybackInputState extends State<GcPlaybackInput>
    with WidgetsBindingObserver {
  final _focus = FocusNode(canRequestFocus: false);
  final _keys = <LogicalKeyboardKey>{};
  final _pointers = <int>{};
  final _stepping = <LogicalKeyboardKey>{};
  void _notify() {
    if (mounted) widget.activity(_keys.isNotEmpty || _pointers.isNotEmpty);
  }

  bool get _modified =>
      HardwareKeyboard.instance.isAltPressed ||
      HardwareKeyboard.instance.isControlPressed ||
      HardwareKeyboard.instance.isMetaPressed ||
      HardwareKeyboard.instance.isShiftPressed;

  bool _playback(KeyEvent event) {
    final controls = widget.onDemand;
    if (controls == null || !_focus.hasFocus) return false;
    final key = event.logicalKey;
    final timeline = controls.timeline;
    final direct =
        controls.picture.hasFocus || timeline?.focus.hasFocus == true;
    final media = const [
      LogicalKeyboardKey.mediaPlayPause,
      LogicalKeyboardKey.mediaPlay,
      LogicalKeyboardKey.mediaPause,
      LogicalKeyboardKey.mediaRewind,
      LogicalKeyboardKey.mediaFastForward,
    ].contains(key);
    if (media && controls.systemMedia) return true;
    if (!media && !direct) return false;
    if (_modified || event.synthesized) {
      timeline?.cancel();
      return false;
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      if (event is KeyDownEvent) {
        timeline?.cancel();
        controls.options();
      }
      return true;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.mediaFastForward ||
        key == LogicalKeyboardKey.mediaRewind) {
      if (timeline != null) {
        event.seek(
          timeline,
          key == LogicalKeyboardKey.arrowRight ||
              key == LogicalKeyboardKey.mediaFastForward,
        );
      }
      return true;
    }
    if (!media && !activationKeys.contains(key)) return false;
    if (event is KeyDownEvent) {
      controls.playback(switch (key) {
        LogicalKeyboardKey.mediaPlay => false,
        LogicalKeyboardKey.mediaPause => true,
        _ => null,
      });
    }
    return true;
  }

  KeyEventResult _key(KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyUpEvent) {
      _stepping.remove(key);
      if (_keys.remove(key)) _notify();
    } else if (_focus.hasFocus) {
      _keys.add(key);
      _notify();
      final step = widget.stepChannel;
      if (key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown) {
        // A key held while moving focus must never become a tuning gesture
        // when the menu disappears or another route returns focus.
        if (event is KeyDownEvent) _stepping.remove(key);
        if (step != null &&
            (event is KeyDownEvent || _stepping.contains(key)) &&
            !_modified) {
          _stepping.add(key);
          step(key == LogicalKeyboardKey.arrowDown);
          return KeyEventResult.handled;
        }
        _stepping.remove(key);
      }
      if (event is KeyRepeatEvent &&
          {
            if (widget.onDemand?.timeline?.repeatingActivation != true)
              ...activationKeys,
            LogicalKeyboardKey.escape,
            LogicalKeyboardKey.goBack,
            LogicalKeyboardKey.browserBack,
          }.contains(key))
        return KeyEventResult.handled;
    }
    return _playback(event) ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  late ui.FlutterView _view;
  bool _viewFocused = true;
  bool _inside = false;
  bool _hidden = false;
  Timer? _pointerTimer;

  // Input inactivity is independent of the transport and position updates.
  // An expanded theatre can also be running in a normal desktop window.
  void _syncPointer({bool activity = false}) {
    // A drag or trackpad gesture retains its initial hit-test path even
    // when the player is removed before the final update or release.
    if (!mounted) return;
    final eligible =
        _inside &&
        widget.fullScreenPlaying &&
        _focus.hasFocus &&
        _viewFocused &&
        GcPlaybackInput.appIsActive &&
        !_view.physicalSize.isEmpty &&
        _view.physicalSize == _view.display.size;
    if (!activity && eligible == (_pointerTimer != null)) return;
    _pointerTimer?.cancel();
    _pointerTimer = null;
    if (_hidden) setState(() => _hidden = false);
    if (!eligible) return;
    _pointerTimer = Timer(playbackPointerInactivity, () {
      setState(() => _hidden = true);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _view = View.of(context);
    _syncPointer();
  }

  @override
  void didUpdateWidget(GcPlaybackInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.fullScreenPlaying != oldWidget.fullScreenPlaying) _syncPointer();
  }

  @override
  void didChangeMetrics() => _syncPointer();

  @override
  void didChangeViewFocus(ui.ViewFocusEvent event) {
    if (event.viewId != _view.viewId) return;
    _viewFocused = event.state == ui.ViewFocusState.focused;
    _syncPointer();
  }

  void _lostFocus() {
    if (widget.onDemand == null) return;
    widget.onDemand?.timeline?.cancel();
    _keys.clear();
    _pointers.clear();
    _notify();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _syncPointer();
    if (state != AppLifecycleState.resumed) _lostFocus();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addEarlyKeyEventHandler(_key);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pointerTimer?.cancel();
    FocusManager.instance.removeEarlyKeyEventHandler(_key);
    _focus.dispose();
    super.dispose();
  }

  void _release(int id) {
    _syncPointer(activity: true);
    _pointers.remove(id);
    _notify();
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _focus,
    canRequestFocus: false,
    onFocusChange: (focused) {
      if (!mounted) return;
      _syncPointer();
      if (!focused) _lostFocus();
    },
    child: Listener(
      onPointerDown: (event) {
        _syncPointer(activity: true);
        _pointers.add(event.pointer);
        _notify();
      },
      onPointerUp: (event) => _release(event.pointer),
      onPointerCancel: (event) => _release(event.pointer),
      onPointerMove: (_) => _syncPointer(activity: true),
      onPointerPanZoomStart: (_) => _syncPointer(activity: true),
      onPointerPanZoomUpdate: (_) => _syncPointer(activity: true),
      onPointerPanZoomEnd: (_) => _syncPointer(activity: true),
      onPointerHover: (_) {
        _syncPointer(activity: true);
        _notify();
      },
      onPointerSignal: (_) {
        _syncPointer(activity: true);
        _notify();
      },
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          // Resolve the cursor before the picture and individual controls,
          // while keeping their hover targets and gestures in the hit test.
          Positioned.fill(
            child: MouseRegion(
              opaque: false,
              hitTestBehavior: HitTestBehavior.translucent,
              cursor: _hidden ? SystemMouseCursors.none : MouseCursor.defer,
              onEnter: (_) {
                _inside = true;
                _syncPointer();
              },
              onExit: (_) {
                _inside = false;
                _syncPointer();
              },
            ),
          ),
        ],
      ),
    ),
  );
}
