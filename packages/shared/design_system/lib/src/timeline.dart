import 'dart:async';

import 'package:flutter/gestures.dart'
    show
        PointerDeviceKind,
        PointerScrollEvent,
        PointerSignalEvent,
        GestureBinding;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'controls.dart';
import 'focus.dart';
import 'foundations.dart';
import 'navigation.dart';
import 'video.dart';

/// One bounded read per viewport. Overflow scrolling remains available
/// for detailed text and exceptional status or retry messages.
class GcGuideViewport extends StatelessWidget {
  const GcGuideViewport({super.key, required this.child, this.status});
  final Widget? status;
  final Widget child;
  static int capacityOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Capacity>()!.rows;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      primary: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Capacity(Roles.of(context).guideRows(context, box), child),
          if (status case final message?) message,
        ],
      ),
    ),
  );
}

class _Capacity extends InheritedWidget {
  const _Capacity(this.rows, Widget child) : super(child: child);
  final int rows;
  @override
  bool updateShouldNotify(_Capacity oldWidget) => oldWidget.rows != rows;
}

/// A clipped time interval. The original programme times are separate
/// detail content. Consumers never calculate pixels or choose colours.
final class GcTimeCell {
  const GcTimeCell({
    this.key,
    required this.from,
    required this.until,
    required this.title,
    required this.selected,
    required this.choose,
    required this.unscheduled,
    this.description,
    this.synopsis,
  });
  final Key? key;
  final DateTime from, until;
  final String title;
  final String? description, synopsis;
  final bool selected, unscheduled;
  final VoidCallback choose;
}

final class GcTimeRow {
  const GcTimeRow({
    this.key,
    required this.label,
    required this.cells,
    this.logo,
    this.quality,
    this.playing = false,
  });

  /// Channel identity within one publication and access generation.
  final Key? key;
  final String label;
  final String? quality;
  final bool playing;
  final Uint8List? logo;
  final List<GcTimeCell> cells;
}

/// One keyboard stop for the grid. Down stays on the last channel.
class GcTimeline extends StatefulWidget {
  const GcTimeline({
    super.key,
    required this.rows,
    required this.start,
    required this.end,
    required this.now,
    required this.focusNode,
    required this.earlier,
    required this.later,
    required this.up,
    required this.down,
    required this.activate,
    required this.description,
    this.synopsis,
    this.preview,
    this.openPreview,
    this.favourite,
    this.returnToNow,
    this.shortBack,
    this.canMoveEarlier,
    this.details,
    this.detailsPanel,
    this.notice,
    this.retryGuide,
    this.channelGroup,
  });
  final List<GcTimeRow> rows;
  final DateTime start, end, now;
  final FocusNode focusNode;
  final VoidCallback earlier, later, activate;
  final VoidCallback? up, down;
  final bool Function()? canMoveEarlier;
  final String description;
  final String? synopsis;
  final GcVideoSurface? preview;
  final ({Key key, VoidCallback open})? openPreview;
  final Widget? favourite;
  final VoidCallback? returnToNow, shortBack, details;
  final String? notice;
  final VoidCallback? retryGuide;
  final ({Key key, String label, bool returning, VoidCallback open})?
  channelGroup;
  final Widget? detailsPanel;
  @override
  State<GcTimeline> createState() => _TimeState();
}

class _TimeState extends State<GcTimeline> with WidgetsBindingObserver {
  bool _focused = false;
  GcTimeCell? _hovered;
  final _selected = GlobalKey();
  final _favourite = FocusNode();
  final _retry = FocusNode();
  final _group = FocusNode();

