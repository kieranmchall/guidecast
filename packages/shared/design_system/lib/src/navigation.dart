import 'package:flutter/gestures.dart' show GestureBinding, PointerScrollEvent;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'controls.dart';
import 'focus.dart';
import 'foundations.dart';
import 'layout.dart';

/// Native Back uses the route's pop protocol. Escape and remote key events
/// only reach this layer when it owns focus. A dialog gets first refusal.
class GcBack extends StatelessWidget {
  const GcBack({super.key, required this.child, required this.onBack});
  final Widget child;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final back = onBack;
    return PopScope<Object?>(
      canPop: back == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) back?.call();
      },
      child: CallbackShortcuts(
        bindings: {
          if (back != null)
            for (final key in [
              LogicalKeyboardKey.escape,
              LogicalKeyboardKey.goBack,
              LogicalKeyboardKey.browserBack,
            ])
              SingleActivator(key, includeRepeats: false): back,
        },
        child: child,
      ),
    );
  }
}

enum GcSymbol { home, live, movies, series, search, settings, display }

extension on GcSymbol {
  IconData get glyph => switch (this) {
    GcSymbol.home => Icons.home_outlined,
    GcSymbol.live => Icons.live_tv,
    GcSymbol.movies => Icons.movie_outlined,
    GcSymbol.series => Icons.video_library_outlined,
    GcSymbol.search => Icons.search,
    GcSymbol.settings => Icons.settings_outlined,
    GcSymbol.display => Icons.fullscreen,
  };
}

/// Wrap instead of clipping destinations or relying on horizontal dragging.
class GcNavigationBar extends StatelessWidget {
  const GcNavigationBar({super.key, required this.brand, required this.items});
  final String brand;
  final List<Widget> items;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: roles.panelInset,
      runSpacing: roles.controlGap,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: roles.iconGap,
          children: [
            Icon(
              Icons.cast_rounded,
              size: roles.brandExtent,
              color: scheme.primary,
            ),
            Flexible(
              child: Text(
                brand,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
          ],
        ),
        Wrap(
          spacing: roles.controlGap,
          runSpacing: roles.controlGap,
          children: items,
        ),
      ],
    );
  }
}

class GcNavigationItem extends StatelessWidget {
  const GcNavigationItem({
    super.key,
    required this.label,
    required this.symbol,
    this.compact = false,
    required this.selected,
    required this.onPressed,
    this.focusNode,
    this.autofocus = false,
  });
  final String label;
  final GcSymbol symbol;
  final bool selected, autofocus, compact;
  final FocusNode? focusNode;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    return Semantics(
      selected: selected,
      child: FocusRing(
        child: FilledButton(
          autofocus: autofocus,
          focusNode: focusNode,
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            padding: EdgeInsets.symmetric(
              horizontal: roles.panelInset,
              vertical: roles.controlGap,
            ),
            backgroundColor: selected ? roles.selected : scheme.surface,
            foregroundColor: selected
                ? scheme.onSecondaryContainer
                : roles.muted,
          ),
          child: compact
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(symbol.glyph),
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                  ],
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: roles.iconGap,
                  children: [
                    Icon(selected ? Icons.check : symbol.glyph),
                    Flexible(child: Text(label)),
                  ],
                ),
        ),
      ),
    );
  }
}

class GcSectionsList extends StatelessWidget {
  const GcSectionsList({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: Roles.of(context).sectionGap,
    children: children,
  );
}

/// Give each action a stable content key. On removal, move focus to its
/// successor or the last remaining action. An empty shelf returns to its
/// caller's anchor. Updates to a background shelf never steal focus.
class GcShelf extends StatefulWidget {
  const GcShelf({
    super.key,
    required this.title,
    required this.children,
    required this.fallback,
    this.selectedKey,
  });
  final String title;
  final List<Widget> children;
  final FocusNode fallback;

