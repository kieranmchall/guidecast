import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'focus.dart';
import 'foundations.dart';
import 'layout.dart';

class GcTextField extends StatefulWidget {
  const GcTextField({
    super.key,
    required this.label,
    required this.onChanged,
    this.initialValue,
    this.error,
    this.autofocus = false,
    this.focusNode,
  });

  /// Used once when the field mounts. A new key starts a new draft.
  final String? initialValue;
  final String label;
  final ValueChanged<String>? onChanged;
  final String? error;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  State<GcTextField> createState() => _TextFieldState();
}

class _TextFieldState extends State<GcTextField> {
  late final _controller = widget.initialValue == null
      ? null
      : TextEditingController(text: widget.initialValue);

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Field(
    controller: _controller,
    label: widget.label,
    onChanged: widget.onChanged,
    error: widget.error,
    autofocus: widget.autofocus,
    focusNode: widget.focusNode,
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
    this.focusNode,
  });
  final String label;
  final ValueChanged<String>? onChanged;
  final String? error;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => _Field(
    label: label,
    onChanged: onChanged,
    error: error,
    autofocus: autofocus,
    focusNode: focusNode,
    password: true,
  );
}

class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.onChanged,
    required this.error,
    required this.autofocus,
    required this.focusNode,
    required this.password,
    this.controller,
  });
  final TextEditingController? controller;
  final String label;
  final ValueChanged<String>? onChanged;
  final String? error;
  final bool autofocus;
  final FocusNode? focusNode;
  final bool password;

  @override
  Widget build(BuildContext context) {
    if (!Roles.of(context).tv) return _input;
    // Keep the editor mounted while sign-in temporarily disables this field.
    // Android Back can dismiss the IME without moving focus. Select must
    // re-open that same editor, preserving its cursor and draft.
    return CallbackShortcuts(
      bindings: {
        if (onChanged != null)
          const SingleActivator(
            LogicalKeyboardKey.select,
            includeRepeats: false,
          ): () => FocusManager.instance.primaryFocus?.context
              ?.findAncestorStateOfType<EditableTextState>()
              ?.requestKeyboard(),
      },
      child: _input,
    );
  }

  Widget get _input => FocusRing(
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
        controller: controller,
        enabled: onChanged != null,
        autofocus: autofocus,
        focusNode: focusNode,
        onChanged: onChanged,
        obscureText: password,
        autocorrect: false,
        enableSuggestions: false,
        smartDashesType: SmartDashesType.disabled,
        smartQuotesType: SmartQuotesType.disabled,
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
    this.locked = false,
    this.autofocus = false,
    this.focusNode,
  });
  final String label;
  final VoidCallback? onPressed;
  final GcButtonKind kind;
  final bool? selected;
  final bool locked;
  final bool autofocus;
  final FocusNode? focusNode;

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
          focusNode: focusNode,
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
              if (locked)
                const Icon(Icons.lock_outline, semanticLabel: 'Locked'),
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

/// A modal decision with the safe action focused by default. Back, Escape
/// and outside clicks never grant permission.
/// Own one consent route. Expiry must not dismiss an unrelated top route
/// and must also work between pushing the route and its first build.
final class GcConfirmationScope {
  DialogRoute<bool>? _active;

  Future<bool> ask(
    BuildContext context, {
    required String title,
    required String message,
    required String cancel,
    String? confirm,
  }) => GcConfirmation._ask(
    context,
    title: title,
    message: message,
    cancel: cancel,
    confirm: confirm,
    scope: this,
  );

  void dismiss() {
    final route = _active;
    _active = null;
    if (route != null && route.isActive) {
      route.navigator?.removeRoute(route, false);
    }
  }

  Future<bool?> _show(BuildContext context, WidgetBuilder builder) async {
    if (_active != null) return false;
    final route = _active = DialogRoute<bool>(
      context: context,
      builder: builder,
    );
    try {
      return await Navigator.of(context, rootNavigator: true).push(route);
    } finally {
      if (_active == route) _active = null;
    }
  }
}

abstract final class GcConfirmation {
  static Future<bool> ask(
    BuildContext context, {
    required String title,
    required String message,
    required String cancel,
    String? confirm,
  }) => _ask(
    context,
    title: title,
    message: message,
    cancel: cancel,
    confirm: confirm,
  );

  static Future<bool> _ask(
    BuildContext context, {
    required String title,
    required String message,
    required String cancel,
    String? confirm,
    GcConfirmationScope? scope,
  }) async {
    Widget dialog(BuildContext context) => Dialog(
      constraints: BoxConstraints(maxWidth: Roles.of(context).dialogLimit),
      child: SingleChildScrollView(
        child: GcPanel(
          title: title,
          child: GcForm(
            children: [
              Text(message, style: Theme.of(context).textTheme.bodyLarge),
              GcButton(
                label: cancel,
                autofocus: true,
                onPressed: () => Navigator.of(context).pop(false),
              ),
              if (confirm != null)
                GcButton(
                  label: confirm,
                  kind: GcButtonKind.secondary,
                  onPressed: () => Navigator.of(context).pop(true),
                ),
            ],
          ),
        ),
      ),
    );
    return await (scope == null
            ? showDialog<bool>(context: context, builder: dialog)
            : scope._show(context, dialog)) ??
        false;
  }
}

