part of 'navigation.dart';

typedef _Group = ({String id, String label, bool locked, bool hidden});
typedef _Nav = ({
  String label,
  GcSymbol icon,
  VoidCallback open,
  FocusNode? focus,
});

/// A windowed source of group labels and restrictions.
abstract interface class GcGroupFeed {
  /// Absolute cursor in the editable feed, captured when building the editor.
  int get editingIndex;

  /// Visible provider index, independent of the hidden entries in the editor.
  int get selectedIndex;
  List<_Group> Function(int offset, int limit) get rows;
}

typedef _Entry = ({
  String id,
  String label,
  String? detail,
  VoidCallback activate,
});

/// A null result means there is no poster to show. Explain a failed request
/// or decode only on its own placeholder, without carrying raw exceptions.
typedef GcPosterArtwork = ({
  Uint8List? bytes,
  String Function()? explainFailure,
});

abstract interface class GcPosterFeed implements GcListingFeed {
  Future<GcPosterArtwork?> Function(int index, Future<void> released)
  get poster;
}

abstract interface class GcListingFeed {
  int get count;
  _Entry? Function(int index) get itemAt;
}

typedef _Anchor = ({bool group, String? id});

/// One per section, owned by navigation. Never keep titles or media here.
final class GcBrowseMemory {
  _Anchor? _last;
  final _groupList = GlobalKey<_GroupListState>();
  final _nodes = <_Anchor, FocusNode>{};
  bool _inside = false;
  FocusNode? _groups;
  bool back() {
    if (!_inside || _groups?.context?.mounted != true) return false;
    _groups!.requestFocus();
    return true;
  }

  void restore(FocusNode fallback) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final node = _nodes[_last];
      if (node?.context?.mounted == true && node!.canRequestFocus) {
        node.requestFocus();
      } else if (fallback.context?.mounted == true &&
          fallback.canRequestFocus) {
        fallback.requestFocus();
      }
    });
  }
}

class _Scope extends InheritedWidget {
  const _Scope(this.memory, {required super.child});
  final GcBrowseMemory memory;
  static GcBrowseMemory? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Scope>()?.memory;
  @override
  bool updateShouldNotify(_Scope oldWidget) => memory != oldWidget.memory;
}

class GcBrowseShell extends StatelessWidget {
  const GcBrowseShell({
    super.key,
    required this.section,
    required this.items,
    required this.memory,
    required this.child,
  });
  final GcSymbol section;
  final List<_Nav> items;
  final GcBrowseMemory memory;
  final Widget child;