  /// A paged collection may choose a new selection outside the old page.
  /// Follow that choice only when the focused selection was removed.
  final Key? selectedKey;
  @override
  State<GcShelf> createState() => _ShelfState();
}

class _ShelfState extends State<GcShelf> {
  final _groups = <Key, FocusNode>{};
  Key _id(Widget item) => item.key ?? ObjectKey(item);

  // Capture the opener once. Flutter's focus history can move to an
  // unrelated action when the opener is removed under a dialog.
  bool _covered = false;
  Key? _anchor;
  bool _moved = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final covered = ModalRoute.isCurrentOf(context) == false;
    if (covered == _covered) return;
    _covered = covered;
    if (covered) {
      final opener = FocusScope.of(context).focusedChild;
      _anchor = _groups.keys
          .where((id) => opener?.ancestors.contains(_groups[id]) == true)
          .firstOrNull;
    } else {
      if (_moved) _reveal(_anchor);
      _anchor = null;
      _moved = false;
    }
  }

  @override
  void didUpdateWidget(GcShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.children.map(_id).toList();
    final items = widget.children.map(_id).toList();
    final current = _covered
        ? _anchor
        : old.where((id) => _groups[id]?.hasFocus == true).firstOrNull;
    for (final id in old.where((id) => !items.contains(id))) {
      _groups.remove(id)?.dispose();
    }
    if (current == null) return;
    final index = old.indexOf(current);
    if (items.indexOf(current) == index) return;
    final next = items.contains(current)
        ? current
        : current == oldWidget.selectedKey && items.contains(widget.selectedKey)
        ? widget.selectedKey
        : items.elementAtOrNull(index) ?? items.lastOrNull;
    if (_covered) {
      _anchor = next;
      _moved = true;
    } else {
      _reveal(next);
    }
  }

