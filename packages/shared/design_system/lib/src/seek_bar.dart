import 'dart:async';

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'controls.dart';
import 'focus.dart';
import 'foundations.dart';

/// A release can finish only its own gesture, even when another input has
/// taken over the timeline in the meantime.
enum GcSeekSource { keyboard, button, system }

/// Owned by one screening, including when its overlay isn't mounted.
/// A proposed time never advances the playhead or a playback checkpoint.
final class GcSeekController extends ChangeNotifier {
  GcSeekController({required this.step, required this.onSeek});

  final Duration step;
  final ValueChanged<Duration> onSeek;
  final focus = FocusNode();
  Duration _position = Duration.zero, _total = Duration.zero;
  Duration? _pending, _preview;
  ({GcSeekSource source, bool forward})? _held;
  Timer? _feedback, _repeat;
  LogicalKeyboardKey? _key;
  int? _pointer, _buttonPointer;
  bool get _enabled => _total > Duration.zero && step > Duration.zero;
  bool get holding => _held != null;
  bool get repeatingActivation => holding && activationKeys.contains(_key);

  Duration _clamp(Duration value) => value.isNegative
      ? Duration.zero
      : value > _total
      ? _total
      : value;

  void report({required Duration position, required Duration total}) {
    if (total != _total) {
      _clear();
      _pending = null;
      _total = total;
    }
    _position = _enabled ? _clamp(position) : Duration.zero;
    if (_pending?.inSeconds == _position.inSeconds) _pending = null;
    if (_pending == null) {
      _feedback?.cancel();
    } else if (_feedback?.isActive != true) {
      _scheduleFeedback();
    }
    notifyListeners();
  }

  /// A stalled stream can resume with a queued pre-seek sample. Keep the
  /// last completed request, but retire any gesture still in progress.
  void buffering() {
    _feedback?.cancel();
    cancel();
  }

  // Several separate taps can arrive before even the first player sample.
  Duration _next(bool forward) {
    final start = (holding ? _preview : null) ?? _pending ?? _position;
    return _clamp(forward ? start + step : start - step);
  }

  void _commit(Duration target) {
    _clear();
    if (target == (_pending ?? _position)) {
      notifyListeners();
      return;
    }
    _pending = target;
    _scheduleFeedback();
    notifyListeners();
    onSeek(target);
  }

  void _scheduleFeedback() {
    _feedback?.cancel();
    _feedback = Timer(seekFeedback, () {
      _pending = null;
      notifyListeners();
    });
  }

  void _clear() {
    _repeat?.cancel();
    _held = null;
    _key = null;
    _pointer = null;
    _buttonPointer = null;
    _preview = null;
  }

  void cancel() {
    if (_preview == null && _pointer == null) return;
    _clear();
    notifyListeners();
  }

  void tap(bool forward) {
    if (!_enabled) return;
    _clear();
    // A discrete remote skip has the same preview and release path.
    begin(GcSeekSource.button, forward);
    end(GcSeekSource.button, forward);
  }

  void begin(GcSeekSource source, bool forward) {
    if (!_enabled || _held == (source: source, forward: forward)) return;
    _clear();
    _held = (source: source, forward: forward);
    _advance(forward);
    // Keyboard and D-pad events advance once per hardware repeat. Only
    // pointer and system holds lack that stream and need their own clock.
    if (source == GcSeekSource.keyboard) return;
    _repeat = Timer(seekHold, () {
      _repeat = Timer.periodic(seekRepeat, (_) => _advance(forward));
      _advance(forward);
    });
  }

  void _advance(bool forward) => _previewAt(_next(forward));

  void _previewAt(Duration value) {
    _preview = value;
    notifyListeners();
  }

  void repeatKey(bool forward) {
    if (_held != (source: GcSeekSource.keyboard, forward: forward)) return;
    _advance(forward);
  }

  void end(GcSeekSource source, bool forward) {
    if (_held == (source: source, forward: forward)) _commit(_preview!);
  }

  @override
  void dispose() {
    _feedback?.cancel();
    _clear();
    _total = Duration.zero;
    focus.dispose();
    super.dispose();
  }
}

extension TimelineKey on KeyEvent {
  void seek(GcSeekController controller, bool forward) {
    const source = GcSeekSource.keyboard;
    if (synthesized) {
      controller.cancel();
    } else if (this is KeyDownEvent) {
      controller.begin(source, forward);
      controller._key = logicalKey;
    } else if (logicalKey != controller._key) {
      return;
    } else if (this is KeyRepeatEvent) {
      controller.repeatKey(forward);
    } else if (this is KeyUpEvent) {
      controller.end(source, forward);
    }
  }
}

/// An accessible skip action. Keep the button's normal tap recognizer so a
/// cancelled pointer or a drag into a scroll view can never commit a seek.
class GcSeekButton extends StatefulWidget {
  const GcSeekButton({
    super.key,
    required this.label,
    required this.controller,
    required this.forward,
  });
  final String label;
  final GcSeekController controller;
  final bool forward;

  @override
  State<GcSeekButton> createState() => _SeekButtonState();
}

