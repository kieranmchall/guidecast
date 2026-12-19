import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, State, StatefulWidget, ValueKey, Widget;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder;
import 'package:library_application/home.dart';
import 'package:library_application/library_application.dart';
import 'package:library_domain/home.dart';
import 'package:library_domain/library_domain.dart';
import 'package:library_domain/search.dart' show SearchFailure;

extension on HomeShelf {
  String get label => switch (this) {
    HomeShelf.unfinished => 'Continue Watching',
    HomeShelf.channels => 'Favourite channels',
    HomeShelf.movies => 'Favourite movies',
    HomeShelf.series => 'Favourite series',
    HomeShelf.newMovies => 'Recently added movies',
    HomeShelf.newSeries => 'Recently added series',
  };
}

typedef _Anchor = (HomeShelf, FavouriteId, String?);

sealed class _Intent {}

final class _Reload extends _Intent {}

final class _Open extends _Intent {
  _Open(this.shelf, this.card);
  final HomeShelf shelf;
  final HomeCard card;
  _Anchor get anchor => (shelf, card.item, card.episode);
}

final class _Failed extends _Intent {
  _Failed(this.failure);
  final SearchFailure failure;
}

typedef _View = ({HomePage page, SearchFailure? activation, Object generation});

final class _HomeBloc extends Bloc<_Intent, _View> {
  _HomeBloc(ObserveHome feed)
    : super((page: feed.read(), activation: null, generation: Object())) {
    on<_Intent>((event, emit) {
      if (_closed) return;
      // Re-read the precise shortcut before dispatch. A removed favourite,
      // completed episode or replaced listing cannot activate a stale press.
      final next = feed.read();
      emit((
        page: next,
        activation: event is _Failed ? event.failure : null,
        generation: event is _Reload ? Object() : state.generation,
      ));
      if (event is _Open &&
          next.shelves[event.shelf]?.contains(event.card) == true) {
        _requests.add(event);
      }
    }, transformer: (events, mapper) => events.asyncExpand(mapper));
    _updates = feed.changes.listen((_) {
      if (!_closed) add(_Reload());
    });
  }

  late final StreamSubscription<void> _updates;
  final _requests = StreamController<_Open>.broadcast(sync: true);
  bool _closed = false;

  @override
  Future<void> close() async {
    _closed = true;
    await _updates.cancel();
    await _requests.close();
    await super.close();
  }
}

/// Personal shelves complement the shell's always-available destinations.
/// The host owns detail and preview routes. Only explicit presses reach it.
class HomeShelves extends StatefulWidget {
  HomeShelves({
    required this.feed,
    required this.fallback,
    required this.open,
    required this.poster,
    this.shortcuts,
  }) : super(key: ValueKey(feed));
  final ObserveHome feed;
  final GcPosterLoader Function(HomeCard) poster;
  final FocusNode fallback;
  final Widget? shortcuts;
  final Future<void> Function(BuildContext, HomeCard) open;

  @override
  State<HomeShelves> createState() => _HomeState();
}

class _HomeState extends State<HomeShelves> {
  late final _bloc = _HomeBloc(widget.feed);
  final _focus = <_Anchor, FocusNode>{};
  late final StreamSubscription<_Open> _requests;
  bool _opening = false;
  _Anchor? _restore;

  @override
  void initState() {
    super.initState();
    _requests = _bloc._requests.stream.listen(_open);
  }

  @override
  void didUpdateWidget(HomeShelves oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A short background pause can end without a database invalidation.
    _bloc.add(_Reload());
  }

  Future<void> _open(_Open request) async {
    if (_opening || !mounted) return;
    _opening = true;
    try {
      await widget.open(context, request.card);
    } catch (error) {
      if (mounted) {
        _bloc.add(
          _Failed(error is SearchFailure ? error : SearchFailure.unknown),
        );
      }
    } finally {
      _opening = false;
      if (mounted) {
        // Route cleanup can finish after the last pop frame. Restore
        // focus in a new layout using the current card identities.
        setState(() => _restore = request.anchor);
      }
    }
  }

