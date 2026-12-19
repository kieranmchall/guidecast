import 'package:flutter/gestures.dart' show GestureBinding, PointerScrollEvent;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'foundations.dart';

/// A menu can replace keyed actions while keeping their focus handles.
/// Only these actions need to recover an existing focus after attachment.
class _RetainActionFocus extends InheritedWidget {
  const _RetainActionFocus({required super.child});

  @override
  bool updateShouldNotify(_RetainActionFocus oldWidget) => false;
}

/// Paint the ring over the edge so focusing never changes layout. A second,
/// dark stroke keeps it legible against light buttons and bright video.
class FocusRing extends StatefulWidget {
  const FocusRing({super.key, required this.child});
  final Widget child;

  static Widget retainActionFocus(Widget menu) =>
      _RetainActionFocus(child: menu);

  @override
  State<FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<FocusRing> {
  FocusNode? _observer;
  bool focused = false;

  @override
  void initState() {
    super.initState();
    // A keyed replacement can adopt the primary focus without generating
    // another focus event. Check the actual subtree once after attachment.
    if (context.getInheritedWidgetOfExactType<_RetainActionFocus>() == null)
      return;
    final observer = _observer = FocusNode(canRequestFocus: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _changed(observer.hasFocus);
    });
  }

  @override
  void dispose() {
    _observer?.dispose();
    super.dispose();
  }

  void _changed(bool value) {
    if (focused == value) return;
    setState(() => focused = value);
    _reveal();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A resize, safe-area change or larger type can move a focused control
    // without a new traversal event. Reveal its whole ring after layout.
    MediaQuery.of(context);
    _reveal();
  }

  @override
  void didUpdateWidget(FocusRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Content before the focused action can grow without changing the window.
    _reveal();
  }

