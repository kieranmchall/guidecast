part of 'navigation.dart';

/// The range callback uses absolute indices. A missing child is waiting
/// for a bounded read, never a recycled card from a different result.
abstract interface class GcResultFeed {
  int get count;
  Widget? Function(int index) get card;
  void Function(int first, int last) get reveal;
}

/// One per result type and search edit. Keep only position across a
/// catalogue refresh, never a widget, listing, query or image.
final class GcResultMemory {
  double _offset = browse.first.toDouble();
  final _row = GlobalKey<_ResultRowState>();

  /// Return to the keyboard selection when it was left offscreen by a wheel
  /// gesture. A compact shelf has no horizontal viewport to reposition.
  void Function(int index)? get reveal => _row.currentState?._reveal;
}

class GcResultRow extends StatefulWidget {
  const GcResultRow({
    super.key,
    required this.title,
    required this.feed,
    required this.memory,
    this.posters = false,
    this.programmes = false,
    this.compact = false,
    this.channelPreview = false,
  });

  /// Keep one focused card mounted while its row scrolls away. The
  /// feed must also retain its record until blur or query invalidation.
  static Widget retainFocus(Widget child, void Function(bool) changed) => Focus(
    key: child.key,
    canRequestFocus: false,
    onFocusChange: changed,
    child: Builder(
      builder: (context) => _GroupRow(Focus.of(context).hasFocus, child),
    ),
  );

  final String title;
  final GcResultFeed feed;
  final GcResultMemory memory;
  final bool posters, programmes, compact, channelPreview;

  @override
  State<GcResultRow> createState() => _ResultRowState();
}

class _ResultRowState extends State<GcResultRow> {
  late final _scroll = ScrollController(
    initialScrollOffset: widget.memory._offset,
    keepScrollOffset: false,
  )..addListener(_schedule);
  bool _scheduled = false;
  late double _step, _revealWidth;

  void _reveal(int index) {
    if (!_scroll.hasClients || !_scroll.position.hasContentDimensions) return;
    final position = _scroll.position;
    final start = index * _step;
    final end = start + _revealWidth;
    final target = start < position.pixels
        ? start
        : end > position.pixels + position.viewportDimension
        ? end - position.viewportDimension
        : position.pixels;
    if (target != position.pixels) {
      // Activating the card can unmount this row before the next frame.
      widget.memory._offset = target.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      _scroll.jumpTo(widget.memory._offset);
    }
  }

  void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || !_scroll.hasClients || widget.feed.count <= browse.first)
        return;
      final position = _scroll.position;
      final end = widget.feed.count - browse.step;
      widget.memory._offset = position.pixels.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      final first = (widget.memory._offset / _step).floor().clamp(
        browse.first,
        end,
      );
      final last =
          ((widget.memory._offset + position.viewportDimension) / _step)
              .floor()
              .clamp(first, end);
      widget.feed.reveal(first, last);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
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
          builder: (context, box) {
            final width = widget.posters
                ? roles.posterWidth
                : roles.shelfWidth(
                    context,
                    box.maxWidth,
                    channelPreview: widget.channelPreview,
                  );
            final height = widget.posters
                ? GcPosterCard.height(context)
                : roles.resultHeight(
                    context,
                    programmes: widget.programmes,
                    channelPreview: widget.channelPreview,
                  );
            _step = width + roles.cardGap;
            // A fully visible preview needs no extra scroll to expose the
            // trailing gap when it opens. Preserve the user's position.
            _revealWidth = widget.channelPreview ? width : _step;
            _schedule();
            return SizedBox(
              height: height,
              child: ListFocus.row(
                child: ListViewport(
                  horizontal: true,
                  child: ListView.builder(
                    primary: false,
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    itemCount: widget.feed.count,
                    itemExtent: _step,
                    itemBuilder: (_, index) {
                      final card = widget.feed.card(index);
                      if (card == null) return const SizedBox.shrink();
                      return Padding(
                        padding: EdgeInsetsDirectional.only(end: roles.cardGap),
                        child: widget.programmes || widget.compact
                            ? Align(
                                alignment: AlignmentDirectional.topStart,
                                child: card,
                              )
                            : card,
                      );
                    },
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}
