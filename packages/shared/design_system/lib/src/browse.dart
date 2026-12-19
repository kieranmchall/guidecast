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
  String Function([GcPosterFailure? failure])? explainFailure,
  ({String? Function() reveal, Stream<void> revoked})? localAddress,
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
  bool Function(GuideBackButton, GuidePress)? _guideBack;
  bool back() => _inside && (_groupList.currentState?.focusAll() ?? false);

  void restore(FocusNode fallback) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final node = _nodes[_last];
      if (node?.context?.mounted == true && node!.canRequestFocus) {
        node.requestFocus();
      } else if (fallback.context?.mounted == true &&
          fallback.canRequestFocus) {
        fallback.requestFocus();
      } else {
        _groupList.currentState?.focusAll();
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

  // Reach the live header without overloading the channel or group edges.
  KeyEventResult _railExit(BuildContext context, _Nav item, KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight ||
        section != GcSymbol.live ||
        item != items.first) {
      return KeyEventResult.ignored;
    }
    for (final node in FocusScope.of(context).traversalDescendants) {
      final target = node.context;
      if (target != null &&
          target.getInheritedWidgetOfExactType<_Scope>()?.memory == memory &&
          target.findAncestorWidgetOfExactType<GcFavourite>()?.compact ==
              true) {
        node.requestFocus();
        target.findRenderObject()?.showOnScreen();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final r = Roles.of(context);
    return Scaffold(
      body: SafeArea(
        // The panes own their internal spacing. Only the system can inset
        // the whole rail, groups and guide or grid.
        child: LayoutBuilder(
          builder: (context, box) {
            final buttons = r.railButtons(box.maxHeight, items.length);
            final shell = Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: r.railWidth,
                  child: ColoredBox(
                    color: cinema.nav,
                    child: Center(
                      child: ListFocus.column(
                        child: ListViewport(
                          child: SingleChildScrollView(
                            primary: false,
                            child: Column(
                              spacing: buttons.gap,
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
                                          minimumSize: Size(
                                            r.target,
                                            buttons.height,
                                          ),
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

/// Keep the selected group and the All visible fallback attached when
/// pointer scrolling takes them out of the lazy list.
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

/// Favourites, All visible and the lazy provider rows share one index space.
/// Focus is independent of selection and never requests a catalogue change.
class _GroupList extends StatefulWidget {
  const _GroupList({super.key, required this.pane});
  final GcGroupsPane pane;
  @override
  State<_GroupList> createState() => _GroupListState();
}

class _GroupListState extends State<_GroupList> {
  GcGroupsPane get pane => widget.pane;
  late GcBrowseMemory _memory;
  final _pages = <int, List<_Group>>{};
  int? _origin, _pending, _last;
  Key _center = UniqueKey();

  int get _all => pane.favouritesGroup == null ? browse.first : browse.step;
  int get _selected => pane.selected == null
      ? _all
      : pane.selected == pane.favouritesGroup
      ? browse.first
      : _all + browse.step + pane.groups.selectedIndex;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _memory = _Scope.of(context) ?? GcBrowseMemory();
  }

  @override
  void didUpdateWidget(_GroupList old) {
    super.didUpdateWidget(old);
    _pages.clear();
    _last = null;
    final previous = _memory._last;
    if (previous == null ||
        !previous.group ||
        _pending != null ||
        _memory._nodes[previous]?.hasFocus != true)
      return;
    // A refresh can remove entire pages, including the focused row.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _memory._last == previous &&
          _memory._nodes[previous] == null) {
        focusSelected();
      }
    });
  }

  List<_Group> _page(int number) {
    final offset = number * browse.groupRows;
    final page = _pages[offset] ??= pane.groups.rows(offset, browse.groupRows);
    if (_pages.length > browse.cache) _pages.remove(_pages.keys.first);
    return page;
  }

  _Group? _read(int index) {
    final position = index - _all - browse.step;
    return _page(position ~/ browse.groupRows)
        .elementAtOrNull(position % browse.groupRows);
  }

  // Locate the last non-empty page only when wrapping upwards. Probing
  // exponentially then bisecting avoids walking every row in a long feed.
  int _end() {
    var low = browse.first, high = browse.step;
    if (_page(low).length < browse.groupRows) return _all + _page(low).length;
    while (_page(high).isNotEmpty) {
      low = high;
      high += high;
    }
    while (low + browse.step < high) {
      final mid = (low + high) >> browse.step;
      if (_page(mid).isEmpty) {
        high = mid;
      } else {
        low = mid;
      }
    }
    return _all + low * browse.groupRows + _page(low).length;
  }

  KeyEventResult _move(int index, KeyEvent event) {
    final button = event.guideButton;
    if (button != null &&
        button != GuideBackButton.left &&
        _memory._guideBack?.call(button, event.guidePress) == true) {
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final from = _pending ?? index;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowUp:
        _focus(from == browse.first ? _last ??= _end() : from - browse.step);
      case LogicalKeyboardKey.arrowDown:
        final next = from + browse.step;
        _focus(next > _all && _read(next) == null ? browse.first : next);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void revealSelected() {
    final target = _memory._nodes[(group: true, id: pane.selected)]?.context;
    if (target != null && target.mounted) {
      for (final policy in [
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ]) {
        Scrollable.ensureVisible(target, alignmentPolicy: policy);
      }
    } else {
      setState(() {
        _pending = null;
        _origin = _selected;
        _center = UniqueKey();
      });
      final center = _center;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _center != center || (_origin ?? _all) <= _all) return;
        final row = _memory._nodes[(group: true, id: pane.selected)]?.context;
        if (row != null && row.mounted) {
          Scrollable.ensureVisible(row, alignment: browse.groupEndAnchor);
        }
      });
    }
  }

  bool focusSelected() => _focus(_selected);
  bool focusAll() => _focus(_all);

  bool _request(int index) {
    final id = index == _all
        ? null
        : index < _all
        ? pane.favouritesGroup
        : _read(index)?.id;
    if (id == null && index != _all) return false;
    final node = _memory._nodes[(group: true, id: id)];
    final target = node?.context;
    if (target == null || !target.mounted || !node!.canRequestFocus)
      return false;
    node.requestFocus();
    // A distant wrap builds the target as the viewport origin. Align the
    // last row to the bottom so the preceding groups fill the space above.
    if (index == _last && index == _origin) {
      Scrollable.ensureVisible(target, alignment: browse.groupEndAnchor);
      return true;
    }
    for (final policy in [
      ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    ]) {
      Scrollable.ensureVisible(target, alignmentPolicy: policy);
    }
    return true;
  }

  bool _focus(int index) {
    if (_pending == null && _request(index)) return true;
    // Rows can wrap. Build around the exact index instead of estimating
    // a pixel offset, coalescing key repeats before the next layout.
    setState(() {
      _pending = _origin = index;
      _center = UniqueKey();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pending != index) return;
      _pending = null;
      if (!_request(index)) _request(_all);
    });
    return true;
  }

  Widget? _row(BuildContext context, int index) {
    final r = Roles.of(context);
    final styles = Theme.of(context).textTheme;
    final saved = index < _all;
    final g = index > _all ? _read(index) : null;
    if (index > _all && g == null) return null;
    final label = saved ? 'Favourites' : g?.label ?? 'All visible';
    final id = saved ? pane.favouritesGroup : g?.id;
    final active = pane.selected == id;
    final select = pane.select;
    final choice = _Choice(
      focus: index == _all ? pane.back : null,
      identity: (group: true, id: id),
      selected: active,
      press: () => select(id),
      builder: (focused) => Container(
        constraints: BoxConstraints(minHeight: r.target),
        padding: EdgeInsets.symmetric(
          horizontal: r.browseInset,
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
            if (saved)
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

    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) => _move(index, event),
      child: _GroupRow(active || index == _all, choice),
    );
  }

  @override
  Widget build(BuildContext context) {
    final origin = _origin;
    final padding = EdgeInsets.symmetric(
      horizontal: Roles.of(context).controlGap,
    );
    final list = origin == null || origin <= _all || _read(origin) == null
        ? ListView.builder(
            key: origin == null
                ? PageStorageKey((pane.title, 'groups'))
                : _center,
            primary: false,
            padding: padding,
            itemBuilder: _row,
          )
        : Padding(
            padding: padding,
            child: CustomScrollView(
              key: ValueKey(_center),
              primary: false,
              center: _center,
              slivers: [
                SliverList.builder(
                  itemCount: origin,
                  itemBuilder: (context, index) =>
                      _row(context, origin - index - browse.step),
                ),
                SliverList.builder(
                  key: _center,
                  itemBuilder: (context, index) =>
                      _row(context, origin + index),
                ),
              ],
            ),
          );
    return _Scope(_memory, child: ListViewport(child: list));
  }
}

enum GuideBackButton { left, escape, remote, browser }

enum GuidePress { down, up, repeat, cancel }

extension GuideBackEvent on KeyEvent {
  GuideBackButton? get guideButton => switch (logicalKey) {
    LogicalKeyboardKey.arrowLeft => GuideBackButton.left,
    LogicalKeyboardKey.escape => GuideBackButton.escape,
    LogicalKeyboardKey.goBack => GuideBackButton.remote,
    LogicalKeyboardKey.browserBack => GuideBackButton.browser,
    _ => null,
  };

  GuidePress get guidePress {
    if (synthesized) return GuidePress.cancel;
    if (this is KeyDownEvent) return GuidePress.down;
    if (this is KeyUpEvent) return GuidePress.up;
    return GuidePress.repeat;
  }
}

extension GuideGroupInput on BuildContext {
  // The grid and group list are siblings. Forward only events that reach
  // this list, so a covered guide cannot intercept another route's Back.
  VoidCallback? listenForGuideBack(
    bool Function(GuideBackButton, GuidePress) handle,
  ) {
    final memory = _Scope.of(this);
    if (memory == null) return null;
    memory._guideBack = handle;
    return () {
      if (memory._guideBack == handle) memory._guideBack = null;
    };
  }
}

class GcGroupsPane extends StatelessWidget {
  /// Reveal a programmatic selection without moving focus from the guide.
  static void revealSelected(BuildContext context) {
    context
        .getInheritedWidgetOfExactType<_Scope>()
        ?.memory
        ._groupList
        .currentState
        ?.revealSelected();
  }

  static bool focusSelected(BuildContext context) {
    final pane = context.findAncestorWidgetOfExactType<GcGroupsPane>();
    if (pane == null) return false;
    final memory = context.getInheritedWidgetOfExactType<_Scope>()?.memory;
    final list = memory?._groupList.currentState;
    if (list != null) return list.focusSelected();
    if (pane.selected != null || pane.back.context == null) return false;
    pane.back.requestFocus();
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
    this.failure,
    required this.child,
  });
  final String title;
  final String? selected, favouritesGroup;
  final FocusNode back;
  final GcGroupFeed groups;
  final void Function(String?) select;
  final Widget? failure;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final r = Roles.of(context);
    final styles = Theme.of(context).textTheme;
    final memory = _Scope.of(context);
    return LayoutBuilder(
      builder: (_, box) => Row(
        children: [
          Container(
            width: (box.maxWidth * r.groupShare).clamp(
              browse.groupMin,
              browse.groupWidth,
            ),
            color: cinema.groups,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.all(r.browseInset),
                  child: Text(
                    title,
                    style: r
                        .navigationTitle(styles)
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                if (failure case final status?)
                  Expanded(child: SingleChildScrollView(child: status))
                else
                  Expanded(
                    child: _GroupList(key: memory?._groupList, pane: this),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsetsDirectional.only(start: r.cardGap),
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
  _PosterState? blockedPoster;
  void attach() {
    if (widget.identity case final anchor?) memory?._nodes[anchor] = node;
  }

  void detach(_Choice old) {
    if (memory?._nodes[old.identity] == (old.focus ?? _own))
      memory?._nodes.remove(old.identity);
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
    // Only the poster at the start of each row can exit the grid,
    // regardless of its vertical offset.
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (widget.leadingPoster &&
            event is! KeyUpEvent &&
            event.logicalKey == LogicalKeyboardKey.arrowLeft &&
            GcGroupsPane.focusSelected(context))
          return KeyEventResult.handled;
        return blockedPoster?.handleKey(event) ?? KeyEventResult.ignored;
      },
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

/// An access-checked catalogue projection. The image owner can cancel work
/// when its consumer is replaced without exposing a network address.
abstract interface class GcPosterLoader {
  String? get detail;
  Future<GcPosterArtwork?> Function(Future<void> released) get load;
}

int _posterColumns(double available, Roles roles) =>
    (available / (roles.posterWidth + roles.cardGap)).round().clamp(
      browse.minPosters,
      browse.maxPosters,
    );

double _posterWidth(double available, Roles roles, int columns) =>
    (available - (columns - browse.step) * roles.cardGap) / columns;

double _posterHeight(
  BuildContext context,
  double width, {
  double viewport = double.infinity,
}) {
  final caption = MediaQuery.textScalerOf(context).scale(browse.posterCaption);
  final height = width / browse.posterRatio + caption;
  // Fit a complete focus ring in a short grid without squeezing the label
  // or losing the artwork. Very small viewports still scroll.
  if (viewport < height && viewport >= caption + Roles.of(context).artExtent) {
    return viewport;
  }
  return height;
}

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
    this.continueWatching,
    this.focusNode,
  });
  final String label;
  final Key artworkKey;
  final GcPosterLoader poster;

  /// Use a natural-height caption with only the title and available rating.
  /// Other shelves and search results use the full catalogue subtitle.
  final ({String? rating})? continueWatching;
  final VoidCallback onPressed;
  final FocusNode? focusNode;

  static double height(BuildContext context) =>
      _posterHeight(context, Roles.of(context).posterWidth);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.constrainWidth(Roles.of(context).posterWidth);
      final compact = continueWatching != null;
      final rating = continueWatching?.rating?.trim();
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
            detail: compact
                ? (rating == null || rating.isEmpty ? null : 'Rating $rating')
                : poster.detail,
            cardHeight: compact ? null : _posterHeight(context, width),
            compact: compact,
            artworkKey: artworkKey,
            load: poster.load,
          ),
        ),
      );
    },
  );
}

Widget _posterPanel(
  BuildContext context, {
  required bool focused,
  required String label,
  required String? detail,
  required Key artworkKey,
  required Future<GcPosterArtwork?> Function(Future<void>) load,
  double? cardHeight,
  bool compact = false,
}) {
  final roles = Roles.of(context);
  final text = Theme.of(context).textTheme;
  final border = Border.all(
    color: focused ? cinema.highlight : cinema.groups,
    width: roles.outline,
  );
  final artwork = _Poster(key: artworkKey, load: load, focused: focused);
  // Grid and result rows use a fixed extent. On Continue Watching, let
  // the caption determine its own height without stretching the artwork.
  final face = SizedBox(
    height: cardHeight == null ? null : cardHeight - border.dimensions.vertical,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (compact)
          AspectRatio(aspectRatio: browse.posterRatio, child: artwork)
        else
          Expanded(child: artwork),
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
    child: face,
  );
}

/// The poster owns the only action. Include its status in the same label.
class _PosterStar extends StatelessWidget {
  const _PosterStar(this.saved);
  final bool saved;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    return Stack(
      children: [
        Positioned.fill(
          child: Opacity(
            opacity: roles.transportOpacity,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: roles.scrim,
                borderRadius: BorderRadius.circular(roles.metadataGap),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.all(roles.metadataGap),
          child: Icon(
            saved ? Icons.star : Icons.star_border,
            size: roles.symbolExtent,
            color: saved ? scheme.primary : scheme.onSurface,
            semanticLabel: saved ? 'In favourites' : 'Not in favourites',
          ),
        ),
      ],
    );
  }
}

class GcCollection extends StatelessWidget {
  const GcCollection({
    super.key,
    required this.section,
    required this.feed,
    this.isFavourite,
    this.group,
    this.header,
    this.footer,
  });
  final GcSymbol section;
  final String? group;
  final GcListingFeed feed;

  /// A missing or unknown status leaves the artwork unmarked.
  final bool? Function(String id)? isFavourite;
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
                  mainAxisExtent: _posterHeight(
                    context,
                    width,
                    viewport: box.viewportMainAxisExtent,
                  ),
                ),
                itemBuilder: (context, index) {
                  final entry = posters.itemAt(index);
                  if (entry == null) return const SizedBox.shrink();
                  final saved = isFavourite?.call(entry.id);
                  // Compare the exact cell against the full feed. A short
                  // last row must not pull a higher column sideways.
                  return Focus(
                    canRequestFocus: false,
                    onKeyEvent: (_, event) {
                      if (event is KeyUpEvent) return KeyEventResult.ignored;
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
                    child: _Choice(
                      leadingPoster: index % columns == browse.first,
                      identity: (group: false, id: entry.id),
                      selected: false,
                      press: entry.activate,
                      builder: (focused) => Stack(
                        fit: StackFit.expand,
                        children: [
                          _posterPanel(
                            context,
                            focused: focused,
                            label: entry.label,
                            detail: entry.detail,
                            artworkKey: ValueKey((posters, entry.id)),
                            load: (released) => posters.poster(index, released),
                          ),
                          if (saved != null)
                            PositionedDirectional(
                              top: roles.controlGap,
                              end: roles.controlGap,
                              child: _PosterStar(saved),
                            ),
                        ],
                      ),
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
  late final image = _load();
  _ChoiceState? _choice;
  _PosterDetails? _details;
  Timer? _hold;
  LogicalKeyboardKey? _pressed;

  Future<GcPosterArtwork?> _load() async {
    final artwork = await widget.load(_release.future);
    final address = artwork?.localAddress;
    final explanation = artwork?.explainFailure;
    if (mounted && address != null && explanation != null) {
      _choice = context.findAncestorStateOfType<_ChoiceState>();
      _choice?.blockedPoster = this;
      _details = _PosterDetails(address, explanation());
    }
    return artwork;
  }

  Future<void> _open() async {
    if (!mounted) return;
    final node = _choice?.node;
    if (node == null) return;
    if (!node.hasFocus) {
      node.requestFocus();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    await _details?.open(context);
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      node.requestFocus();
    }
  }

  // Preserve ordinary title activation. Wait for release so repeats from
  // holding OK cannot activate Show URL on the newly opened dialog.
  KeyEventResult handleKey(KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.keyI || key == LogicalKeyboardKey.info) {
      if (event is KeyDownEvent) _open();
      return KeyEventResult.handled;
    }
    if (key != LogicalKeyboardKey.enter && key != LogicalKeyboardKey.select) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      _pressed = key;
      _hold?.cancel();
      _hold = Timer(posterDetailsHold, () => _hold = null);
    } else if (event is KeyUpEvent && _pressed == key) {
      _pressed = null;
      if (_hold == null) {
        _open();
      } else {
        _hold?.cancel();
        _choice?.widget.press();
      }
    }
    return KeyEventResult.handled;
  }

  @override
  void didUpdateWidget(_Poster oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.focused) {
      _pressed = null;
      _hold?.cancel();
    }
  }

  @override
  void dispose() {
    if (_choice?.blockedPoster == this) _choice?.blockedPoster = null;
    _hold?.cancel();
    _details?.dispose();
    _release.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = Roles.of(context);
    Widget fallback(GcPosterArtwork? artwork, [GcPosterFailure? failure]) {
      final explanation = artwork?.explainFailure?.call(failure);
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
                            if (_details == null) icon,
                            Text(
                              explanation,
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            if (_details != null)
                              ExcludeFocus(
                                child: TextButton(
                                  onPressed: _open,
                                  child: Text(
                                    r.tv
                                        ? 'Details · Hold OK'
                                        : 'Details · Hold Enter',
                                    textAlign: TextAlign.center,
                                  ),
                                ),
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
      return Tooltip(
        message: explanation,
        child: _details == null
            ? placeholder
            : GestureDetector(
                onSecondaryTap: _open,
                onLongPress: _open,
                child: placeholder,
              ),
      );
    }

    return FutureBuilder<GcPosterArtwork?>(
      future: image,
      builder: (_, snapshot) {
        final artwork = snapshot.data;
        final bytes = artwork?.bytes;
        if (bytes == null || bytes.isEmpty) return fallback(artwork);
        return Image(
          image: _StaticPoster(bytes),
          fit: BoxFit.cover,
          excludeFromSemantics: true,
          errorBuilder: (_, error, _) => fallback(
            artwork,
            error is GcPosterFailure ? error : GcPosterFailure.malformed,
          ),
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
    if (old.selected != null && widget.selected == null) {
      GcFocus.afterLayout(widget.menuFocus);
    }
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
    final list = Focus(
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
              WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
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
                    padding: EdgeInsets.symmetric(horizontal: roles.panelInset),
                    decoration: BoxDecoration(
                      color: active ? cinema.active : cinema.groups,
                      border: active && _focused
                          ? Border.all(
                              color: cinema.highlight,
                              width: roles.outline,
                            )
                          : null,
                      borderRadius: BorderRadius.all(roles.corner),
                    ),
                    child: Row(
                      spacing: roles.iconGap,
                      children: [
                        if (active) Icon(Icons.check, color: cinema.accent),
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
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        if (row.hidden)
                          Text(
                            'Hidden',
                            style: Theme.of(context).textTheme.labelLarge,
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
    );
    final menu = CallbackShortcuts(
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
    );
    return Scaffold(
      body: SafeArea(
        minimum: roles.pageInsets,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: roles.panelInset,
          children: [
            Text(
              widget.title,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final stacked =
                      box.maxWidth <
                      browse.groupWidth +
                          MediaQuery.textScalerOf(context)
                              .scale(browse.groupWidth);
                  return Flex(
                    direction: stacked ? Axis.vertical : Axis.horizontal,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: roles.cardGap,
                    children: [
                      Expanded(child: list),
                      if (stacked)
                        Expanded(child: menu)
                      else
                        SizedBox(width: browse.groupWidth, child: menu),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