class _SeekButtonState extends State<GcSeekButton> {
  int? _pointer;

  void _cancel(int pointer) {
    if (_pointer != pointer) return;
    _pointer = null;
    if (widget.controller._buttonPointer == pointer) widget.controller.cancel();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (!activationKeys.contains(event.logicalKey))
      return KeyEventResult.ignored;
    event.seek(widget.controller, widget.forward);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    onFocusChange: (focused) {
      final controller = widget.controller;
      if (!focused &&
          (controller.repeatingActivation ||
              (_pointer != null && controller._buttonPointer == _pointer))) {
        controller.cancel();
      }
    },
    onKeyEvent: _key,
    child: Listener(
      onPointerDown: (event) {
        if (_pointer != null || event.buttons != kPrimaryButton) return;
        _pointer = event.pointer;
        widget.controller.begin(GcSeekSource.button, widget.forward);
        widget.controller._buttonPointer = event.pointer;
      },
      onPointerCancel: (event) => _cancel(event.pointer),
      onPointerUp: (event) {
        // Let the tap recognizer win first. A rejected tap has no onPressed.
        scheduleMicrotask(() {
          if (mounted) _cancel(event.pointer);
        });
      },
      child: GcButton(
        label: widget.label,
        onPressed: () {
          if (_pointer == null) {
            widget.controller.tap(widget.forward);
          } else {
            final pointer = _pointer;
            _pointer = null;
            if (widget.controller._buttonPointer == pointer) {
              widget.controller.end(GcSeekSource.button, widget.forward);
            }
          }
        },
      ),
    ),
  );
}

const activationKeys = [
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.space,
  LogicalKeyboardKey.select,
];

class GcSeekBar extends StatefulWidget {
  const GcSeekBar({super.key, required this.controller});
  final GcSeekController controller;

  @override
  State<GcSeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<GcSeekBar> {
  GcSeekController get _seek => widget.controller;

  void _commit(Duration target) {
    if (!_seek._enabled) return;
    _seek.focus.requestFocus();
    _seek._commit(target);
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final forward = key == LogicalKeyboardKey.arrowRight;
    if (!forward && key != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    event.seek(_seek, forward);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _seek,
    builder: (context, _) => _timeline(context),
  );

  Widget _timeline(BuildContext context) {
    if (!_seek._enabled) return const SizedBox.shrink();
    final position = _seek._position;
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

    final target = _seek._preview ?? _seek._pending;
    final total = clock(_seek._total);
    String value(Duration time) => '${clock(time)} of $total';
    final label = roles.seekLabel(context);
    final up = _seek._next(true), down = _seek._next(false);
    return FocusRing(
      child: Focus(
        focusNode: _seek.focus,
        onKeyEvent: _key,
        onFocusChange: (focused) {
          if (!focused) _seek.cancel();
        },
        child: Semantics(
          slider: true,
          label: 'Playback position',
          value: value(position),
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
                        child: Text(clock(position), style: label),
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
                      Duration at(Offset point) => _seek._clamp(
                        _seek._total * (point.dx / bounds.maxWidth),
                      );
                      void preview(Offset point) {
                        if (!_seek.holding && _seek._pointer != null) {
                          _seek._previewAt(at(point));
                        }
                      }

                      return MouseRegion(
                        cursor: SystemMouseCursors.click,
                        onHover: (event) {
                          if (!_seek.holding)
                            _seek._previewAt(at(event.localPosition));
                        },
                        onExit: (_) {
                          if (!_seek.holding && _seek._pointer == null)
                            _seek.cancel();
                        },
                        child: Listener(
                          onPointerDown: (event) {
                            if (_seek._pointer != null ||
                                event.buttons != kPrimaryButton)
                              return;
                            _seek.cancel();
                            _seek._pointer = event.pointer;
                          },
                          onPointerCancel: (event) {
                            if (_seek._pointer == event.pointer) _seek.cancel();
                          },
                          onPointerUp: (event) {
                            scheduleMicrotask(() {
                              if (mounted && _seek._pointer == event.pointer)
                                _seek.cancel();
                            });
                          },
                          child: GestureDetector(
                            key: const ValueKey('seek-track'),
                            behavior: HitTestBehavior.opaque,
                            onTapDown: (event) => preview(event.localPosition),
                            onTapUp: (event) {
                              if (_seek._pointer != null)
                                _commit(at(event.localPosition));
                            },
                            onHorizontalDragStart: (event) =>
                                preview(event.localPosition),
                            onHorizontalDragUpdate: (event) =>
                                preview(event.localPosition),
                            onHorizontalDragEnd: (_) {
                              if (_seek._pointer != null &&
                                  _seek._preview != null) {
                                _commit(_seek._preview!);
                              }
                            },
                            child: CustomPaint(
                              painter: _SeekTrack(
                                roles,
                                position.inMicroseconds /
                                    _seek._total.inMicroseconds,
                                target == null
                                    ? null
                                    : target.inMicroseconds /
                                          _seek._total.inMicroseconds,
                              ),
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
