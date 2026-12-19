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

/// After a state change the target control may still be disabled until
/// Flutter has built its next frame.
abstract final class GcFocus {
  /// Recheck any transient condition immediately before dispatching focus.
  static void afterLayout(FocusNode node, {bool Function()? when}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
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
