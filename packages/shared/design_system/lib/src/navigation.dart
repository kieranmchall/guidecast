import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'controls.dart';
import 'focus.dart';
import 'foundations.dart';
import 'layout.dart';

part 'browse.dart';
part 'poster_image.dart';
part 'result_row.dart';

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
      spacing: roles.browseInset,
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
                style: roles.navigationTitle(Theme.of(context).textTheme),
              ),
            ),
          ],
        ),
        ListFocus.row(
          child: Wrap(
            spacing: roles.controlGap,
            runSpacing: roles.controlGap,
            children: items,
          ),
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
    required this.selected,
    required this.onPressed,
    this.focusNode,
    this.autofocus = false,
  });
  final String label;
  final GcSymbol symbol;
  final bool selected, autofocus;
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
              horizontal: roles.browseInset,
              vertical: roles.controlGap,
            ),
            backgroundColor: selected ? roles.selected : scheme.surface,
            foregroundColor: selected
                ? scheme.onSecondaryContainer
                : roles.muted,
          ),
          child: Row(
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
    this.posters = false,
    this.channelPreview = false,
  });
  final bool posters, channelPreview;
  final String title;
  final List<Widget> children;
  final FocusNode fallback;

  /// Preserve the natural height and focus restoration of a complete shelf
  /// that fits. Longer shelves share Search's lazily built, horizontal list.
  static Widget paged({
    required Key key,
    required String title,
    required FocusNode fallback,
    required GcResultMemory memory,
    required bool posters,
    bool channelPreview = false,
    required bool complete,
    required GcResultFeed feed,
  }) => LayoutBuilder(
    key: key,
    builder: (context, constraints) {
      final roles = Roles.of(context);
      final width = constraints.maxWidth;
      int columns() {
        if (posters) return _posterColumns(width, roles);
        final card = roles.shelfWidth(
          context,
          width,
          channelPreview: channelPreview,
        );
        final slots = (width + roles.cardGap) / (card + roles.cardGap);
        return channelPreview ? slots.floor() : slots.round();
      }

      if (complete && feed.count <= columns()) {
        memory._offset = browse.first.toDouble();
        return GcShelf(
          title: title,
          fallback: fallback,
          posters: posters,
          channelPreview: channelPreview,
          children: [
            for (var i = browse.first; i < feed.count; i++) feed.card(i)!,
          ],
        );
      }
      return GcResultRow(
        key: memory._row,
        title: title,
        memory: memory,
        posters: posters,
        programmes: !posters && !channelPreview,
        channelPreview: channelPreview,
        compact: true,
        feed: feed,
      );
    },
  );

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
      spacing: roles.browseInset,
      children: [
        Semantics(
          header: true,
          child: Text(
            widget.title,
            style: roles.sectionTitle(Theme.of(context).textTheme),
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final available = constraints.maxWidth;
            final width =
                widget.posters || widget.children.firstOrNull is GcPosterCard
                ? _posterWidth(
                    available,
                    roles,
                    _posterColumns(available, roles),
                  )
                : roles.shelfWidth(
                    context,
                    available,
                    channelPreview: widget.channelPreview,
                  );
            return ListFocus.row(
              child: Wrap(
                spacing: roles.cardGap,
                runSpacing: roles.cardGap,
                children: [
                  for (final item in widget.children)
                    SizedBox(
                      key: ValueKey(_id(item)),
                      width: width,
                      child: Focus(
                        focusNode: _groups.putIfAbsent(
                          _id(item),
                          FocusNode.new,
                        ),
                        canRequestFocus: false,
                        child: item,
                      ),
                    ),
                ],
              ),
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
    this.inRow = false,
  });
  final String label;
  final String? detail;
  final bool inRow;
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
                          Expanded(
                            child: Text(
                              label,
                              style: text.titleMedium,
                              maxLines: inRow ? browse.labelLines : null,
                              overflow: inRow ? TextOverflow.ellipsis : null,
                            ),
                          ),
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
                            maxLines: inRow ? browse.labelLines : null,
                            overflow: inRow ? TextOverflow.ellipsis : null,
                          ),
                          Text(
                            subtitle,
                            style: text.bodyLarge?.copyWith(color: ink),
                            maxLines: inRow ? browse.labelLines : null,
                            overflow: inRow ? TextOverflow.ellipsis : null,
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
