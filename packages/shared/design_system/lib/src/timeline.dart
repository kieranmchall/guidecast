import 'package:flutter/gestures.dart'
    show PointerScrollEvent, PointerSignalEvent, GestureBinding;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'foundations.dart';

/// A bounded guide with optional status messages below its controls.
class GcScrollablePane extends StatelessWidget {
  const GcScrollablePane({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) =>
      SingleChildScrollView(primary: false, child: child);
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
  });
  final Key? key;
  final DateTime from, until;
  final String title;
  final bool selected, unscheduled;
  final VoidCallback choose;
}

final class GcTimeRow {
  const GcTimeRow({required this.label, required this.cells, this.logo});
  final String label;
  final Uint8List? logo;
  final List<GcTimeCell> cells;
}

/// One keyboard stop for the grid. At the first and last available channels
/// vertical traversal returns to the surrounding page controls.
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
  });
  final List<GcTimeRow> rows;
  final DateTime start, end, now;
  final FocusNode focusNode;
  final VoidCallback earlier, later, activate;
  final VoidCallback? up, down;
  final String description;
  @override
  State<GcTimeline> createState() => _TimeState();
}

class _TimeState extends State<GcTimeline> {
  bool _focused = false;
  final _selected = GlobalKey();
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
    if (_focused) _reveal();
  }

  @override
  void didUpdateWidget(GcTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_focused) _reveal();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final action = key == LogicalKeyboardKey.arrowLeft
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
    if (action == null) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      widget.focusNode.requestFocus();
      action();
    });
  }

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
      final fallback = Icon(
        Icons.live_tv,
        size: roles.symbolExtent,
        color: roles.muted,
      );
      final bytes = row.logo;
      if (bytes == null) return fallback;
      return Image.memory(
        bytes,
        width: roles.brandExtent,
        height: roles.brandExtent,
        cacheWidth: roles.logoPixels,
        fit: BoxFit.contain,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => fallback,
      );
    }

    return Semantics(
      label: widget.description,
      liveRegion: _focused,
      onTap: widget.activate,
      child: Focus(
        focusNode: widget.focusNode,
        onKeyEvent: _key,
        onFocusChange: (focus) {
          setState(() => _focused = focus);
          if (focus) _reveal();
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: roles.cardGap,
          children: [
            LayoutBuilder(
              builder: (context, box) {
                final preview = SizedBox(
                  width: roles.previewWidth,
                  child: AspectRatio(
                    aspectRatio: roles.videoRatio,
                    child: Material(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.all(roles.corner),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.live_tv,
                              color: roles.muted,
                              size: roles.symbolExtent,
                            ),
                            Text(
                              'Preview unavailable',
                              style: font.labelMedium,
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
                final summary = Text(
                  widget.description,
                  style: font.titleMedium,
                );
                return box.maxWidth < roles.previewWidth + roles.summaryWidth
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [preview, summary],
                      )
                    : Row(
                        spacing: roles.cardGap,
                        children: [
                          preview,
                          Expanded(child: summary),
                        ],
                      );
              },
            ),
            Listener(
              onPointerSignal: _scroll,
              child: LayoutBuilder(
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
                              child: Row(
                                spacing: roles.iconGap,
                                children: [
                                  if (lane >=
                                      roles.brandExtent + roles.artExtent)
                                    logo(row),
                                  Expanded(
                                    child: Text(
                                      row.label,
                                      style: font.titleSmall?.copyWith(
                                        color: active
                                            ? roles.focus
                                            : scheme.onSurface,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                      maxLines: roles.timelineLines,
                                    ),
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
                                                overflow: TextOverflow.ellipsis,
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
                                          widget.end.difference(widget.start) *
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
                          for (final channel in widget.rows) row(channel),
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
  Widget build(BuildContext context) => Wrap(
    spacing: Roles.of(context).controlGap,
    runSpacing: Roles.of(context).controlGap,
    children: [for (final child in children) IntrinsicWidth(child: child)],
  );
}
