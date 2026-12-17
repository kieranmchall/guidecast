import 'package:material_ui/material_ui.dart';

import 'foundations.dart';

/// Paint the ring over the edge so focusing never changes layout. A second,
/// dark stroke keeps it legible against light buttons and bright video.
class FocusRing extends StatefulWidget {
  const FocusRing({super.key, required this.child});
  final Widget child;

  @override
  State<FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<FocusRing> {
  bool focused = false;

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
      canRequestFocus: false,
      onFocusChange: (value) {
        setState(() => focused = value);
        // A modal route may have hidden a resize from its invoking control.
        _reveal();
      },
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
  static void afterLayout(FocusNode node) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = node.context;
      if (target != null && target.mounted && node.canRequestFocus) {
        node.requestFocus();
        target.findRenderObject()?.showOnScreen();
      }
    });
  }
}
