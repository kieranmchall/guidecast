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
    this.preview = false,
    this.focusNode,
  });

  final String label;
  final String? detail;
  final bool preview;
  final FocusNode? focusNode;
  final VoidCallback onPressed;

  static double height(BuildContext context) =>
      Roles.of(context).resultHeight(context, programmes: false);

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    final text = Theme.of(context).textTheme;
    final secondary = detail;
    final hasDetail = secondary != null && secondary.isNotEmpty;
    final card = SizedBox(
      height: roles.resultHeight(
        context,
        programmes: false,
        channelPreview: preview,
      ),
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
                            maxLines: hasDetail && !preview
                                ? roles.channelDetailLines
                                : roles.informationLines,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (hasDetail)
                            Text(
                              secondary,
                              style: text.bodyMedium?.copyWith(
                                color: scheme.onPrimaryContainer,
                              ),
                              maxLines: roles.channelDetailLines,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    if (!preview)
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
    // A populated Home shelf can switch between Wrap and ListView with
    // the same focused node, without a second focus notification.
    return preview ? FocusRing.retainActionFocus(card) : card;
  }
}
