part of 'navigation.dart';

typedef GcAiring = ({String title, DateTime start, DateTime stop});
typedef _Entry = ({
  String id,
  String title,
  String? summary,
  String? detail,
  Future<Uint8List?> Function()? artwork,
});
typedef _Group = ({String id, String label, bool locked});
typedef _Nav = ({
  String label,
  GcSymbol icon,
  VoidCallback open,
  FocusNode? focus,
});

/// A windowed source of group labels and restrictions.
abstract interface class GcGroupFeed {
  List<_Group> Function(int offset, int limit) get rows;
}

/// The view owns all geometry. The feature supplies only catalogue content.
abstract interface class GcListingFeed {
  int get count;
  _Entry? Function(int index) get itemAt;
  List<GcAiring> Function(String, DateTime, DateTime)? get schedule;
}

class GcBrowseShell extends StatelessWidget {
  const GcBrowseShell({
    super.key,
    required this.section,
    required this.title,
    required this.items,
    required this.child,
  });
  final GcSymbol section;
  final String title;
  final List<_Nav> items;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final r = Roles.of(context);
    final full = const {
      GcSymbol.live,
      GcSymbol.movies,
      GcSymbol.series,
    }.contains(section);
    return Scaffold(
      backgroundColor: cinema.background,
      body: SafeArea(
        child: Row(
          children: [
            SizedBox(
              width: MediaQuery.sizeOf(context).width < browse.compact
                  ? browse.narrowRail
                  : browse.rail,
              child: ColoredBox(
                color: cinema.nav,
                child: Center(
                  child: SingleChildScrollView(
                    primary: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: r.controlGap,
                      children: [
                        for (final item in items)
                          IconButton(
                            tooltip: item.label,
                            focusNode: item.focus,
                            autofocus:
                                section == GcSymbol.home &&
                                item.icon == section,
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
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: full ? child : GcPage(title: title, body: child),
            ),
          ],
        ),
      ),
    );
  }
}

class GcGroupsPane extends StatelessWidget {
  const GcGroupsPane({
    super.key,
    required this.title,
    required this.selected,
    required this.back,
    required this.groups,
    required this.select,
    required this.manage,
    required this.child,
  });
  final String title;
  final String? selected;
  final FocusNode back;
  final GcGroupFeed groups;
  final void Function(String?) select;
  final VoidCallback manage;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final r = Roles.of(context);
    final styles = Theme.of(context).textTheme;
    final pages = <int, List<_Group>>{};
    Widget? group(BuildContext context, int index) {
      final first = index == browse.first;
      _Group? g;
      if (!first) {
        final pos = index - browse.step;
        final offset = pos ~/ browse.groupRows * browse.groupRows;
        final batch = pages[offset] ??= groups.rows(offset, browse.groupRows);
        if (pages.length > browse.cache) pages.remove(pages.keys.first);
        if (pos - offset >= batch.length) return null;
        g = batch[pos - offset];
      }
      final label =
          g?.label ?? (title == 'Live TV' ? 'All channels' : 'All titles');
      final active = selected == g?.id;
      return _Choice(
        focus: first ? back : null,
        selected: active,
        press: () => select(g?.id),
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
    }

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
                Expanded(
                  child: ListView.builder(
                    primary: false,
                    padding: EdgeInsets.symmetric(horizontal: r.controlGap),
                    itemBuilder: group,
                  ),
                ),
                TextButton.icon(
                  onPressed: manage,
                  icon: const Icon(Icons.tune),
                  label: const Text('Manage groups'),
                ),
              ],
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _Choice extends StatefulWidget {
  const _Choice({
    super.key,
    this.focus,
    this.selected = false,
    this.highlight,
    required this.press,
    required this.builder,
  });
  final Widget Function(bool) builder;
  final FocusNode? focus;
  final VoidCallback press;
  final VoidCallback? highlight;
  final bool selected;
  @override
  State<_Choice> createState() => _ChoiceState();
}

class _ChoiceState extends State<_Choice> {
  bool focused = false, hover = false;
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: widget.selected,
    child: InkWell(
      focusNode: widget.focus,
      onTap: widget.press,
      onFocusChange: (v) {
        setState(() => focused = v);
        if (v) {
          widget.highlight?.call();
          Scrollable.ensureVisible(
            context,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          );
        }
      },
      onHover: (v) {
        setState(() => hover = v);
        if (v) widget.highlight?.call();
      },
      child: widget.builder(focused || hover),
    ),
  );
}

class GcCinema {
  static Future<void> open(
    BuildContext context,
    GcVideoSurface surface,
    Stream<bool> visible,
  ) async {
    await showDialog<void>(
      context: context,
      useSafeArea: false,
      builder: (context) => _Cinema(surface, visible),
    );
  }
}

class _Cinema extends StatefulWidget {
  const _Cinema(this.surface, this.visible);
  final GcVideoSurface surface;
  final Stream<bool> visible;
  @override
  State<_Cinema> createState() => _CinemaState();
}

class _CinemaState extends State<_Cinema> {
  late final StreamSubscription<bool> sub;
  void exit() {
    if (mounted && ModalRoute.of(context)?.isCurrent == true)
      Navigator.of(context).pop();
  }

  @override
  void initState() {
    super.initState();
    sub = widget.visible.listen((value) {
      if (!value) exit();
    }, onDone: exit);
  }

  @override
  void dispose() {
    sub.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GcVideoSlot(
    surface: widget.surface,
    fullScreen: true,
    label: 'Back to guide',
    onPressed: exit,
  );
}

class GcCollection extends StatefulWidget {
  const GcCollection({
    super.key,
    required this.section,
    required this.title,
    required this.feed,
    this.onPlay,
    this.preview,
    this.playingId,
  });
  final GcSymbol section;
  final String title;
  final GcListingFeed feed;
  final ValueChanged<String>? onPlay;
  final Widget? preview;
  final String? playingId;

  @override
  State<GcCollection> createState() => _CollectionState();
}

String _clock(DateTime value) {
  final local = value.toLocal();
  return '${local.hour.toString().padLeft(browse.clockDigits, '0')}:${local.minute.toString().padLeft(browse.clockDigits, '0')}';
}

class _CollectionState extends State<GcCollection> {
  int current = browse.first;
  Duration offset = Duration.zero;
  GcAiring? focused;
  String? owner;
  void select(int i, _Entry entry, [GcAiring? show]) {
    if (current != i || owner != entry.id || focused?.start != show?.start) {
      setState(() {
        current = i;
        owner = entry.id;
        focused = show;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = Roles.of(context);
    final styles = Theme.of(context).textTheme;
    final selected = widget.feed.itemAt(
      current.clamp(browse.first, widget.feed.count - browse.step),
    );
    if (widget.section != GcSymbol.live) {
      return Padding(
        padding: EdgeInsets.all(r.panelInset),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    selected?.title ?? widget.title,
                    maxLines: browse.singleLine,
                    overflow: TextOverflow.ellipsis,
                    style: styles.headlineSmall,
                  ),
                ),
                Text(
                  '${widget.feed.count} titles',
                  style: styles.labelLarge?.copyWith(color: cinema.muted),
                ),
              ],
            ),
            SizedBox(height: r.controlGap),
            Text(
              [
                if (selected?.detail case final d?) d,
                if (selected?.summary case final s?) s,
              ].join('   •   '),
              maxLines: browse.singleLine,
              overflow: TextOverflow.ellipsis,
              style: styles.bodyMedium?.copyWith(color: cinema.muted),
            ),
            SizedBox(height: r.panelInset),
            Expanded(
              child: LayoutBuilder(
                builder: (_, box) {
                  final cross =
                      (box.maxWidth / (browse.posterWidth + r.cardGap))
                          .round()
                          .clamp(browse.step, browse.maxPosters);
                  final width =
                      (box.maxWidth - (cross - browse.step) * r.cardGap) /
                      cross;
                  return GridView.builder(
                    primary: false,
                    itemCount: widget.feed.count,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cross,
                      mainAxisSpacing: r.cardGap,
                      crossAxisSpacing: r.cardGap,
                      mainAxisExtent:
                          width / browse.posterRatio + browse.posterCaption,
                    ),
                    itemBuilder: (_, i) {
                      final entry = widget.feed.itemAt(i);
                      if (entry == null) return const SizedBox.shrink();
                      return _Choice(
                        key: ValueKey(entry.id),
                        highlight: () => select(i, entry),
                        press: () {
                          select(i, entry);
                          GcConfirmation.ask(
                            context,
                            title: entry.title,
                            message:
                                [entry.detail, entry.summary]
                                    .whereType<String>()
                                    .join('  •  ')
                                    .trim()
                                    .isEmpty
                                ? 'No further details available.'
                                : [
                                    entry.detail,
                                    entry.summary,
                                  ].whereType<String>().join('  •  '),
                            cancel: 'Back',
                          );
                        },
                        builder: (focus) => Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Container(
                                width: double.infinity,
                                clipBehavior: Clip.antiAlias,
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    width: r.outline,
                                    color: focus
                                        ? cinema.highlight
                                        : cinema.clear,
                                  ),
                                  borderRadius: BorderRadius.all(r.corner),
                                ),
                                child: _Artwork(
                                  key: ValueKey(entry.id),
                                  entry: entry,
                                  poster: true,
                                  symbol: widget.section,
                                ),
                              ),
                            ),
                            SizedBox(height: r.controlGap),
                            Text(
                              entry.title,
                              style: styles.titleSmall?.copyWith(
                                color: focus ? cinema.accent : cinema.highlight,
                              ),
                              maxLines: browse.labelLines,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      );
    }
    final now = DateTime.now();
    final start = DateTime(
      now.year,
      now.month,
      now.day,
      now.hour,
      now.minute ~/ browse.timeScale.inMinutes * browse.timeScale.inMinutes,
    ).add(offset);
    final end = start.add(browse.window);
    final programs = <String, List<GcAiring>>{};
    List<GcAiring> times(_Entry e) =>
        programs[e.id] ??= widget.feed.schedule?.call(e.id, start, end) ?? [];
    final airing = selected == null
        ? null
        : times(selected)
              .where(
                (p) => owner == selected.id && focused != null
                    ? p.start == focused!.start
                    : !p.start.isAfter(now) && p.stop.isAfter(now),
              )
              .firstOrNull;
    return LayoutBuilder(
      builder: (_, box) {
        final top = (box.maxHeight * browse.heroShare).clamp(
          browse.empty,
          browse.heroLimit,
        );
        final channel = (box.maxWidth * browse.channelShare).clamp(
          browse.empty,
          browse.channelLimit,
        );
        final timeline = box.maxWidth - channel;
        final span = browse.window.inSeconds;
        final cursor = now.difference(start).inSeconds / span;
        return Column(
          children: [
            SizedBox(
              height: top,
              child: Row(
                children: [
                  SizedBox(
                    width: (top * r.videoRatio).clamp(
                      browse.empty,
                      box.maxWidth * browse.pictureShare,
                    ),
                    child: ColoredBox(
                      color: cinema.screen,
                      child: Center(
                        child:
                            widget.preview ??
                            Icon(
                              Icons.live_tv_outlined,
                              size: r.brandExtent,
                              color: cinema.muted,
                            ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.all(r.panelInset),
                      child: SingleChildScrollView(
                        primary: false,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              selected?.title ?? 'Live TV',
                              style: styles.titleSmall?.copyWith(
                                color: cinema.accent,
                              ),
                              maxLines: browse.singleLine,
                              overflow: TextOverflow.ellipsis,
                            ),
                            SizedBox(height: r.controlGap),
                            Text(
                              airing?.title ?? 'No programme information',
                              style: styles.headlineSmall?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                              maxLines: browse.labelLines,
                              overflow: TextOverflow.ellipsis,
                            ),
                            SizedBox(height: r.controlGap),
                            Text(
                              airing == null
                                  ? 'Select a channel to watch'
                                  : '${_clock(airing.start)} – ${_clock(airing.stop)}',
                              style: styles.bodyLarge?.copyWith(
                                color: cinema.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  Column(
                    children: [
                      ColoredBox(
                        color: cinema.active,
                        child: Row(
                          children: [
                            SizedBox(
                              width: channel,
                              child: Row(
                                children: [
                                  IconButton(
                                    tooltip: 'Earlier',
                                    icon: const Icon(Icons.chevron_left),
                                    onPressed: () => setState(() {
                                      offset -= browse.timeScale;
                                      focused = null;
                                    }),
                                  ),
                                  Expanded(
                                    child: TextButton(
                                      onPressed: () => setState(() {
                                        offset = Duration.zero;
                                        focused = null;
                                      }),
                                      child: Text(
                                        '${browse.labels[now.weekday - browse.step]} ${_clock(now)}',
                                        maxLines: browse.singleLine,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Later',
                                    icon: const Icon(Icons.chevron_right),
                                    onPressed: () => setState(() {
                                      offset += browse.timeScale;
                                      focused = null;
                                    }),
                                  ),
                                ],
                              ),
                            ),
                            for (var i = browse.first; i < browse.ticks; i++)
                              Expanded(
                                child: Padding(
                                  padding: EdgeInsets.only(left: r.controlGap),
                                  child: Text(
                                    _clock(start.add(browse.timeScale * i)),
                                    style: styles.labelLarge,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: ListView.builder(
                          primary: false,
                          itemCount: widget.feed.count,
                          itemExtent: r.tv ? r.target : browse.row,
                          itemBuilder: (_, i) {
                            final entry = widget.feed.itemAt(i);
                            if (entry == null) return const SizedBox.shrink();
                            final active = widget.playingId == entry.id;
                            void play() {
                              select(i, entry);
                              widget.onPlay?.call(entry.id);
                            }

                            Widget cell(GcAiring? p, double width) {
                              return SizedBox(
                                width: width,
                                child: _Choice(
                                  highlight: () => select(i, entry, p),
                                  press: () {
                                    if (p != null &&
                                        p.start.isAfter(DateTime.now())) {
                                      select(i, entry, p);
                                      GcConfirmation.ask(
                                        context,
                                        title: p.title,
                                        message:
                                            '${_clock(p.start)} – ${_clock(p.stop)}',
                                        cancel: 'Back',
                                      );
                                    } else {
                                      play();
                                    }
                                  },
                                  builder: (focus) => Container(
                                    alignment: Alignment.centerLeft,
                                    padding: EdgeInsets.symmetric(
                                      horizontal: r.controlGap,
                                    ),
                                    decoration: BoxDecoration(
                                      color: focus
                                          ? cinema.highlight
                                          : i == current
                                          ? cinema.active
                                          : cinema.cell,
                                      border: Border.all(
                                        color: cinema.background,
                                        width: browse.separator,
                                      ),
                                    ),
                                    child: Text(
                                      p?.title ?? 'No information',
                                      maxLines: browse.singleLine,
                                      overflow: TextOverflow.ellipsis,
                                      style: styles.bodyMedium?.copyWith(
                                        color: focus
                                            ? cinema.background
                                            : p == null
                                            ? cinema.muted
                                            : cinema.highlight,
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }

                            final cells = <Widget>[];
                            int seconds = browse.first;
                            for (final p in times(entry)) {
                              final a = p.start
                                  .difference(start)
                                  .inSeconds
                                  .clamp(seconds, span);
                              final b = p.stop
                                  .difference(start)
                                  .inSeconds
                                  .clamp(a, span);
                              if (a > seconds)
                                cells.add(
                                  cell(null, timeline * (a - seconds) / span),
                                );
                              if (b > a)
                                cells.add(cell(p, timeline * (b - a) / span));
                              seconds = b;
                            }
                            if (seconds < span)
                              cells.add(
                                cell(null, timeline * (span - seconds) / span),
                              );
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(
                                  width: channel,
                                  child: _Choice(
                                    key: ValueKey(entry.id),
                                    selected: active,
                                    highlight: () => select(i, entry),
                                    press: play,
                                    builder: (focus) => Container(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: r.controlGap,
                                      ),
                                      decoration: BoxDecoration(
                                        color: focus
                                            ? cinema.highlight
                                            : i == current
                                            ? cinema.active
                                            : cinema.groups,
                                        border: Border(
                                          bottom: BorderSide(
                                            color: cinema.rule,
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        spacing: r.controlGap,
                                        children: [
                                          Text(
                                            '${i + browse.step}',
                                            style: styles.labelSmall?.copyWith(
                                              color: focus
                                                  ? cinema.background
                                                  : cinema.muted,
                                            ),
                                          ),
                                          if (channel > browse.groupMin)
                                            SizedBox.square(
                                              dimension: r.brandExtent,
                                              child: _Artwork(
                                                key: ValueKey(entry.id),
                                                entry: entry,
                                                poster: false,
                                                symbol: widget.section,
                                              ),
                                            ),
                                          Expanded(
                                            child: Text(
                                              entry.title,
                                              maxLines: browse.labelLines,
                                              overflow: TextOverflow.ellipsis,
                                              style: styles.titleSmall
                                                  ?.copyWith(
                                                    color: focus
                                                        ? cinema.background
                                                        : active
                                                        ? cinema.accent
                                                        : cinema.highlight,
                                                  ),
                                            ),
                                          ),
                                          if (active)
                                            Icon(
                                              Icons.play_arrow,
                                              size: r.cardGap,
                                              color: cinema.accent,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                ...cells,
                              ],
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                  if (cursor >= browse.empty && cursor <= browse.full)
                    Positioned(
                      left: channel + timeline * cursor,
                      top: browse.empty,
                      bottom: browse.empty,
                      child: IgnorePointer(
                        child: Container(
                          width: browse.line,
                          color: cinema.accent,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Artwork extends StatefulWidget {
  const _Artwork({
    super.key,
    required this.entry,
    required this.poster,
    required this.symbol,
  });
  final _Entry entry;
  final bool poster;
  final GcSymbol symbol;
  @override
  State<_Artwork> createState() => _ArtworkState();
}

class _ArtworkState extends State<_Artwork> {
  late final image = widget.entry.artwork?.call();
  @override
  Widget build(BuildContext context) {
    final r = Roles.of(context);
    Widget placeholder() {
      final tone =
          cinema.tones[widget.entry.title.hashCode % cinema.tones.length];
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [tone, cinema.cell],
          ),
        ),
        child: Center(
          child: widget.poster
              ? Padding(
                  padding: EdgeInsets.all(r.panelInset),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        widget.symbol.glyph,
                        color: cinema.muted,
                        size: r.brandExtent,
                      ),
                      SizedBox(height: r.panelInset),
                      Flexible(
                        child: Text(
                          widget.entry.title,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleMedium,
                          maxLines: browse.coverLines,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                )
              : Icon(widget.symbol.glyph, color: cinema.muted, size: r.cardGap),
        ),
      );
    }

    return FutureBuilder<Uint8List?>(
      future: image,
      builder: (_, snapshot) {
        final bytes = snapshot.data;
        if (bytes == null) return placeholder();
        return Image.memory(
          bytes,
          fit: widget.poster ? BoxFit.cover : BoxFit.contain,
          cacheWidth: widget.poster
              ? browse.artSize
              : r.brandExtent.toInt() * browse.logoScale,
          errorBuilder: (_, _, _) => placeholder(),
        );
      },
    );
  }
}
