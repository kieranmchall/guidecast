import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show
        BuildContext,
        FocusNode,
        State,
        StatefulWidget,
        UniqueKey,
        ValueKey,
        Widget;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder;
import 'package:library_application/search.dart';
import 'package:library_domain/search.dart';

sealed class _Intent {}

final class _Window extends _Intent {
  _Window(this.view);
  final SearchView view;
}

final class _Select extends _Intent {
  _Select(this.view, this.hit);
  final SearchView view;
  final SearchHit hit;
}

final class _SearchBloc extends Bloc<_Intent, SearchView> {
  _SearchBloc(this.search) : super(SearchView(SearchQuery(''))) {
    on<_Intent>((event, emit) {
      switch (event) {
        case _Window(:final view):
          if (search.current(view)) emit(view);
        case _Select(:final view, :final hit):
          if (search.select(view, hit)) _open.add(event);
      }
    }, transformer: (events, mapper) => events.asyncExpand(mapper));
    search.start((view) => add(_Window(view)));
  }
  final SearchLibrary search;
  final _open = StreamController<_Select>.broadcast(sync: true);
  @override
  Future<void> close() async {
    await search.close();
    await super.close();
    await _open.close();
  }
}

final class _Matches implements GcResultFeed {
  _Matches(this.count, this.card, this.reveal);
  @override
  final int count;
  @override
  final Widget? Function(int index) card;
  @override
  final void Function(int first, int last) reveal;
}

/// Search remains mounted beneath detail and preview routes.
class LibrarySearch extends StatefulWidget {
  const LibrarySearch({
    super.key,
    required this.source,
    required this.loadPoster,
    required this.field,
    required this.back,
    required this.open,
  });
  final SearchSource source;
  final GcPosterLoader Function(SearchHit hit) loadPoster;
  final FocusNode field;
  final void Function() back;
  final Future<void> Function(BuildContext, SearchHit) open;
  @override
  State<LibrarySearch> createState() => _SearchState();
}

