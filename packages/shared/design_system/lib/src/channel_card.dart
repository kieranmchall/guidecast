import 'dart:math' show max;

import 'package:material_ui/material_ui.dart';

import 'focus.dart';
import 'foundations.dart';

/// A channel occupies the same slot whether its name wraps or it has a
/// programme line. The label remains available in full to screen readers.
class GcChannelCard extends StatelessWidget {
  const GcChannelCard({
    required super.key,
    required this.label,
    required this.onPressed,
    this.detail,
    this.focusNode,
  });

  final String label;
  final String? detail;
  final FocusNode? focusNode;
  final VoidCallback onPressed;

  static double height(BuildContext context) {
    final roles = Roles.of(context);
    final text = Theme.of(context).textTheme;
    final scaler = MediaQuery.textScalerOf(context);
    final title = text.titleMedium!;
    final body = text.bodyMedium!;
    // Scale the two styles independently for non-linear accessibility scales.
    final nameLine = (scaler.scale(title.fontSize!) * title.height!)
        .ceilToDouble();
    final detailLine = (scaler.scale(body.fontSize!) * body.height!)
        .ceilToDouble();
    final content = max(
      nameLine * roles.informationLines,
      nameLine + roles.metadataGap + detailLine,
    );
    return EdgeInsets.all(roles.panelInset).vertical +
        max(content, roles.symbolExtent);
  }

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    final text = Theme.of(context).textTheme;
    final secondary = detail;
    final hasDetail = secondary != null && secondary.isNotEmpty;
    return SizedBox(
      height: height(context),
      child: FocusRing(
        child: Material(
          color: scheme.primaryContainer,
          borderRadius: BorderRadius.all(roles.corner),
          clipBehavior: Clip.antiAlias,
          child: Semantics(
            button: true,
            child: InkWell(
              focusNode: focusNode,
              onTap: onPressed,
              child: Padding(
                padding: EdgeInsets.all(roles.panelInset),
                child: Row(
                  spacing: roles.iconGap,
                  children: [
                    Icon(
                      Icons.live_tv,
                      size: roles.symbolExtent,
                      color: scheme.primary,
                    ),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: roles.metadataGap,
                        children: [
                          Text(
                            label,
                            style: text.titleMedium?.copyWith(
                              color: scheme.onPrimaryContainer,
                            ),
                            maxLines: hasDetail
                                ? roles.timelineSingleLine
                                : roles.informationLines,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (hasDetail)
                            Text(
                              secondary,
                              style: text.bodyMedium?.copyWith(
                                color: scheme.onPrimaryContainer,
                              ),
                              maxLines: roles.timelineSingleLine,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right,
                      size: roles.symbolExtent,
                      color: roles.muted,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
