import 'package:material_ui/material_ui.dart';

import 'focus.dart';
import 'foundations.dart';

/// Supplied by the host. The engine owns only the pixels, never the controls.
typedef GcVideoSurface = Widget Function(BuildContext context);

class GcVideoSlot extends StatelessWidget {
  const GcVideoSlot({
    super.key,
    required this.surface,
    required this.label,
    required this.onPressed,
    this.controls,
    this.fullScreen = false,
  });

  final GcVideoSurface surface;
  final String label;
  final VoidCallback onPressed;
  final Widget? controls;
  final bool fullScreen;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    final frame = Material(
      color: roles.scrim,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ExcludeFocus(
            child: ExcludeSemantics(
              child: IgnorePointer(child: Builder(builder: surface)),
            ),
          ),
          Semantics(
            label: label,
            button: true,
            child: FocusRing(
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(onTap: onPressed),
              ),
            ),
          ),
          if (controls case final controls?)
            SafeArea(
              minimum: fullScreen
                  ? roles.pageInsets
                  : EdgeInsets.all(roles.panelInset),
              child: Align(alignment: Alignment.bottomCenter, child: controls),
            ),
        ],
      ),
    );
    return fullScreen
        ? frame
        : AspectRatio(aspectRatio: roles.videoRatio, child: frame);
  }
}