class _SearchState extends State<LibrarySearch> {
  late _SearchBloc _bloc;
  late StreamSubscription<_Select> _opens;
  bool _opening = false;
  final _opener = FocusNode();
  SearchHit? _anchor;
  // Rebuilding a focused card on a page read can reveal it again even
  // after the user has scrolled away. Retain only unchanged cards within
  // the current bounded windows. Inherited text and layout still update.
  final _cards = <SearchHit, ({Widget card, FocusNode? focus})>{};
  final _positions = <SearchKind, GcResultMemory>{};
  SearchQuery? _generation;
  bool _restore = false;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  @override
  void didUpdateWidget(LibrarySearch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.source, widget.source)) return;
    _detach();
    _attach();
  }

  void _attach() {
    _opening = false;
    _anchor = null;
    _cards.clear();
    _positions.clear();
    _restore = false;
    final owner = _bloc = _SearchBloc(SearchLibrary(widget.source));
    _opens = _bloc._open.stream.listen((selection) async {
      final hit = selection.hit;
      if (_opening || !mounted) return;
      _opening = true;
      try {
        await widget.open(context, hit);
      } catch (error) {
        owner.search.failed(selection.view, error);
      } finally {
        if (mounted && identical(_bloc, owner)) {
          setState(() {
            _opening = false;
            _anchor = hit;
            _restore = true;
          });
        }
      }
    });
  }

  void _detach() {
    unawaited(_opens.cancel());
    unawaited(_bloc.close());
  }

  @override
  void dispose() {
    _detach();
    _opener.dispose();
    super.dispose();
  }

  Widget _results(SearchView view) => GcSectionsList(
    children: [
      for (final kind in SearchKind.values)
        if (view.rows[kind] case final row?) _row(view, kind, row),
    ],
  );

  Widget _row(SearchView view, SearchKind kind, SearchWindow row) {
    final memory = _positions.putIfAbsent(kind, GcResultMemory.new);
    final posters = kind == SearchKind.movie || kind == SearchKind.series;
    return GcResultRow(
      key: ValueKey(memory),
      title: switch (kind) {
        SearchKind.channel => 'Channels',
        SearchKind.programme => 'Programmes',
        SearchKind.movie => 'Movies',
        SearchKind.series => 'Series',
      },
      memory: memory,
      posters: posters,
      programmes: kind == SearchKind.programme,
      feed: _Matches(row.count, (index) {
        final hit = row.at(index) ?? _bloc.search.retained(view, kind, index);
        if (hit == null) return null;
        final focus = hit == _anchor ? _opener : null;
        final prior = _cards[hit];
        if (prior != null && prior.focus == focus) return prior.card;
        // Keep titles and station identifiers out of widget diagnostics.
        final key = prior?.card.key ?? UniqueKey();
        final query = view.query;
        void open() {
          final current = _bloc.state;
          if (identical(current.query, query)) _bloc.add(_Select(current, hit));
        }

        final card = switch (kind) {
          SearchKind.channel => GcChannelCard(
            key: key,
            focusNode: focus,
            label: hit.title,
            onPressed: open,
          ),
          SearchKind.movie || SearchKind.series => GcPosterCard(
            key: key,
            artworkKey: key,
            focusNode: focus,
            label: hit.title,
            poster: widget.loadPoster(hit),
            onPressed: open,
          ),
          SearchKind.programme => GcTile(
            inRow: true,
            key: key,
            focusNode: focus,
            label: hit.title,
            detail: hit.start == null
                ? null
                : '${hit.channel} · ${hit.start!.toLocal().toString().split('.').first}',
            symbol: GcSymbol.live,
            onPressed: open,
          ),
        };
        final owner = _bloc.search;
        final tracked = GcResultRow.retainFocus(
          card,
          (active) => owner.focus(query, hit, index, active),
        );
        _cards[hit] = (card: tracked, focus: focus);
        return tracked;
      }, (first, last) => _bloc.search.reveal(view, kind, first, last)),
    );
  }

  @override
  Widget build(BuildContext context) => GcForm(
    key: ValueKey(_bloc),
    children: [
      GcTextField(
        label: 'Search your library',
        focusNode: widget.field,
        onChanged: (text) {
          _positions.clear();
          _anchor = null;
          _bloc.search.edit(text);
        },
      ),
      BlocBuilder<_SearchBloc, SearchView>(
        bloc: _bloc,
        builder: (_, view) {
          if (!identical(_generation, view.query)) {
            _generation = view.query;
            _cards.clear();
          }
          bool contains(SearchHit? hit) =>
              hit != null && _bloc.search.contains(view, hit);
          _cards.removeWhere((hit, _) => !contains(hit));
          if (view.phase != SearchPhase.loading) {
            if (!contains(_anchor)) _anchor = null;
            if (_restore) {
              _restore = false;
              GcFocus.afterLayout(_anchor == null ? widget.field : _opener);
            }
          }
          return GcForm(
            children: [
              switch (view.phase) {
                SearchPhase.loading => const GcStatus(
                  kind: GcStatusKind.loading,
                  message: 'Searching your library…',
                ),
                SearchPhase.empty => const GcStatus(
                  message: 'No titles are visible in your library.',
                ),
                SearchPhase.prompt => const GcStatus(
                  message: 'Type a title or channel name to search saved listings, even offline.',
                ),
                SearchPhase.noMatches => const GcStatus(
                  message: 'No matches. Try a different name.',
                ),
                SearchPhase.unavailable => GcForm(
                  children: [
                    GcStatus(
                      kind: GcStatusKind.error,
                      message: view.failure == SearchFailure.stale
                          ? 'Your library changed. Try the search again. (${view.failure!.code})'
                          : 'Search is unavailable. Check local storage and try again. (${view.failure!.code})',
                    ),
                    GcButton(
                      label: 'Try again',
                      onPressed: _bloc.search.refresh,
                    ),
                  ],
                ),
                SearchPhase.results => _results(view),
              },
            ],
          );
        },
      ),
      GcButton(
        label: 'Back to Home',
        kind: GcButtonKind.secondary,
        onPressed: widget.back,
      ),
    ],
  );
}
