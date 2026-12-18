import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, State, StatefulWidget, ValueKey, Widget;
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

/// Search remains mounted beneath detail and preview routes.
class LibrarySearch extends StatefulWidget {
  const LibrarySearch({
    super.key,
    required this.source,
    required this.field,
    required this.back,
    required this.open,
  });
  final SearchSource source;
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
  // Widget diagnostics must never stringify a listing, feed or station.
  final _keys = <SearchHit, Object>{};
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
    _keys.clear();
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
        if (view.page!.hits.any((hit) => hit.kind == kind))
          GcShelf(
            key: ValueKey(kind),
            title: switch (kind) {
              SearchKind.channel => 'Channels',
              SearchKind.programme => 'Programmes',
              SearchKind.movie => 'Movies',
              SearchKind.series => 'Series',
            },
            fallback: widget.field,
            children: [
              for (final hit in view.page!.hits.where(
                (hit) => hit.kind == kind,
              ))
                GcTile(
                  key: ValueKey(_keys.putIfAbsent(hit, Object.new)),
                  focusNode: hit == _anchor ? _opener : null,
                  label: hit.title,
                  detail: hit.start == null
                      ? null
                      : '${hit.channel} · ${hit.start!.toLocal().toString().split('.').first}',
                  symbol: switch (kind) {
                    SearchKind.channel || SearchKind.programme => GcSymbol.live,
                    SearchKind.movie => GcSymbol.movies,
                    SearchKind.series => GcSymbol.series,
                  },
                  onPressed: () => _bloc.add(_Select(view, hit)),
                ),
            ],
          ),
      if (view.page!.more)
        GcButton(
          label: 'More results',
          onPressed: () => _bloc.search.next(view),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) => GcForm(
    key: ValueKey(_bloc),
    children: [
      GcTextField(
        label: 'Search your library',
        focusNode: widget.field,
        onChanged: _bloc.search.edit,
      ),
      BlocBuilder<_SearchBloc, SearchView>(
        bloc: _bloc,
        builder: (_, view) {
          _keys.removeWhere((hit, _) => view.page?.hits.contains(hit) != true);
          if (view.phase != SearchPhase.loading) {
            if (view.page?.hits.contains(_anchor) != true) _anchor = null;
            if (_restore) {
              _restore = false;
              GcFocus.afterLayout(_anchor == null ? widget.field : _opener);
            }
          }
          return GcForm(
            children: [
              if (view.page != null && view.previous)
                GcButton(
                  label: 'Previous results',
                  onPressed: () => _bloc.search.previous(view),
                ),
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
                SearchPhase.noMatches when view.previous => const GcStatus(
                  message: 'No more matches on this page. Return to previous results.',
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
