import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'focus.dart';
import 'foundations.dart';

/// A seek preview never moves the playhead. Only samples from the player
/// advance [position], including after an imprecise or rejected seek.
class GcSeekBar extends StatefulWidget {
  const GcSeekBar({
    super.key,
    required this.position,
    required this.total,
    required this.step,
    required this.onSeek,
  });

  final Duration position;
  final Duration total;
  final Duration step;
  final ValueChanged<Duration> onSeek;

  @override
  State<GcSeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<GcSeekBar> {
  final _focus = FocusNode();
  LogicalKeyboardKey? _held;
  Duration? _preview;
  Duration? _pending;
  Timer? _feedback;

  Duration _clamp(Duration value) => value.isNegative
      ? Duration.zero
      : value > widget.total
      ? widget.total
      : value;

  Duration get _position => _clamp(widget.position);

  // Several short presses may arrive before even the first player sample.
  // Continue from the last request until confirmed or the feedback expires.
  Duration _next(bool forward) {
    final start = (_held == null ? null : _preview) ?? _pending ?? _position;
    return _clamp(forward ? start + widget.step : start - widget.step);
  }

  void _commit(Duration target) {
    _focus.requestFocus();
    if (target == (_pending ?? _position)) return _cancel();
    setState(() {
      _held = null;
      _preview = null;
      _pending = target;
    });
    _feedback?.cancel();
    _feedback = Timer(seekFeedback, () => setState(() => _pending = null));
    widget.onSeek(target);
  }

  void _cancel() {
    _held = null;
    if (_preview != null) setState(() => _preview = null);
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final forward = key == LogicalKeyboardKey.arrowRight;
    if (!forward && key != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    // Commit once on release so a held D-pad does not flood the player.
    if (event is KeyUpEvent) {
      if (key == _held) {
        _held = null;
        if (_preview case final target?) _commit(target);
      }
    } else if (event is KeyDownEvent || key == _held) {
      final target = _next(forward);
      _held = key;
      setState(() => _preview = target);
    }
    return KeyEventResult.handled;
  }

  @override
  void didUpdateWidget(GcSeekBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.total != oldWidget.total) {
      _held = null;
      _preview = null;
      _pending = null;
    }
    if (_pending?.inSeconds == _position.inSeconds) _pending = null;
    if (_pending == null) _feedback?.cancel();
  }

  @override
  void dispose() {
    _feedback?.cancel();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.total <= Duration.zero || widget.step <= Duration.zero) {
      return const SizedBox.shrink();
    }
    final roles = Roles.of(context);
    String clock(Duration time) {
      String pair(int value) =>
          value.toString().padLeft(roles.clockDigits, roles.clockZero);
      final minutes = time.inMinutes.remainder(Duration.minutesPerHour);
      final seconds = time.inSeconds.remainder(Duration.secondsPerMinute);
      final prefix = time.inMinutes < Duration.minutesPerHour
          ? '$minutes'
          : '${time.inHours}:${pair(minutes)}';
      return '$prefix:${pair(seconds)}';
    }

    final target = _preview ?? _pending;
    final total = clock(widget.total);
    String value(Duration time) => '${clock(time)} of $total';
    final label = roles.seekLabel(context);
    final up = _next(true), down = _next(false);
    return FocusRing(
      child: Focus(
        focusNode: _focus,
        onKeyEvent: _key,
        onFocusChange: (focused) {
          if (!focused) _cancel();
        },
        child: Semantics(
          slider: true,
          label: 'Playback position',
          value: value(_position),
          increasedValue: value(up),
          decreasedValue: value(down),
          onIncrease: () => _commit(up),
          onDecrease: () => _commit(down),
          excludeSemantics: true,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: roles.panelInset,
              vertical: roles.controlGap,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  spacing: roles.controlGap,
                  children: [
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(clock(_position), style: label),
                      ),
                    ),
                    if (target != null)
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            'Seek to ${clock(target)}',
                            style: label?.copyWith(color: roles.seekTarget),
                          ),
                        ),
                      ),
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: Text(total, style: label),
                      ),
                    ),
                  ],
                ),
                SizedBox(
                  height: roles.target,
                  width: double.infinity,
                  child: LayoutBuilder(
                    builder: (context, bounds) {
                      Duration at(Offset point) =>
                          _clamp(widget.total * (point.dx / bounds.maxWidth));
                      void preview(Offset point) {
                        if (_held == null) setState(() => _preview = at(point));
                      }

                      return MouseRegion(
                        cursor: SystemMouseCursors.click,
                        onHover: (event) => preview(event.localPosition),
                        onExit: (_) {
                          if (_held == null) _cancel();
                        },
                        child: GestureDetector(
                          key: const ValueKey('seek-track'),
                          behavior: HitTestBehavior.opaque,
                          onTapDown: (event) => preview(event.localPosition),
                          onTapUp: (event) => _commit(at(event.localPosition)),
                          onTapCancel: _cancel,
                          onHorizontalDragStart: (event) =>
                              preview(event.localPosition),
                          onHorizontalDragUpdate: (event) =>
                              preview(event.localPosition),
                          onHorizontalDragEnd: (_) {
                            if (_preview case final target?) _commit(target);
                          },
                          onHorizontalDragCancel: _cancel,
                          child: CustomPaint(
                            painter: _SeekTrack(
                              roles,
                              _position.inMicroseconds /
                                  widget.total.inMicroseconds,
                              target == null
                                  ? null
                                  : target.inMicroseconds /
                                        widget.total.inMicroseconds,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SeekTrack extends CustomPainter {
  const _SeekTrack(this.roles, this.progress, this.target);
  final Roles roles;
  final double progress;
  final double? target;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..strokeWidth = roles.seekTrack
      ..strokeCap = StrokeCap.round;
    final start = size.centerLeft(Offset.zero);
    final end = size.centerRight(Offset.zero);
    final head = Offset(size.width * progress, start.dy);
    canvas.drawLine(start, end, stroke..color = roles.seekRemaining);
    canvas.drawLine(start, head, stroke..color = roles.seekElapsed);
    canvas.drawCircle(
      head,
      roles.playheadRadius,
      Paint()..color = roles.playhead,
    );
    if (target case final preview?) {
      final x = size.width * preview;
      canvas.drawLine(
        Offset(x, start.dy - roles.playheadRadius),
        Offset(x, start.dy + roles.playheadRadius),
        stroke..color = roles.seekTarget,
      );
    }
  }

  @override
  bool shouldRepaint(_SeekTrack oldDelegate) =>
      roles != oldDelegate.roles ||
      progress != oldDelegate.progress ||
      target != oldDelegate.target;
}