  Timer? _backTimer;
  GuideBackButton? _backKey;
  bool _held = false;
  VoidCallback? _removeGroupHandler;
  FocusNode? _owner;
  Key? _previewKey;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _cancelBack();
  }

  void _checkOwner() {
    if (_owner?.hasPrimaryFocus != true) _cancelBack();
  }

  void _cancelBack() {
    _owner?.removeListener(_checkOwner);
    _owner = null;
    _previewKey = null;
    _backTimer?.cancel();
    _backTimer = null;
    _backKey = null;
    _held = false;
  }

  void _earlier() {
    if (!widget.focusNode.hasPrimaryFocus || widget.detailsPanel != null) {
      _cancelBack();
      return;
    }
    _held = true;
    // Keep the key consumed at the boundary so release cannot become a tap.
    if (widget.canMoveEarlier?.call() == false) return;
    widget.earlier();
    _backTimer = Timer(guideBackRepeat, _earlier);
  }

  bool _groupBack(GuideBackButton button, GuidePress press) {
    if (widget.preview == null ||
        widget.openPreview == null ||
        widget.detailsPanel != null)
      return false;
    final back = context.findAncestorWidgetOfExactType<GcBack>()?.onBack;
    if (back == null) return false;
    _back(button, press, back);
    return true;
  }

  void _expand() {
    final action = widget.openPreview;
    if (_owner?.hasPrimaryFocus != true ||
        widget.detailsPanel != null ||
        widget.preview == null ||
        action == null ||
        action.key != _previewKey) {
      _cancelBack();
      return;
    }
    _held = true;
    action.open();
  }

  void _back(
    GuideBackButton button,
    GuidePress press,
    VoidCallback? shortBack,
  ) {
    // Only a fresh down starts the deadline. Hardware repeats must never
    // accelerate the cadence or turn a cancelled hold into a new press.
    if (press == GuidePress.down && _backKey == null) {
      _backKey = button;
      if (button != GuideBackButton.left && widget.preview != null) {
        _previewKey = widget.openPreview?.key;
      }
      if (_previewKey != null) {
        _owner = FocusManager.instance.primaryFocus;
        _owner?.addListener(_checkOwner);
      }
      _backTimer = Timer(
        guideBackHold,
        _previewKey == null ? _earlier : _expand,
      );
    } else if ((press == GuidePress.up || press == GuidePress.cancel) &&
        _backKey == button) {
      final short = !_held && press == GuidePress.up;
      _cancelBack();
      if (short) shortBack?.call();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _removeGroupHandler?.call();
    _cancelBack();
    _favourite.dispose();
    _retry.dispose();
    _group.dispose();
    super.dispose();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.focusNode.hasFocus) return;
      context.findRenderObject()?.showOnScreen();
      _selected.currentContext?.findRenderObject()?.showOnScreen();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.of(context);
    _removeGroupHandler?.call();
    _removeGroupHandler = context.listenForGuideBack(_groupBack);
    if (ModalRoute.isCurrentOf(context) == false) _cancelBack();
    if (_focused) _reveal();
  }

  @override
  void didUpdateWidget(GcTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Resolve the pointer against the latest visible data. Logo or clock
    // updates can rebuild a cell without a pointer exit. A relock or group
    // change invalidates the cell key and must drop the old details.
    if (_hovered case final previous?) {
      _hovered = previous.key == null
          ? null
          : widget.rows
                .expand((row) => row.cells)
                .where((cell) => cell.key == previous.key && !cell.selected)
                .firstOrNull;
    }
    if (widget.focusNode != oldWidget.focusNode ||
        widget.detailsPanel != null ||
        (_previewKey != null &&
            (widget.preview == null ||
                widget.openPreview?.key != _previewKey))) {
      _cancelBack();
    }
    if (_focused) _reveal();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (_hovered != null) setState(() => _hovered = null);
    final button = event.guideButton;
    if (node.hasPrimaryFocus && widget.shortBack != null && button != null) {
      _back(button, event.guidePress, widget.shortBack);
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    // The header action is inside the grid's focus bounds. Directional
    // traversal alone cannot reliably get back to the selected programme.
    if ((_favourite.hasFocus || _retry.hasFocus || _group.hasFocus) &&
        key == LogicalKeyboardKey.arrowDown) {
      node.requestFocus();
      return KeyEventResult.handled;
    }
    if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowUp &&
        widget.up == null &&
        widget.detailsPanel == null &&
        (widget.retryGuide != null || widget.channelGroup != null)) {
      if (event is KeyDownEvent)
        (widget.retryGuide != null ? _retry : _group).requestFocus();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown && widget.down == null ||
        key == LogicalKeyboardKey.arrowUp && widget.up == null) {
      return KeyEventResult.handled;
    }
    final action =
        key == LogicalKeyboardKey.home || key == LogicalKeyboardKey.keyN
        ? widget.returnToNow
        : key == LogicalKeyboardKey.info || key == LogicalKeyboardKey.keyI
        ? widget.details
        : key == LogicalKeyboardKey.arrowLeft
        ? widget.earlier
        : key == LogicalKeyboardKey.arrowRight
        ? widget.later
        : key == LogicalKeyboardKey.arrowUp
        ? widget.up
        : key == LogicalKeyboardKey.arrowDown
        ? widget.down
        : event is KeyDownEvent &&
              [
                LogicalKeyboardKey.enter,
                LogicalKeyboardKey.select,
                LogicalKeyboardKey.space,
              ].contains(key)
        ? widget.activate
        : null;
    if (action == null) return KeyEventResult.ignored;
    action();
    return KeyEventResult.handled;
  }

  void _scroll(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final delta = event.scrollDelta;
    final action = delta.dx.abs() > delta.dy.abs()
        ? (delta.dx.isNegative ? widget.earlier : widget.later)
        : (delta.dy.isNegative ? widget.up : widget.down);
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      // Own both ends of the timeline, including residual wheel momentum.
      event.respond(allowPlatformDefault: false);
      // Changing channels would replace the keyed action under focus.
      if (!_favourite.hasFocus && !_group.hasFocus) action?.call();
    });
  }

  double _drag = browse.first.toDouble();

  void _pan(double delta, bool horizontal) {
    if (_favourite.hasFocus || _group.hasFocus) return;
    final threshold = Roles.of(context).timelineRow(context);
    _drag += delta;
    while (_drag.abs() >= threshold) {
      final forward = _drag.isNegative;
      _drag += forward ? threshold : -threshold;
      final action = horizontal
          ? (forward ? widget.later : widget.earlier)
          : (forward ? widget.down : widget.up);
      if (action == null) {
        _drag = browse.first.toDouble();
        break;
      }
      action();
    }
  }

  Widget _gestures(Widget child) => Listener(
    onPointerSignal: _scroll,
    child: GestureDetector(
      supportedDevices: const {PointerDeviceKind.trackpad},
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: (_) => _drag = browse.first.toDouble(),
      onHorizontalDragStart: (_) => _drag = browse.first.toDouble(),
      onVerticalDragUpdate: (details) => _pan(details.delta.dy, false),
      onHorizontalDragUpdate: (details) => _pan(details.delta.dx, true),
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    final font = Theme.of(context).textTheme;
    final span = widget.end.difference(widget.start).inMicroseconds;
    double share(DateTime at) =>
        at.difference(widget.start).inMicroseconds / span;
    final nowVisible =
        !widget.now.isBefore(widget.start) && widget.now.isBefore(widget.end);
    String stamp(DateTime time) {
      final local = time.toLocal();
      return '${local.hour.toString().padLeft(roles.clockDigits, roles.clockZero)}:${local.minute.toString().padLeft(roles.clockDigits, roles.clockZero)}';
    }

    Widget logo(GcTimeRow row) {
      // Keep the logo lane fixed, including at enlarged text sizes.
      Widget marker(double extent) => Icon(
        Icons.play_circle,
        semanticLabel: 'Now playing',
        size: extent,
        color: scheme.tertiary,
      );
      final bytes = row.logo;
      if (bytes == null && row.playing) return marker(roles.symbolExtent);
      final fallback = Icon(
        Icons.live_tv,
        size: roles.symbolExtent,
        color: roles.muted,
      );
      if (bytes == null) return fallback;
      final image = Image(
        image: ResizeImage(
          MemoryImage(bytes),
          width: roles.logoPixels,
          height: roles.logoPixels,
          policy: ResizeImagePolicy.fit,
        ),
        fit: BoxFit.contain,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => fallback,
      );
      if (!row.playing) return image;
      return Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          image,
          PositionedDirectional(
            end: -roles.metadataGap,
            top: -roles.metadataGap,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.onTertiary,
              ),
              child: marker(roles.timelineBadge),
            ),
          ),
        ],
      );
    }

    return Semantics(
      label: widget.description,
      liveRegion: _focused,
      onTap: widget.detailsPanel == null ? widget.activate : null,
      child: Focus(
        focusNode: widget.focusNode,
        canRequestFocus: widget.detailsPanel == null && widget.rows.isNotEmpty,
        onKeyEvent: widget.detailsPanel == null ? _key : null,
        onFocusChange: (focus) {
          setState(() => _focused = widget.focusNode.hasPrimaryFocus);
          if (!_focused) _cancelBack();
          if (_focused) _reveal();
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, box) {
                final width = roles.guidePreviewWidth(box.maxWidth);
                return Padding(
                  padding: EdgeInsets.only(bottom: roles.controlGap),
                  child: SizedBox(
                    height: width / roles.videoRatio,
                    child: Row(
                      spacing: roles.controlGap,
                      children: [
                        AspectRatio(
                          aspectRatio: roles.videoRatio,
                          child: Material(
                            color: widget.preview == null
                                ? scheme.surfaceContainerHighest
                                : roles.scrim,
                            borderRadius: BorderRadius.all(roles.corner),
                            clipBehavior: Clip.antiAlias,
                            child: widget.preview != null
                                ? Semantics(
                                    label: widget.openPreview == null
                                        ? null
                                        : 'Expand live preview',
                                    button: widget.openPreview != null,
                                    child: GestureDetector(
                                      // A replacement tune must discard any
                                      // pointer still held on its predecessor.
                                      key: widget.openPreview?.key,
                                      behavior: HitTestBehavior.opaque,
                                      onTap: widget.openPreview?.open,
                                      child: ExcludeFocus(
                                        child: IgnorePointer(
                                          // The preview changes every video frame.
                                          // Keep its paints local to the surface.
                                          child: RepaintBoundary(
                                            child: Builder(
                                              builder: widget.preview!,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  )
                                : FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          Icons.live_tv,
                                          color: roles.muted,
                                          size: roles.symbolExtent,
                                        ),
                                        Text(
                                          'Preview unavailable',
                                          style: font.labelMedium,
                                        ),
                                      ],
                                    ),
                                  ),
                          ),
                        ),
                        Expanded(
                          child: widget.detailsPanel != null
                              ? Text(
                                  'Programme details',
                                  style: font.titleLarge,
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: roles.summaryLines,
                                )
                              : GestureDetector(
                                  onTap: widget.details,
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          _hovered?.description ??
                                              widget.description,
                                          style: font.titleMedium,
                                          maxLines: roles.summaryLines,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      if (widget.notice case final notice?)
                                        Flexible(
                                          child: Semantics(
                                            liveRegion: true,
                                            child: Text(
                                              notice,
                                              style: font.bodyMedium?.copyWith(
                                                color: scheme.tertiary,
                                              ),
                                              maxLines: roles.summaryLines,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ),
                                      if ((_hovered == null
                                              ? widget.synopsis
                                              : _hovered?.synopsis)
                                          case final synopsis?)
                                        Flexible(
                                          child: Text(
                                            synopsis,
                                            style: font.bodyMedium?.copyWith(
                                              color: roles.muted,
                                            ),
                                            maxLines: roles.summaryLines,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                        ),
                        if (widget.detailsPanel == null &&
                            widget.retryGuide != null)
                          IntrinsicWidth(
                            child: GcButton(
                              label: 'Retry guide',
                              focusNode: _retry,
                              onPressed: () {
                                widget.focusNode.requestFocus();
                                widget.retryGuide?.call();
                              },
                            ),
                          ),
                        if (widget.channelGroup case final action?
                            when widget.detailsPanel == null)
                          FocusRing(
                            child: IconButton.filledTonal(
                              key: action.key,
                              style: IconButton.styleFrom(
                                minimumSize: Size.square(roles.target),
                                backgroundColor: scheme.surfaceContainerHighest,
                                foregroundColor: scheme.onSurface,
                              ),
                              focusNode: _group,
                              tooltip: action.label,
                              onPressed: action.open,
                              icon: Icon(
                                action.returning
                                    ? Icons.undo
                                    : Icons.format_list_bulleted,
                              ),
                            ),
                          ),
                        if (widget.detailsPanel == null &&
                            widget.favourite != null)
                          Focus(
                            canRequestFocus: false,
                            focusNode: _favourite,
                            child: widget.favourite!,
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
            if (widget.detailsPanel case final details?)
              details
            else
              _gestures(
                LayoutBuilder(
                  builder: (context, box) {
                    final narrow = roles.stackSections(context, box.maxWidth);
                    final lane = roles.timelineLabel(box.maxWidth, narrow);
                    final track = box.maxWidth - lane;
                    final height = roles.timelineRow(context);
                    final labels = roles.timelineTicks(narrow);
                    Widget row(GcTimeRow row) {
                      final active = row.cells.any((cell) => cell.selected);
                      return SizedBox(
                        height: height,
                        child: Row(
                          children: [
                            SizedBox(
                              width: lane,
                              child: Padding(
                                padding: EdgeInsetsDirectional.only(
                                  end: roles.iconGap,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      spacing: roles.iconGap,
                                      children: [
                                        SizedBox.square(
                                          dimension: roles.symbolExtent,
                                          child: logo(row),
                                        ),
                                        Expanded(
                                          child: Text(
                                            row.label,
                                            style: font.titleSmall?.copyWith(
                                              color: active
                                                  ? roles.focus
                                                  : scheme.onSurface,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                            maxLines: row.quality == null
                                                ? roles.timelineLines
                                                : roles.timelineSingleLine,
                                          ),
                                        ),
                                      ],
                                    ),
                                    // Share the full channel lane with the logo and title.
                                    // Paging never moves the time axis.
                                    if (row.quality case final quality?)
                                      Text(
                                        quality,
                                        style:
                                            (roles.tv
                                                    ? font.bodyMedium
                                                    : font.bodySmall)
                                                ?.copyWith(color: roles.muted),
                                        maxLines: roles.timelineSingleLine,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            Expanded(
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  for (final cell in row.cells)
                                    PositionedDirectional(
                                      start: share(cell.from) * track,
                                      width:
                                          cell.until
                                              .difference(cell.from)
                                              .inMicroseconds /
                                          span *
                                          track,
                                      top: roles.timelineInset,
                                      bottom: roles.timelineInset,
                                      child: Padding(
                                        padding: EdgeInsetsDirectional.only(
                                          end: roles.ringInset,
                                        ),
                                        child: Material(
                                          key: cell.selected ? _selected : null,
                                          color: cell.selected
                                              ? roles.selected
                                              : cell.unscheduled
                                              ? scheme.surfaceContainerLow
                                              : scheme.surfaceContainerHigh,
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.all(
                                              roles.corner,
                                            ),
                                            side: cell.selected && _focused
                                                ? BorderSide(
                                                    color: roles.focus,
                                                    width: roles.outline,
                                                  )
                                                : BorderSide.none,
                                          ),
                                          clipBehavior: Clip.antiAlias,
                                          child: InkWell(
                                            // The selection highlight can move while a pointer is down.
                                            // Never carry that gesture onto the replacement cell.
                                            key: cell.key,
                                            onHover: (inside) {
                                              if (cell.description == null ||
                                                  cell.selected)
                                                return;
                                              if (inside || _hovered == cell) {
                                                setState(
                                                  () => _hovered = inside
                                                      ? cell
                                                      : null,
                                                );
                                              }
                                            },
                                            onLongPress: cell.selected
                                                ? widget.details
                                                : null,
                                            canRequestFocus: false,
                                            onTap: () {
                                              widget.focusNode.requestFocus();
                                              if (cell.selected) {
                                                widget.activate();
                                              } else {
                                                cell.choose();
                                              }
                                            },
                                            child: Padding(
                                              padding: EdgeInsets.symmetric(
                                                horizontal: roles.controlGap,
                                              ),
                                              child: Align(
                                                alignment: AlignmentDirectional
                                                    .centerStart,
                                                child: Text(
                                                  cell.title,
                                                  maxLines: roles.timelineLines,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: font.bodyMedium
                                                      ?.copyWith(
                                                        color: cell.unscheduled
                                                            ? roles.muted
                                                            : scheme.onSurface,
                                                      ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    }

                    return Stack(
                      children: [
                        Column(
                          children: [
                            SizedBox(
                              height: roles.target,
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: lane,
                                    child: Text(
                                      'Channel',
                                      style: font.labelLarge,
                                    ),
                                  ),
                                  for (final index in Iterable<int>.generate(
                                    labels,
                                  ))
                                    Expanded(
                                      child: Text(
                                        stamp(
                                          widget.start.add(
                                            widget.end.difference(
                                                  widget.start,
                                                ) *
                                                index ~/
                                                labels,
                                          ),
                                        ),
                                        style: font.labelLarge?.copyWith(
                                          color: roles.muted,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            // A scroll can move a retained row without
                            // repainting its unchanged labels and cells.
                            for (final channel in widget.rows)
                              RepaintBoundary(
                                key: channel.key,
                                child: row(channel),
                              ),
                          ],
                        ),
                        if (nowVisible)
                          PositionedDirectional(
                            start: lane + share(widget.now) * track,
                            top: roles.target - roles.controlGap,
                            bottom: roles.timelineInset,
                            width: roles.outline,
                            child: IgnorePointer(
                              child: ColoredBox(color: scheme.tertiary),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A short row of commands that can wrap when type is enlarged.
class GcGuideActions extends StatelessWidget {
  const GcGuideActions({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => ListFocus.row(
    child: Wrap(
      spacing: Roles.of(context).controlGap,
      runSpacing: Roles.of(context).controlGap,
      children: [for (final child in children) IntrinsicWidth(child: child)],
    ),
  );
}