  // D-pad access to actions outside the vertical lists. The top and
  // bottom rail entries line up with the header action and group footer.
  // Right from a group still enters the content at every group index.
  KeyEventResult _railExit(BuildContext context, _Nav item, KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final header = section == GcSymbol.live && item == items.first;
    final footer = item == items.last;
    if (header || footer) {
      for (final node in FocusScope.of(context).traversalDescendants) {
        final target = node.context;
        if (target == null ||
            target.getInheritedWidgetOfExactType<_Scope>()?.memory != memory)
          continue;
        final pane = target.findAncestorWidgetOfExactType<GcGroupsPane>();
        if (pane == null) continue;
        if (footer && node == pane.manageFocus ||
            header &&
                target.findAncestorWidgetOfExactType<GcFavourite>()?.compact ==
                    true) {
          node.requestFocus();
          target.findRenderObject()?.showOnScreen();
          return KeyEventResult.handled;
        }
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final r = Roles.of(context);
    return Scaffold(
      body: SafeArea(
        minimum: r.pageInsets,
        child: LayoutBuilder(
          builder: (context, box) {
            final shell = Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: browse.rail,
                  child: ColoredBox(
                    color: cinema.nav,
                    child: Center(
                      child: ListFocus.column(
                        child: ListViewport(
                          child: SingleChildScrollView(
                            primary: false,
                            child: Column(
                              spacing: r.controlGap,
                              children: [
                                for (final item in items)
                                  Focus(
                                    canRequestFocus: false,
                                    onKeyEvent: (_, event) =>
                                        _railExit(context, item, event),
                                    child: FocusRing(
                                      child: IconButton(
                                        tooltip: item.label,
                                        focusNode: item.focus,
                                        isSelected: item.icon == section,
                                        icon: Icon(item.icon.glyph),
                                        iconSize: r.symbolExtent,
                                        color: item.icon == section
                                            ? cinema.accent
                                            : cinema.muted,
                                        style: IconButton.styleFrom(
                                          minimumSize: Size.square(r.target),
                                          backgroundColor: item.icon == section
                                              ? cinema.active
                                              : null,
                                        ),
                                        onPressed: item.open,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(child: _Scope(memory, child: child)),
              ],
            );
            return SingleChildScrollView(
              primary: false,
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: box.maxWidth.clamp(browse.minViewport, double.infinity),
                height: box.maxHeight,
                child: shell,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Keep just the selected group row attached when pointer scrolling takes
/// it out of the lazy list. This preserves its focus target and offset.
class _GroupRow extends StatefulWidget {
  const _GroupRow(this.active, this.child);
  final bool active;
  final Widget child;
  @override
  State<_GroupRow> createState() => _GroupRowState();
}

class _GroupRowState extends State<_GroupRow>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => widget.active;
  @override
  void didUpdateWidget(_GroupRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// When the selected group is not mounted, start the lazy viewport at
/// its actual index. Rows can wrap, so an estimated pixel offset is unsafe.
class _GroupList extends StatefulWidget {
  const _GroupList({
    required super.key,
    required this.row,
    required this.initial,
  });
  final NullableIndexedWidgetBuilder row;
  final Widget initial;
  @override
  State<_GroupList> createState() => _GroupListState();
}

class _GroupListState extends State<_GroupList> {
  int? _origin;
  Key _center = UniqueKey();

  void reveal(int index) {
    setState(() {
      _origin = index;
      _center = UniqueKey();
    });
  }

  @override
  Widget build(BuildContext context) {
    final origin = _origin;
    if (origin == null || widget.row(context, origin) == null)
      return widget.initial;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: Roles.of(context).controlGap),
      child: CustomScrollView(
        key: ValueKey(_center),
        primary: false,
        center: _center,
        slivers: [
          SliverList.builder(
            itemCount: origin,
            itemBuilder: (context, index) =>
                widget.row(context, origin - index - browse.step),
          ),
          SliverList.builder(
            key: _center,
            itemBuilder: (context, index) =>
                widget.row(context, origin + index),
          ),
        ],
      ),
    );
  }
}

class GcGroupsPane extends StatelessWidget {
  static bool focusSelected(BuildContext context) {
    final pane = context.findAncestorWidgetOfExactType<GcGroupsPane>();
    if (pane == null) return false;
    final memory = context.getInheritedWidgetOfExactType<_Scope>()?.memory;
    final id = pane.selected;
    bool focus() {
      final node = id == null
          ? pane.back
          : memory?._nodes[(group: true, id: id)];
      final target = node?.context;
      if (target == null || !target.mounted || !node!.canRequestFocus)
        return false;
      node.requestFocus();
      // Reveal only the clipped edge. Explicit alignment would also jump
      // an already visible group to the top on every trip from content.
      for (final policy in [
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ]) {
        Scrollable.ensureVisible(target, alignmentPolicy: policy);
      }
      return true;
    }

    if (focus()) return true;
    final list = memory?._groupList.currentState;
    if (list == null || id == null || id == pane.favouritesGroup) return false;
    final grid = FocusManager.instance.primaryFocus;
    list.reveal(pane.groups.selectedIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted &&
          grid?.hasPrimaryFocus == true &&
          context.findAncestorWidgetOfExactType<GcGroupsPane>()?.selected ==
              id) {
        focus();
      }
    });
    return true;
  }

  static Widget editor({
    required String title,
    required String? selected,
    required GcGroupFeed groups,
    required void Function(String) select,
    required FocusNode menuFocus,
    required Widget menu,
  }) => _GroupEditor(
    title,
    selected,
    groups.editingIndex,
    select,
    groups.rows,
    menuFocus,
    menu,
  );
  const GcGroupsPane({
    super.key,
    required this.title,
    required this.selected,
    this.favouritesGroup,
    required this.back,
    required this.groups,
    required this.select,
    required this.manage,
    required this.manageFocus,
    this.failure,
    required this.child,
  });
  final String title;
  final String? selected, favouritesGroup;
  final FocusNode back;
  final GcGroupFeed groups;
  final void Function(String?) select;
  final VoidCallback manage;
  final FocusNode manageFocus;
  final Widget? failure;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final r = Roles.of(context);
    final styles = Theme.of(context).textTheme;
    final memory = _Scope.of(context);
    final previous = memory?._last;
    if (previous != null &&
        previous.group &&
        previous.id != selected &&
        memory?._nodes[previous]?.hasFocus == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted ||
            memory?._last != previous ||
            memory?._nodes[previous] != null)
          return;
        final target = memory?._nodes[(group: true, id: selected)] ?? back;
        if (target.context?.mounted == true) target.requestFocus();
      });
    }
    final pages = <int, List<_Group>>{};
    _Group? read(int pos) {
      final offset = pos ~/ browse.groupRows * browse.groupRows;
      final batch = pages[offset] ??= groups.rows(offset, browse.groupRows);
      if (pages.length > browse.cache) pages.remove(pages.keys.first);
      return batch.elementAtOrNull(pos - offset);
    }

    Widget? group(BuildContext context, int index, {String? saved}) {
      final first = index == browse.first;
      final g = first ? null : read(index - browse.step);
      if (!first && g == null) return null;
      final label = saved != null ? 'Favourites' : g?.label ?? 'All visible';
      final id = saved ?? g?.id;
      final active = selected == id;
      final choice = _Choice(
        focus: first && saved == null ? back : null,
        identity: (group: true, id: id),
        selected: active,
        press: () => select(id),
        builder: (focused) => Container(
          constraints: BoxConstraints(minHeight: r.target),
          padding: EdgeInsets.symmetric(
            horizontal: r.panelInset,
            vertical: r.controlGap,
          ),
          decoration: BoxDecoration(
            color: focused
                ? cinema.highlight
                : active
                ? cinema.active
                : null,
            borderRadius: BorderRadius.all(r.corner),
          ),
          child: Row(
            spacing: r.iconGap,
            children: [
              if (saved != null)
                Icon(
                  Icons.star,
                  color: focused ? cinema.background : cinema.accent,
                  size: r.cardGap,
                ),
              if (g?.locked == true)
                Icon(
                  Icons.lock_outline,
                  size: r.cardGap,
                  color: focused ? cinema.background : cinema.muted,
                ),
              Expanded(
                child: Text(
                  label,
                  maxLines: browse.labelLines,
                  overflow: TextOverflow.ellipsis,
                  style: styles.titleMedium?.copyWith(
                    color: focused
                        ? cinema.background
                        : active
                        ? cinema.accent
                        : cinema.highlight,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      // Favourites and All visible are pinned entries in the same group
      // selector. The separate management action is not another group.
      return Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          if (event is KeyUpEvent) return KeyEventResult.ignored;
          if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
              first &&
              (saved != null || favouritesGroup == null)) {
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
              saved == null &&
              read(index) == null) {
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: first ? choice : _GroupRow(active, choice),
      );
    }

    Widget? row(BuildContext context, int index) =>
        group(context, index + browse.step);
    final initial = ListView.builder(
      key: PageStorageKey((title, 'groups')),
      primary: false,
      padding: EdgeInsets.symmetric(horizontal: r.controlGap),
      itemBuilder: row,
    );
    final list = memory != null
        ? _GroupList(key: memory._groupList, row: row, initial: initial)
        : initial;

    return LayoutBuilder(
      builder: (_, box) => Row(
        children: [
          Container(
            width: (box.maxWidth * browse.groupShare).clamp(
              browse.groupMin,
              browse.groupWidth,
            ),
            color: cinema.groups,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.all(r.panelInset),
                  child: Text(
                    title,
                    style: styles.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (failure case final status?)
                  Expanded(child: SingleChildScrollView(child: status))
                else ...[
                  if (favouritesGroup case final saved?)
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: r.controlGap),
                      child: group(context, browse.first, saved: saved),
                    ),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: r.controlGap),
                    child: group(context, browse.first),
                  ),
                  Expanded(child: ListViewport(child: list)),
                ],
                TextButton.icon(
                  focusNode: manageFocus,
                  onPressed: manage,
                  icon: const Icon(Icons.tune),
                  label: const Text('Manage groups'),
                ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: r.cardGap),
              child: Focus(
                canRequestFocus: false,
                onFocusChange: (value) => memory?._inside = value,
                child: child,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Choice extends StatefulWidget {
  const _Choice({
    this.focus,
    this.leadingPoster = false,
    required this.identity,
    required this.selected,
    required this.press,
    required this.builder,
  });
  final bool leadingPoster;
  final _Anchor? identity;
  final Widget Function(bool) builder;
  final FocusNode? focus;
  final VoidCallback press;
  final bool selected;
  @override
  State<_Choice> createState() => _ChoiceState();
}

class _ChoiceState extends State<_Choice> {
  final _own = FocusNode();
  FocusNode get node => widget.focus ?? _own;
  GcBrowseMemory? memory;
  bool focused = false;
  void attach() {
    if (widget.identity case final anchor?) memory?._nodes[anchor] = node;
    if (widget.focus != null) memory?._groups = node;
  }

  void detach(_Choice old) {
    if (memory?._nodes[old.identity] == (old.focus ?? _own))
      memory?._nodes.remove(old.identity);
    if (old.focus != null && memory?._groups == old.focus)
      memory?._groups = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    detach(widget);
    memory = widget.identity == null ? null : _Scope.of(context);
    attach();
  }

  @override
  void didUpdateWidget(_Choice old) {
    super.didUpdateWidget(old);
    detach(old);
    attach();
    if (focused) memory?._last = widget.identity;
  }

  @override
  void dispose() {
    detach(widget);
    _own.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Let the star handle Left back to its poster. Only the poster at the
    // start of each row can exit the grid, regardless of its vertical offset.
    if (!widget.leadingPoster) return _button();
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) =>
          event is! KeyUpEvent &&
              event.logicalKey == LogicalKeyboardKey.arrowLeft &&
              GcGroupsPane.focusSelected(context)
          ? KeyEventResult.handled
          : KeyEventResult.ignored,
      child: _button(),
    );
  }

  Widget _button() => Semantics(
    button: true,
    selected: widget.selected,
    child: FocusRing(
      child: InkWell(
        // A release after replacement must not choose the new occupant.
        key: ValueKey(widget.identity),
        focusNode: node,
        onTap: () {
          node.requestFocus();
          widget.press();
        },
        onFocusChange: (value) {
          if (!mounted) return;
          setState(() => focused = value);
          if (value) memory?._last = widget.identity;
        },
        child: widget.builder(focused),
      ),
    ),
  );
}

// A star overlays its poster, so directional geometry alone skips the star.
// Right enters it, then continues to the next card. Left retraces that step.
KeyEventResult _posterAction(FocusNode pair, KeyEvent event) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final key = event.logicalKey;
  if (key != LogicalKeyboardKey.arrowRight &&
      key != LogicalKeyboardKey.arrowLeft) {
    return KeyEventResult.ignored;
  }
  final toStar = key == LogicalKeyboardKey.arrowRight;
  for (final node in pair.traversalDescendants) {
    final poster =
        node.context?.findAncestorWidgetOfExactType<_Choice>() != null;
    if (poster != toStar && !node.hasFocus) {
      node.requestFocus();
      return KeyEventResult.handled;
    }
  }
  return KeyEventResult.ignored;
}

/// An access-checked catalogue projection. The image owner can cancel work
/// when its consumer is replaced without exposing a network address.
abstract interface class GcPosterLoader {
  String? get detail;
  Future<GcPosterArtwork?> Function(Future<void> released) get load;
}

int _posterColumns(double available, Roles roles) =>
    (available / (browse.posterWidth + roles.cardGap)).round().clamp(
      browse.minPosters,
      browse.maxPosters,
    );

double _posterWidth(double available, Roles roles, int columns) =>
    (available - (columns - browse.step) * roles.cardGap) / columns;

double _posterHeight(BuildContext context, double width) =>
    width / browse.posterRatio +
    MediaQuery.textScalerOf(context).scale(browse.posterCaption);

/// The same poster surface, caption and focus treatment as [GcCollection].
/// Keep the control stable across refreshes but change [artworkKey] when
/// another listing or snapshot takes its place.
class GcPosterCard extends StatelessWidget {
  const GcPosterCard({
    super.key,
    required this.label,
    required this.artworkKey,
    required this.poster,
    required this.onPressed,
    this.resume,
    this.focusNode,
  });
  final String label;
  final Key artworkKey;
  final GcPosterLoader poster;

  /// Resume information sits below the catalogue caption. Keep the time on
  /// its own line. Long labels keep their distinguishing suffixes.
  final ({String item, String progress})? resume;
  final VoidCallback onPressed;
  final FocusNode? focusNode;

  static double height(BuildContext context) =>
      _posterHeight(context, browse.posterWidth);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.constrainWidth(browse.posterWidth);
      return SizedBox(
        width: width,
        child: _Choice(
          identity: null,
          focus: focusNode,
          selected: false,
          press: onPressed,
          builder: (focused) => _posterPanel(
            context,
            focused: focused,
            label: label,
            detail: poster.detail,
            cardHeight: _posterHeight(context, width),
            resume: resume,
            artworkKey: artworkKey,
            load: poster.load,
          ),
        ),
      );
    },
  );
}

// Two episodes can differ only at the end. If the label would displace the
// checkpoint, shorten the middle at grapheme boundaries. Accessibility and
// the details view retain the complete title.
Widget _resumeLabel(String label) => LayoutBuilder(
  builder: (context, constraints) {
    final style = Theme.of(context).textTheme.bodySmall;
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: browse.labelLines,
    );
    bool fits(String value) {
      painter.text = TextSpan(text: value, style: style);
      painter.layout(maxWidth: constraints.maxWidth);
      return !painter.didExceedMaxLines;
    }

    var display = label;
    try {
      if (!fits(label)) {
        final letters = label.characters;
        var low = browse.first, high = letters.length;
        display = '…';
        while (low < high) {
          final count = (low + high + browse.step) ~/ browse.labelParts;
          final head = count ~/ browse.labelParts;
          final candidate =
              '${letters.take(head)}…${letters.takeLast(count - head)}';
          if (fits(candidate)) {
            display = candidate;
            low = count;
          } else {
            high = count - browse.step;
          }
        }
      }
    } finally {
      painter.dispose();
    }
    return Text(display, style: style, semanticsLabel: label);
  },
);

Widget _posterPanel(
  BuildContext context, {
  required bool focused,
  required String label,
  required String? detail,
  required Key artworkKey,
  required Future<GcPosterArtwork?> Function(Future<void>) load,
  double? cardHeight,
  ({String item, String progress})? resume,
}) {
  final roles = Roles.of(context);
  final text = Theme.of(context).textTheme;
  final border = Border.all(
    color: focused ? cinema.highlight : cinema.groups,
    width: roles.outline,
  );
  // The grid supplies tight constraints. A shelf reserves the same height
  // for art and title, letting any extra information grow below that face.
  final face = SizedBox(
    height: cardHeight == null ? null : cardHeight - border.dimensions.vertical,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: _Poster(key: artworkKey, load: load, focused: focused),
        ),
        Padding(
          padding: EdgeInsets.all(roles.controlGap),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: text.titleMedium,
                maxLines: browse.labelLines,
                overflow: TextOverflow.ellipsis,
              ),
              if (detail case final subtitle?)
                Text(
                  subtitle,
                  style: text.bodySmall,
                  maxLines: browse.step,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ),
      ],
    ),
  );
  return Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: focused ? cinema.active : cinema.groups,
      border: border,
      borderRadius: BorderRadius.all(roles.corner),
    ),
    child: resume == null
        ? face
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              face,
              Padding(
                padding: EdgeInsets.only(
                  left: roles.controlGap,
                  right: roles.controlGap,
                  bottom: roles.controlGap,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _resumeLabel(resume.item),
                    Text(resume.progress, style: text.bodySmall),
                  ],
                ),
              ),
            ],
          ),
  );
}

class GcCollection extends StatelessWidget {
  const GcCollection({
    super.key,
    required this.section,
    required this.feed,
    this.favourite,
    this.group,
    this.header,
    this.footer,
  });
  final GcSymbol section;
  final String? group;
  final GcListingFeed feed;
  final Widget Function(String, String)? favourite;
  final Widget? header, footer;
  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    if (feed case final GcPosterFeed posters) {
      final grid = CustomScrollView(
        primary: false,
        key: PageStorageKey((section, group)),
        // Avoid both platform bounce and the stretch painted over a clamped
        // viewport when a trackpad fling continues after the final row.
        physics: const ClampingScrollPhysics(),
        scrollBehavior: ScrollConfiguration.of(context)
            .copyWith(overscroll: false),
        slivers: [
          if (header != null) SliverToBoxAdapter(child: header),
          SliverLayoutBuilder(
            builder: (context, box) {
              final columns = _posterColumns(box.crossAxisExtent, roles);
              final width = _posterWidth(box.crossAxisExtent, roles, columns);
              return SliverGrid.builder(
                itemCount: posters.count,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisSpacing: roles.cardGap,
                  crossAxisSpacing: roles.cardGap,
                  mainAxisExtent: _posterHeight(context, width),
                ),
                itemBuilder: (context, index) {
                  final entry = posters.itemAt(index);
                  if (entry == null) return const SizedBox.shrink();
                  final tile = _Choice(
                    leadingPoster: index % columns == browse.first,
                    identity: (group: false, id: entry.id),
                    selected: false,
                    press: entry.activate,
                    builder: (focused) => _posterPanel(
                      context,
                      focused: focused,
                      label: entry.label,
                      detail: entry.detail,
                      artworkKey: ValueKey((posters, entry.id)),
                      load: (released) => posters.poster(index, released),
                    ),
                  );
                  // Compare the exact cell against the full feed. A short
                  // last row must not pull a higher column sideways.
                  // Adjacent posters stay the arrow targets. Only expose the
                  // active tile's secondary control to keyboard traversal.
                  return Focus(
                    canRequestFocus: false,
                    onKeyEvent: (pair, event) {
                      if (event is KeyUpEvent) return KeyEventResult.ignored;
                      if (favourite != null &&
                          _posterAction(pair, event) ==
                              KeyEventResult.handled) {
                        return KeyEventResult.handled;
                      }
                      final next = index + browse.step;
                      final edge = switch (event.logicalKey) {
                        LogicalKeyboardKey.arrowUp => index < columns,
                        LogicalKeyboardKey.arrowDown =>
                          index + columns >= posters.count,
                        LogicalKeyboardKey.arrowRight =>
                          next >= posters.count ||
                              next % columns == browse.first,
                        _ => false,
                      };
                      return edge
                          ? KeyEventResult.handled
                          : KeyEventResult.ignored;
                    },
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        tile,
                        if (favourite != null)
                          PositionedDirectional(
                            top: roles.controlGap,
                            end: roles.controlGap,
                            child: Builder(
                              builder: (context) => ExcludeFocusTraversal(
                                excluding: !Focus.of(context).hasFocus,
                                child: favourite!(entry.id, entry.label),
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
          if (footer != null) SliverToBoxAdapter(child: footer),
        ],
      );
      return ListViewport(child: grid);
    }
    return ListViewport(
      child: ListView.builder(
        primary: false,
        key: PageStorageKey((section, group)),
        itemCount: feed.count + browse.step + browse.step,
        itemBuilder: (context, index) {
          if (index == browse.first) return header ?? const SizedBox.shrink();
          final offset = index - browse.step;
          if (offset == feed.count) return footer ?? const SizedBox.shrink();
          final entry = feed.itemAt(offset);
          if (entry == null) return SizedBox(height: roles.target);
          return Focus(
            canRequestFocus: false,
            onKeyEvent: (_, event) {
              if (event is KeyUpEvent) return KeyEventResult.ignored;
              final handled = switch (event.logicalKey) {
                LogicalKeyboardKey.arrowUp => offset == browse.first,
                LogicalKeyboardKey.arrowDown => index == feed.count,
                LogicalKeyboardKey.arrowLeft => GcGroupsPane.focusSelected(
                  context,
                ),
                _ => false,
              };
              return handled ? KeyEventResult.handled : KeyEventResult.ignored;
            },
            child: _Choice(
              identity: (group: false, id: entry.id),
              selected: false,
              press: entry.activate,
              builder: (focus) => Container(
                constraints: BoxConstraints(minHeight: roles.target),
                padding: EdgeInsets.all(roles.controlGap),
                decoration: BoxDecoration(
                  color: focus ? cinema.active : null,
                  borderRadius: BorderRadius.all(roles.corner),
                ),
                child: Row(
                  spacing: roles.iconGap,
                  children: [
                    Icon(section.glyph, color: cinema.accent),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            entry.label,
                            maxLines: browse.labelLines,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          if (entry.detail case final text?)
                            Text(
                              text,
                              maxLines: browse.labelLines,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Poster extends StatefulWidget {
  const _Poster({super.key, required this.load, required this.focused});
  final bool focused;
  final Future<GcPosterArtwork?> Function(Future<void>) load;
  @override
  State<_Poster> createState() => _PosterState();
}

class _PosterState extends State<_Poster> {
  final _release = Completer<void>();
  late final image = widget.load(_release.future);

  @override
  void dispose() {
    _release.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = Roles.of(context);
    Widget fallback(GcPosterArtwork? artwork) {
      final explanation = artwork?.explainFailure?.call();
      final icon = Icon(
        Icons.movie_outlined,
        size: r.brandExtent,
        color: cinema.muted,
      );
      final placeholder = DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [cinema.active, cinema.nav],
          ),
        ),
        child: Center(
          child: widget.focused && explanation != null
              ? Padding(
                  padding: EdgeInsets.all(r.controlGap),
                  child: LayoutBuilder(
                    builder: (context, box) => FittedBox(
                      fit: BoxFit.scaleDown,
                      child: SizedBox(
                        width: box.maxWidth,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          spacing: r.iconGap,
                          children: [
                            icon,
                            Text(
                              explanation,
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                )
              : icon,
        ),
      );
      if (explanation == null || widget.focused) return placeholder;
      return Tooltip(message: explanation, child: placeholder);
    }

    return FutureBuilder<GcPosterArtwork?>(
      future: image,
      builder: (_, snapshot) {
        final artwork = snapshot.data;
        final bytes = artwork?.bytes;
        if (bytes == null || bytes.isEmpty) return fallback(artwork);
        return Image(
          image: ResizeImage(
            MemoryImage(bytes),
            width: browse.posterPixels,
            height: browse.posterHeightPixels,
            policy: ResizeImagePolicy.fit,
          ),
          fit: BoxFit.cover,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => fallback(artwork),
        );
      },
    );
  }
}

class _GroupEditor extends StatefulWidget {
  const _GroupEditor(
    this.title,
    this.selected,
    this.index,
    this.select,
    this.rows,
    this.menuFocus,
    this.menu,
  );
  final String title;
  final String? selected;
  final int index;
  final void Function(String) select;
  final List<_Group> Function(int, int) rows;
  final FocusNode menuFocus;
  final Widget menu;
  @override
  State<_GroupEditor> createState() => _EditorState();
}

class _EditorState extends State<_GroupEditor> {
  final _scroll = ScrollController();
  final _list = FocusNode();
  final _pages = <int, List<_Group>>{};
  bool _focused = false;
  double _extent = browse.first.toDouble();
  double? _viewport;
  _Group? _row(int index) {
    if (index < browse.first) return null;
    final start = index ~/ browse.groupRows * browse.groupRows;
    final batch = _pages[start] ??= widget.rows(start, browse.groupRows);
    if (_pages.length > browse.cache) _pages.remove(_pages.keys.first);
    return index - start < batch.length ? batch[index - start] : null;
  }

  void _reveal() {
    if (!mounted || !_scroll.hasClients || widget.selected == null) return;
    final start = widget.index * _extent;
    final bottom = start + _extent - _scroll.position.viewportDimension;
    if (_scroll.offset > start)
      _scroll.jumpTo(start);
    else if (_scroll.offset < bottom)
      _scroll.jumpTo(bottom);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      (widget.selected == null ? widget.menuFocus : _list).requestFocus();
      _reveal();
    });
  }

  @override
  void didUpdateWidget(_GroupEditor old) {
    super.didUpdateWidget(old);
    _pages.clear();
    if (old.index != widget.index ||
        old.selected != widget.selected ||
        old.menu.key != widget.menu.key)
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  void _move(int delta) {
    final row = _row(widget.index + delta);
    if (row != null) widget.select(row.id);
  }

  void _menu() {
    widget.menuFocus.requestFocus();
    _reveal();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _list.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    final scaled = MediaQuery.textScalerOf(context).scale(roles.target);
    if (scaled != _extent) {
      _extent = scaled;
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
    return SafeArea(
      minimum: roles.pageInsets,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: roles.panelInset,
        children: [
          Text(widget.title, style: Theme.of(context).textTheme.headlineSmall),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: roles.cardGap,
              children: [
                Expanded(
                  child: Focus(
                    focusNode: _list,
                    canRequestFocus: widget.selected != null,
                    onFocusChange: (value) => setState(() => _focused = value),
                    onKeyEvent: (_, event) {
                      if (event is KeyUpEvent) return KeyEventResult.ignored;
                      switch (event.logicalKey) {
                        case LogicalKeyboardKey.arrowDown:
                          _move(browse.step);
                        case LogicalKeyboardKey.arrowUp:
                          _move(-browse.step);
                        case LogicalKeyboardKey.arrowRight ||
                            LogicalKeyboardKey.select ||
                            LogicalKeyboardKey.enter:
                          _menu();
                        default:
                          return KeyEventResult.ignored;
                      }
                      return KeyEventResult.handled;
                    },
                    child: ListViewport(
                      child: NotificationListener<ScrollMetricsNotification>(
                        onNotification: (event) {
                          if (_viewport != event.metrics.viewportDimension) {
                            _viewport = event.metrics.viewportDimension;
                            WidgetsBinding.instance.addPostFrameCallback(
                              (_) => _reveal(),
                            );
                          }
                          return false;
                        },
                        child: ListView.builder(
                          key: const ValueKey('editable-groups'),
                          controller: _scroll,
                          itemExtent: _extent,
                          itemBuilder: (context, index) {
                            final row = _row(index);
                            if (row == null) return null;
                            final active = row.id == widget.selected;
                            return Semantics(
                              selected: active,
                              button: true,
                              child: InkWell(
                                key: ValueKey(row.id),
                                canRequestFocus: false,
                                onTap: () {
                                  widget.select(row.id);
                                  _list.requestFocus();
                                },
                                child: Container(
                                  alignment: Alignment.centerLeft,
                                  padding: EdgeInsets.symmetric(
                                    horizontal: roles.panelInset,
                                  ),
                                  decoration: BoxDecoration(
                                    color: active
                                        ? cinema.active
                                        : cinema.groups,
                                    border: active && _focused
                                        ? Border.all(
                                            color: cinema.highlight,
                                            width: roles.outline,
                                          )
                                        : null,
                                    borderRadius: BorderRadius.all(
                                      roles.corner,
                                    ),
                                  ),
                                  child: Row(
                                    spacing: roles.iconGap,
                                    children: [
                                      if (active)
                                        Icon(Icons.check, color: cinema.accent),
                                      if (row.locked)
                                        const Icon(
                                          Icons.lock_outline,
                                          semanticLabel: 'Locked',
                                        ),
                                      Expanded(
                                        child: Text(
                                          row.label,
                                          maxLines: browse.step,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(context)
                                              .textTheme
                                              .titleMedium,
                                        ),
                                      ),
                                      if (row.hidden)
                                        Text(
                                          'Hidden',
                                          style: Theme.of(context)
                                              .textTheme
                                              .labelLarge,
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: browse.groupWidth,
                  child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
                        _list.requestFocus();
                        _reveal();
                      },
                    },
                    child: ListViewport(
                      child: SingleChildScrollView(
                        child: ListFocus.column(
                          child: FocusRing.retainActionFocus(widget.menu),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