  @override
  void dispose() {
    _requests.cancel();
    _bloc.close();
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  Widget _shelf(HomeShelf shelf, List<HomeCard> cards) => GcShelf(
    key: ValueKey(shelf),
    title: shelf.label,
    fallback: widget.fallback,
    children: [for (final card in cards) _card(shelf, card)],
  );

  Widget _card(HomeShelf shelf, HomeCard card) {
    final anchor = (shelf, card.item, card.episode);
    final node = _focus.putIfAbsent(anchor, FocusNode.new);
    if (shelf == HomeShelf.unfinished ||
        shelf == HomeShelf.newMovies ||
        shelf == HomeShelf.newSeries) {
      return GcPosterCard(
        key: ValueKey(node),
        focusNode: node,
        label: card.title,
        artworkKey: ValueKey(_bloc.state.generation),
        poster: widget.poster(card),
        resume: switch (card.position) {
          final position? => (
            item: card.episodeTitle ?? 'Movie',
            progress: 'Resume from ${ManageHistory.time(position)}',
          ),
          null => null,
        },
        onPressed: () => _bloc.add(_Open(shelf, card)),
      );
    }
    return GcTile(
      key: ValueKey(node),
      focusNode: node,
      label: card.title,
      detail: switch (card.item.family) {
        GroupFamily.live => 'Live TV · Preview',
        GroupFamily.movies => 'Movie · Details',
        GroupFamily.series => 'Series · Details',
      },
      symbol: switch (card.item.family) {
        GroupFamily.live => GcSymbol.live,
        GroupFamily.movies => GcSymbol.movies,
        GroupFamily.series => GcSymbol.series,
      },
      onPressed: () => _bloc.add(_Open(shelf, card)),
    );
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<_HomeBloc, _View>(
    bloc: _bloc,
    builder: (_, view) {
      final page = view.page;
      final visible = {
        for (final entry in page.shelves.entries)
          for (final card in entry.value) (entry.key, card.item, card.episode),
      };
      for (final key
          in _focus.keys.where((key) => !visible.contains(key)).toList()) {
        final node = _focus.remove(key)!;
        if (node.hasFocus && !_opening && !page.shelves.containsKey(key.$1)) {
          GcFocus.afterLayout(widget.fallback);
        }
        // Let GcShelf see the old primary focus while choosing a successor.
        scheduleMicrotask(node.dispose);
      }
      if (_restore case final anchor?) {
        _restore = null;
        final first = page.shelves[anchor.$1]?.firstOrNull;
        final fallback = first == null
            ? null
            : _focus[(anchor.$1, first.item, first.episode)];
        GcFocus.afterLayout(_focus[anchor] ?? fallback ?? widget.fallback);
      }
      const recent = {HomeShelf.newMovies, HomeShelf.newSeries};
      return GcSectionsList(
        children: [
          if (page.failures.isNotEmpty || view.activation != null)
            GcForm(
              children: [
                if (view.activation case final error?)
                  GcStatus(
                    kind: GcStatusKind.error,
                    message: error == SearchFailure.stale
                        ? 'Your library changed. Retry Home and select the item again. (HM-${error.code})'
                        : 'Couldn’t open this item. Check local storage and try again. (HM-${error.code})',
                  ),
                for (final failure in page.failures)
                  GcStatus(
                    kind: GcStatusKind.error,
                    message:
                        'Couldn’t load ${failure.shelf.label}. Check local storage and try again. (${failure.code})',
                  ),
                GcButton(
                  label: 'Retry Home',
                  onPressed: () => _bloc.add(_Reload()),
                ),
              ],
            ),
          if (page.shelves.isEmpty && page.failures.isEmpty)
            const GcStatus(
              message:
                  'Save favourites or start a movie or episode to see it here.',
            ),
          for (final entry in page.shelves.entries)
            if (!recent.contains(entry.key)) _shelf(entry.key, entry.value),
          if (widget.shortcuts case final shortcuts?) shortcuts,
          for (final entry in page.shelves.entries)
            if (recent.contains(entry.key)) _shelf(entry.key, entry.value),
        ],
      );
    },
  );
}