  void _reveal(Key? next) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.isCurrentOf(context) == false) return;
      final target =
          _groups[next]?.traversalDescendants.firstOrNull ?? widget.fallback;
      if (target.context != null && target.canRequestFocus) {
        target.requestFocus();
        target.context!.findRenderObject()?.showOnScreen();
      }
    });
  }

  @override
  void dispose() {
    for (final node in _groups.values) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: roles.panelInset,
      children: [
        Semantics(
          header: true,
          child: Text(
            widget.title,
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = roles.shelfWidth(context, constraints.maxWidth);
            return Wrap(
              spacing: roles.cardGap,
              runSpacing: roles.cardGap,
              children: [
                for (final item in widget.children)
                  SizedBox(
                    key: ValueKey(_id(item)),
                    width: width,
                    child: Focus(
                      focusNode: _groups.putIfAbsent(_id(item), FocusNode.new),
                      canRequestFocus: false,
                      child: item,
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class GcTile extends StatelessWidget {
  const GcTile({
    required super.key,
    required this.label,
    required this.symbol,
    required this.onPressed,
    this.detail,
    this.focusNode,
  });
  final String label;
  final String? detail;
  final GcSymbol symbol;
  final VoidCallback onPressed;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    final text = Theme.of(context).textTheme;
    final (background, ink) = switch (symbol) {
      GcSymbol.live => (scheme.primaryContainer, scheme.onPrimaryContainer),
      GcSymbol.movies => (scheme.tertiaryContainer, scheme.onTertiaryContainer),
      GcSymbol.series => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      _ => (scheme.surfaceContainerHigh, scheme.onSurface),
    };
    final subtitle = detail;
    return FocusRing(
      child: Material(
        color: background,
        borderRadius: BorderRadius.all(roles.corner),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          focusNode: focusNode,
          child: Stack(
            children: [
              if (subtitle != null)
                PositionedDirectional(
                  end: roles.controlGap,
                  top: -roles.controlGap,
                  child: Opacity(
                    opacity: roles.artOpacity,
                    child: Icon(
                      symbol.glyph,
                      color: ink,
                      size: roles.artExtent,
                    ),
                  ),
                ),
              Padding(
                padding: EdgeInsets.all(roles.panelInset),
                child: subtitle == null
                    ? Row(
                        spacing: roles.iconGap,
                        children: [
                          Icon(
                            symbol.glyph,
                            size: roles.symbolExtent,
                            color: scheme.primary,
                          ),
                          Expanded(child: Text(label, style: text.titleMedium)),
                          Icon(Icons.chevron_right, color: roles.muted),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: roles.metadataGap,
                        children: [
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Icon(
                              symbol.glyph,
                              color: ink,
                              size: roles.brandExtent,
                            ),
                          ),
                          SizedBox(height: roles.sectionGap),
                          Text(
                            label,
                            style: text.headlineSmall?.copyWith(color: ink),
                          ),
                          Text(
                            subtitle,
                            style: text.bodyLarge?.copyWith(color: ink),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A layout check, independent of the native player. Only the test pattern
/// is allowed under platform insets. The exit action always stays reachable.
class GcScreenCheck extends StatelessWidget {
  const GcScreenCheck({
    super.key,
    required this.title,
    required this.exitLabel,
    required this.onExit,
  });
  final String title, exitLabel;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final color in [
                scheme.onSurface,
                scheme.primary,
                scheme.secondary,
                scheme.tertiary,
                scheme.error,
                scheme.primaryContainer,
                scheme.scrim,
              ])
                Expanded(child: ColoredBox(color: color)),
            ],
          ),
          SafeArea(
            minimum: roles.pageInsets,
            child: Center(
              child: SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: roles.dialogLimit),
                  child: GcPanel(
                    title: title,
                    child: GcButton(
                      label: exitLabel,
                      autofocus: true,
                      onPressed: onExit,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Navigation stays put while either side of the browser scrolls.
class GcBrowsePage extends StatelessWidget {
  const GcBrowsePage({
    super.key,
    required this.destinations,
    required this.body,
  });
  final List<Widget> destinations;
  final Widget body;
  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    return Scaffold(
      body: SafeArea(
        minimum: roles.pageInsets,
        child: Row(
          spacing: roles.cardGap,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: roles.railExtent,
              child: SingleChildScrollView(
                primary: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: roles.controlGap,
                  children: destinations,
                ),
              ),
            ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}

/// Group rows use a stable set of focus slots. Shift the bounded window
/// by one row at either edge without moving the content selection.
class GcBrowsePanes extends StatelessWidget {
  const GcBrowsePanes({
    super.key,
    required this.groups,
    required this.content,
    required this.before,
    required this.after,
    this.all,
    this.manage,
  });
  final List<Widget> groups;
  final Widget content;
  final Widget? all, manage;
  final VoidCallback? before, after;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final column = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: roles.controlGap,
          children: [
            if (all case final item?) item,
            for (final group in groups)
              Focus(
                canRequestFocus: false,
                onKeyEvent: (_, event) {
                  if (event is KeyUpEvent) return KeyEventResult.ignored;
                  final action =
                      group == groups.first &&
                          event.logicalKey == LogicalKeyboardKey.arrowUp
                      ? before
                      : group == groups.last &&
                            event.logicalKey == LogicalKeyboardKey.arrowDown
                      ? after
                      : null;
                  if (action == null) return KeyEventResult.ignored;
                  action();
                  return KeyEventResult.handled;
                },
                child: group,
              ),
            if (manage case final button?) button,
          ],
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: roles.cardGap,
          children: [
            if (all != null || groups.isNotEmpty || manage != null)
              SizedBox(
                width: roles.groupExtent(box.maxWidth),
                child: SingleChildScrollView(
                  primary: false,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerSignal: (event) {
                      if (event is! PointerScrollEvent ||
                          event.scrollDelta.dy == Offset.zero.dy)
                        return;
                      final action = event.scrollDelta.dy.isNegative
                          ? before
                          : after;
                      if (action != null)
                        GestureBinding.instance.pointerSignalResolver.register(
                          event,
                          (_) => action(),
                        );
                    },
                    child: column,
                  ),
                ),
              ),
            Expanded(
              child: SingleChildScrollView(primary: false, child: content),
            ),
          ],
        );
      },
    );
  }
}
