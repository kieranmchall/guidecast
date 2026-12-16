import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'focus.dart';
import 'foundations.dart';

class GcTextField extends StatelessWidget {
  const GcTextField({
    super.key,
    required this.label,
    required this.onChanged,
    this.error,
    this.autofocus = false,
  });
  final String label;
  final ValueChanged<String>? onChanged;
  final String? error;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => _Field(
    label: label,
    onChanged: onChanged,
    error: error,
    autofocus: autofocus,
    password: false,
  );
}

class GcPasswordField extends StatelessWidget {
  const GcPasswordField({
    super.key,
    required this.label,
    required this.onChanged,
    this.error,
    this.autofocus = false,
  });
  final String label;
  final ValueChanged<String>? onChanged;
  final String? error;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => _Field(
    label: label,
    onChanged: onChanged,
    error: error,
    autofocus: autofocus,
    password: true,
  );
}

class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.onChanged,
    required this.error,
    required this.autofocus,
    required this.password,
  });
  final String label;
  final ValueChanged<String>? onChanged;
  final String? error;
  final bool autofocus;
  final bool password;

  @override
  Widget build(BuildContext context) => FocusRing(
    // Keep left/right for editing, but let a remote leave single-line fields.
    child: Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.arrowDown): DirectionalFocusIntent(
          TraversalDirection.down,
          ignoreTextFields: false,
        ),
        SingleActivator(LogicalKeyboardKey.arrowUp): DirectionalFocusIntent(
          TraversalDirection.up,
          ignoreTextFields: false,
        ),
      },
      child: TextField(
        enabled: onChanged != null,
        autofocus: autofocus,
        onChanged: onChanged,
        obscureText: password,
        autocorrect: false,
        enableSuggestions: !password,
        textInputAction: TextInputAction.next,
        decoration: InputDecoration(
          labelText: label,
          error: error == null ? null : Text(error!),
          prefixIcon: password ? const Icon(Icons.lock_outline) : null,
        ),
      ),
    ),
  );
}

enum GcButtonKind { primary, secondary }

class GcButton extends StatelessWidget {
  const GcButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.kind = GcButtonKind.primary,
    this.selected,
    this.autofocus = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final GcButtonKind kind;
  final bool? selected;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    final active = selected == true;
    final primary = kind == GcButtonKind.primary;
    return Semantics(
      selected: selected,
      child: FocusRing(
        child: FilledButton(
          onPressed: onPressed,
          autofocus: autofocus,
          style: FilledButton.styleFrom(
            backgroundColor: active
                ? roles.selected
                : primary
                ? scheme.primary
                : scheme.surfaceContainerHighest,
            foregroundColor: active
                ? scheme.onSecondaryContainer
                : primary
                ? scheme.onPrimary
                : scheme.onSurface,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: roles.iconGap,
            children: [
              if (active) const Icon(Icons.check),
              Flexible(child: Text(label, textAlign: TextAlign.center)),
            ],
          ),
        ),
      ),
    );
  }
}

enum GcStatusKind { info, loading, error }

class GcStatus extends StatelessWidget {
  const GcStatus({
    super.key,
    required this.message,
    this.kind = GcStatusKind.info,
  });
  final String message;
  final GcStatusKind kind;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    final error = kind == GcStatusKind.error;
    final ink = error ? scheme.onErrorContainer : roles.muted;
    final icon = switch (kind) {
      GcStatusKind.info => Icons.info_outline,
      GcStatusKind.loading => Icons.hourglass_top,
      GcStatusKind.error => Icons.error_outline,
    };
    return Semantics(
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: error ? scheme.errorContainer : scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.all(roles.corner),
        ),
        child: Padding(
          padding: EdgeInsets.all(roles.panelInset),
          child: Row(
            spacing: roles.iconGap,
            children: [
              Icon(icon, color: ink),
              Expanded(
                child: Text(
                  message,
                  style: Theme.of(context).textTheme.bodyLarge
                      ?.copyWith(color: ink),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