  void _reveal() {
    if (!focused) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && focused) context.findRenderObject()?.showOnScreen();
    });
  }

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    BoxDecoration ring(Color color, double width) => BoxDecoration(
      borderRadius: BorderRadius.all(roles.corner),
      border: focused ? Border.all(color: color, width: width) : null,
    );
    return Focus(
      focusNode: _observer,
      canRequestFocus: false,
      onFocusChange: _changed,
      child: AnimatedContainer(
        duration: roles.motion(context),
        foregroundDecoration: ring(roles.focus, roles.outline),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ring(roles.scrim, roles.ringInset),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Schedule work after the next layout, even when playback is paused.
abstract final class GcFrame {
  static void afterLayout(void Function() action) {
    WidgetsBinding.instance.addPostFrameCallback((_) => action());
    WidgetsBinding.instance.ensureVisualUpdate();
  }
}

/// After a state change the target control may still be disabled until
/// Flutter has built its next frame.
abstract final class GcFocus {
  /// Allow a separate Up press at the top of a page menu to reach its tab.
  static Widget pageMenu({required FocusNode tab, required Widget child}) =>
      ListFocus.column(upToTab: tab, child: child);

  /// Down from the active tab enters the menu's first action even when
  /// another column is closer to the tab on screen.
  static Widget menuHeader({
    required FocusNode tab,
    required FocusNode? firstAction,
    required Widget child,
  }) => Focus(
    canRequestFocus: false,
    onKeyEvent: (_, event) {
      if (event is! KeyDownEvent ||
          event.logicalKey != LogicalKeyboardKey.arrowDown ||
          !tab.hasPrimaryFocus ||
          firstAction?.context == null ||
          !firstAction!.canRequestFocus) {
        return KeyEventResult.ignored;
      }
      firstAction.requestFocus();
      firstAction.context?.findRenderObject()?.showOnScreen();
      return KeyEventResult.handled;
    },
    child: child,
  );

  /// Recheck any transient condition immediately before dispatching focus.
  static void afterLayout(FocusNode node, {bool Function()? when}) {
    GcFrame.afterLayout(() {
      final target = node.context;
      if (target != null &&
          target.mounted &&
          node.canRequestFocus &&
          (when?.call() ?? true)) {
        node.requestFocus();
        target.findRenderObject()?.showOnScreen();
      }
    });
  }
}

/// A row or column owns its axis, including repeats. Flutter's global
/// directional search can otherwise choose a control in another pane when
/// the nearest item is missing. Search just the current run of a Wrap, or
/// the visible and cached neighbours in a lazy list.
class ListFocus extends StatelessWidget {
  const ListFocus.row({super.key, required this.child})
    : _horizontal = true,
      upToTab = null,
      downToAction = false,
      formActions = false;
  const ListFocus.column({
    super.key,
    required this.child,
    this.upToTab,
    this.formActions = false,
    this.downToAction = false,
  }) : _horizontal = false;
  final bool _horizontal;
  final FocusNode? upToTab;
  final bool formActions;
  final bool downToAction;
  final Widget child;

  // A picker in a full-width form has its secondary actions stacked
  // underneath it. Right can reach these from any row.
  KeyEventResult _actions(FocusNode list) {
    final form = list.parent;
    if (form == null) return KeyEventResult.ignored;
    final bounds = list.rect;
    final siblings = form.traversalDescendants.where(
      (node) => !node.ancestors.contains(list),
    );
    // Prefer a real neighbouring column over the stacked fallback.
    if (siblings.any((node) => node.rect.center.dx >= bounds.right)) {
      return KeyEventResult.ignored;
    }
    // A page control can be inserted before an already attached field.
    // Focus tree attachment order is not necessarily screen order.
    FocusNode? action;
    for (final node in siblings) {
      final rect = node.rect;
      if (rect.top < bounds.bottom) continue;
      if (action == null ||
          rect.top < action.rect.top ||
          rect.top == action.rect.top && rect.left < action.rect.left) {
        action = node;
      }
    }
    if (action == null) return KeyEventResult.ignored;
    action.requestFocus();
    action.context?.findRenderObject()?.showOnScreen();
    return KeyEventResult.handled;
  }

  KeyEventResult _move(FocusNode list, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (formActions && key == LogicalKeyboardKey.arrowRight) {
      return _actions(list);
    }
    final backward = switch ((_horizontal, key)) {
      (true, LogicalKeyboardKey.arrowLeft) ||
      (false, LogicalKeyboardKey.arrowUp) => true,
      (true, LogicalKeyboardKey.arrowRight) ||
      (false, LogicalKeyboardKey.arrowDown) => false,
      _ => null,
    };
    if (backward == null) return KeyEventResult.ignored;
    final current = FocusManager.instance.primaryFocus;
    if (current == null) return KeyEventResult.ignored;
    final from = current.rect;
    FocusNode? target;
    var nearest = double.infinity;
    for (final node in list.traversalDescendants) {
      if (node.hasFocus) continue;
      final to = node.rect;
      final sameLine = _horizontal
          ? to.bottom > from.top && to.top < from.bottom
          : to.right > from.left && to.left < from.right;
      if (!sameLine) continue;
      final distance = _horizontal
          ? to.center.dx - from.center.dx
          : to.center.dy - from.center.dy;
      if (distance.isNegative == backward && distance.abs() < nearest) {
        nearest = distance.abs();
        target = node;
      }
    }
    if (target != null) {
      target.requestFocus();
      target.context?.findRenderObject()?.showOnScreen();
    } else if (backward && event is KeyDownEvent && upToTab != null) {
      final tab = upToTab!;
      final header = tab.context;
      if (header != null && tab.canRequestFocus) {
        tab.requestFocus();
        // Reveal the whole header, including any rows above the active tab.
        final page = Scrollable.maybeOf(header, axis: Axis.vertical)?.position;
        if (page != null) page.jumpTo(page.minScrollExtent);
      }
    } else if (formActions &&
        downToAction &&
        !backward &&
        event is KeyDownEvent) {
      // A held key still stops on the last choice. Only a separate press
      // can move to the action directly below the picker.
      _actions(list);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) =>
      Focus(canRequestFocus: false, onKeyEvent: _move, child: child);
}

/// The inner Scrollable registers first while it can move. At the edge,
/// absorb same-axis wheel momentum before an ancestor can claim it.
/// Keep the drag recognizer even for a short list so trackpad gestures
/// cannot bounce the content or start dragging a surrounding viewport.
class ListViewport extends StatelessWidget {
  const ListViewport({super.key, required this.child, this.horizontal = false});
  final Widget child;
  final bool horizontal;

  @override
  Widget build(BuildContext context) => Listener(
    onPointerSignal: (event) {
      if (event is! PointerScrollEvent) return;
      final delta = event.scrollDelta;
      if (horizontal != (delta.dx.abs() > delta.dy.abs())) return;
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {
        event.respond(allowPlatformDefault: false);
      });
    },
    child: ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(
        overscroll: false,
        physics: const AlwaysScrollableScrollPhysics(
          parent: ClampingScrollPhysics(),
        ),
      ),
      child: child,
    ),
  );
}