abstract final class GcDetails {
  static Future<void> open(BuildContext context, Widget content) =>
      showDialog<void>(
        context: context,
        useSafeArea: false,
        builder: (context) => Stack(
          children: [
            // Native Back unwinds the series selection. A pointer outside
            // dismisses the complete dialog even on a nested episode page.
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: () => Navigator.of(context).pop(),
              ),
            ),
            SafeArea(
              child: Dialog(
                constraints: BoxConstraints(
                  maxWidth: Roles.of(context).dialogLimit,
                ),
                child: SingleChildScrollView(
                  padding: EdgeInsets.all(Roles.of(context).panelInset),
                  child: content,
                ),
              ),
            ),
          ],
        ),
      );
}

/// A bounded keyboard/remote list that reveals the previous opener on Back.
class GcChoices extends StatefulWidget {
  /// Dismiss a snapshot immediately when access or membership changes.
  /// A stale pointer can neither select a replacement nor pop another route.
  static Future<String?> pick(
    BuildContext context, {
    required String title,
    required List<({String id, String label})> entries,
    required void Function(VoidCallback dismiss) onOpen,
  }) async {
    late final DialogRoute<String> route;
    void finish([String? id]) {
      if (route.isCurrent) route.navigator?.pop(id);
    }

    route = DialogRoute<String>(
      context: context,
      builder: (_) => Dialog(
        constraints: BoxConstraints(maxWidth: Roles.of(context).dialogLimit),
        child: SingleChildScrollView(
          child: GcPanel(
            title: title,
            child: GcForm(
              children: [
                GcChoices(
                  downToAction: true,
                  entries: [
                    for (final entry in entries)
                      (
                        id: entry.id,
                        label: entry.label,
                        choose: () => finish(entry.id),
                      ),
                  ],
                ),
                GcButton(
                  label: 'Cancel',
                  kind: GcButtonKind.secondary,
                  onPressed: finish,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    void dismiss() {
      if (route.isActive) route.navigator?.removeRoute(route);
    }

    onOpen(dismiss);
    return Navigator.of(context, rootNavigator: true).push(route);
  }

  const GcChoices({
    super.key,
    required this.entries,
    this.restore,
    this.downToAction = false,
  });

  /// A fresh Down press on the last choice reaches the next form action.
  final bool downToAction;
  final List<({String id, String label, VoidCallback choose})> entries;
  final String? restore;
  @override
  State<GcChoices> createState() => _ChoicesState();
}

class _ChoicesState extends State<GcChoices> {
  final _focus = FocusNode();
  ScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.entries.isEmpty) return const SizedBox.shrink();
    final roles = Roles.of(context);
    final extent = MediaQuery.textScalerOf(context)
        .scale(roles.target + roles.panelInset);
    final rows = widget.entries.length.clamp(browse.step, browse.choiceRows);
    final index = widget.entries
        .indexWhere((e) => e.id == widget.restore)
        .clamp(browse.first, widget.entries.length - browse.step);
    if (_scroll == null) {
      final saved = PageStorage.maybeOf(context)
          ?.readState(context, identifier: widget.key);
      final first = switch (saved) {
        (String id, double start) when id == widget.restore => start,
        _ => index.toDouble(),
      };
      _scroll = ScrollController(
        initialScrollOffset:
            extent * first.clamp(browse.first, widget.entries.length - rows),
        keepScrollOffset: false,
      );
      GcFocus.afterLayout(_focus);
    }
    return SizedBox(
      height: extent * rows,
      child: ListFocus.column(
        downToAction: widget.downToAction,
        formActions: context.findAncestorWidgetOfExactType<GcForm>() != null,
        child: ListViewport(
          child: ListView.builder(
            controller: _scroll,
            itemExtent: extent,
            itemCount: widget.entries.length,
            itemBuilder: (_, i) {
              final entry = widget.entries[i];
              return Padding(
                padding: EdgeInsets.symmetric(vertical: roles.ringInset),
                child: FocusRing(
                  child: FilledButton(
                    key: ValueKey(entry.id),
                    focusNode: i == index ? _focus : null,
                    onPressed: () {
                      // Remember the top row per list, scoped to this dialog.
                      PageStorage.maybeOf(context)?.writeState(context, (
                        entry.id,
                        _scroll!.offset / extent,
                      ), identifier: widget.key);
                      entry.choose();
                    },
                    child: Text(
                      entry.label,
                      overflow: TextOverflow.ellipsis,
                      maxLines: browse.labelLines,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Favourites actions for the compact Live TV header and labelled details.
class GcFavourite extends StatelessWidget {
  const GcFavourite({
    super.key,
    required this.title,
    required this.saved,
    required this.failed,
    required this.compact,
    required this.onPressed,
  });
  final String title;
  final bool saved, failed, compact;
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) {
    final label = failed
        ? 'Retry favourites'
        : saved
        ? 'Remove from favourites'
        : 'Add to favourites';
    if (!compact)
      return GcButton(
        label: label,
        selected: saved,
        kind: GcButtonKind.secondary,
        onPressed: onPressed,
      );
    final roles = Roles.of(context);
    return FocusRing(
      child: IconButton.filledTonal(
        tooltip: '$label · $title',
        style: IconButton.styleFrom(
          minimumSize: Size.square(roles.target),
          backgroundColor: scheme.surfaceContainerHighest,
          foregroundColor: saved ? scheme.primary : scheme.onSurface,
        ),
        icon: Icon(
          failed
              ? Icons.refresh
              : saved
              ? Icons.star
              : Icons.star_border,
        ),
        onPressed: onPressed,
      ),
    );
  }
}
