import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, State, StatefulWidget, ValueKey, Widget;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder;
import 'package:library_application/home.dart';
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

final class _ShelfResults implements GcResultFeed {
  _ShelfResults(this.count, {required this.card, required this.reveal});
  @override
  final int count;
  @override
  final Widget? Function(int index) card;
  @override
  final void Function(int first, int last) reveal;
}

typedef _Anchor = (HomeShelf, FavouriteId, String?);

sealed class _Intent {}

final class _Reload extends _Intent {}

final class _Reveal extends _Intent {
  _Reveal(this.shelf, this.row, this.first, this.last);
  final HomeShelf shelf;
  final HomeWindow row;
  final int first, last;
}

final class _Open extends _Intent {
  _Open(this.shelf, this.card, this.index);
  final int index;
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
  _HomeBloc(ObserveHome feed, int? channelIndex)
    : super((
        page: channelIndex == null
            ? feed.read()
            : feed.restoreChannel(channelIndex),
        activation: null,
        generation: Object(),
      )) {
    on<_Intent>((event, emit) {
      if (_closed) return;
      if (event is _Reveal) {
        if (!identical(state.page.rows[event.shelf], event.row)) return;
        final next = feed.reveal(
          state.page,
          event.shelf,
          event.first,
          event.last,
        );
        if (!identical(state.page, next)) {
          emit((
            page: next,
            activation: state.activation,
            generation: state.generation,
          ));
        }
        return;
      }
      // Re-read the precise shortcut before dispatch. A removed favourite,
      // completed episode or replaced listing cannot activate a stale press.
      // An offscreen keyboard selection can outlive its row's window after
      // a wheel scroll. Centre the validation read on that selection.
      final page =
          event is _Open &&
              state.page.rows[event.shelf]?.at(event.index) == null
          ? feed.reveal(state.page, event.shelf, event.index, event.index)
          : state.page;
      final next = feed.read(page);
      emit((
        page: next,
        activation: event is _Failed ? event.failure : null,
        generation:
            event is _Reload ||
                event is _Open &&
                    next.shelves[event.shelf]?.contains(event.card) != true
            ? Object()
            : state.generation,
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

/// Remember the opener across a visit to Live TV without holding a listing.
final class HomeChannelMemory {
  ({int index, String id, GcResultMemory position})? _opener;
}

/// Personal shelves complement the shell's always-available destinations.
/// The host owns detail and playback routes. Only explicit presses reach it.
class HomeShelves extends StatefulWidget {
  HomeShelves({
    required this.feed,
    required this.fallback,
    required this.open,
    required this.poster,
    this.status,
    this.channels,
  }) : super(key: ValueKey(feed));
  final ObserveHome feed;
  final GcPosterLoader Function(HomeCard) poster;
  final FocusNode fallback;
  final Widget? status;
  final ({
    HomeChannelMemory memory,
    void Function(String id, String title, int index) open,
  })?
  channels;
  final Future<void> Function(BuildContext, HomeCard) open;

  @override
  State<HomeShelves> createState() => _HomeState();
}

class _HomeState extends State<HomeShelves> {
  late final _HomeBloc _bloc;
  final _positions = <HomeShelf, GcResultMemory>{};
  ({HomeShelf shelf, int index, HomeCard card, Object generation})? _retained;
  // Reuse unchanged cards as Search does. Rebuilding a focused ring on
  // every window change would snap the viewport back during wheel travel.
  final _cards = <_Anchor, ({int index, HomeCard card, Widget tile})>{};
  Object? _generation;
  final _focus = <_Anchor, FocusNode>{};
  late final StreamSubscription<_Open> _requests;
  bool _opening = false;
  _Open? _restore;

  @override
  void initState() {
    super.initState();
    final memory = widget.channels?.memory;
    final opener = memory?._opener;
    _bloc = _HomeBloc(widget.feed, opener?.index);
    if (memory != null && opener != null) {
      memory._opener = null;
      // Removing a neighbour can move the opener within the accessible window.
      final row = _bloc.state.page.rows[HomeShelf.channels];
      if (row != null) {
        for (final (index, card) in row.cards.indexed) {
          if (card.item.id != opener.id) continue;
          _positions[HomeShelf.channels] = opener.position;
          _restore = _Open(HomeShelf.channels, card, row.offset + index);
          break;
        }
      }
    }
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
      _positions[request.shelf]?.reveal?.call(request.index);
      final channels = widget.channels;
      if (channels != null && request.shelf == HomeShelf.channels) {
        // Home and the Favourites guide read the same ordered projection.
        // A refresh can move a validated card inside this window.
        final row = _bloc.state.page.rows[request.shelf]!;
        final index = row.offset + row.cards.indexOf(request.card);
        final id = request.card.item.id;
        channels.open(id, request.card.title, index);
        channels.memory._opener = (
          index: index,
          id: id,
          position: _positions[request.shelf]!,
        );
      } else {
        await widget.open(context, request.card);
      }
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
        setState(() => _restore = request);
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

  Widget _shelf(HomeShelf shelf, HomeWindow row, Object generation) =>
      GcShelf.paged(
        key: ValueKey(shelf),
        title: shelf.label,
        fallback: widget.fallback,
        memory: _positions.putIfAbsent(shelf, GcResultMemory.new),
        posters: shelf != HomeShelf.channels,
        channelPreview: shelf == HomeShelf.channels,
        complete: row.complete,
        feed: _ShelfResults(
          row.count,
          card: (index) {
            final prior = _retained;
            final card =
                row.at(index) ??
                (prior != null &&
                        prior.shelf == shelf &&
                        prior.index == index &&
                        identical(prior.generation, generation)
                    ? prior.card
                    : null);
            if (card == null) return null;
            final key = (shelf, card.item, card.episode);
            final cached = _cards[key];
            if (cached != null && cached.card == card && cached.index == index)
              return cached.tile;
            final tile = GcResultRow.retainFocus(_card(shelf, card, index), (
              active,
            ) {
              if (active) {
                _retained = (
                  shelf: shelf,
                  index: index,
                  card: card,
                  generation: generation,
                );
              } else if (_retained?.shelf == shelf &&
                  _retained?.index == index) {
                _retained = null;
              }
            });
            _cards[key] = (index: index, card: card, tile: tile);
            return tile;
          },
          reveal: (first, last) {
            if (mounted && !_bloc.isClosed)
              _bloc.add(_Reveal(shelf, row, first, last));
          },
        ),
      );

  Widget _card(HomeShelf shelf, HomeCard card, int index) {
    final anchor = (shelf, card.item, card.episode);
    final node = _focus.putIfAbsent(anchor, FocusNode.new);
    if (card.item.family == GroupFamily.live) {
      return GcChannelCard(
        preview: true,
        key: ValueKey(node),
        focusNode: node,
        label: card.title,
        detail: 'Watch live',
        onPressed: () => _bloc.add(_Open(shelf, card, index)),
      );
    }
    return GcPosterCard(
      key: ValueKey(node),
      focusNode: node,
      label: card.title,
      artworkKey: ValueKey(_bloc.state.generation),
      poster: widget.poster(card),
      continueWatching: shelf == HomeShelf.unfinished
          ? (rating: card.rating)
          : null,
      onPressed: () => _bloc.add(_Open(shelf, card, index)),
    );
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<_HomeBloc, _View>(
    bloc: _bloc,
    builder: (_, view) {
      final page = view.page;
      FocusNode replacement(HomeShelf shelf, int index) {
        final row = page.rows[shelf];
        if (row == null) return widget.fallback;
        final card = row.at(index) ?? row.cards.last;
        final key = (shelf, card.item, card.episode);
        return _focus.putIfAbsent(key, FocusNode.new);
      }

      final prior = _retained;
      if (prior != null &&
          (!identical(view.generation, prior.generation) ||
              !page.rows.containsKey(prior.shelf))) {
        // A refresh can leave focus unchanged, so there may be no fresh
        // focus callback. Only retain a card revalidated in this generation.
        final fresh = page.rows[prior.shelf]?.at(prior.index);
        _retained = fresh == null || fresh != prior.card
            ? null
            : (
                shelf: prior.shelf,
                index: prior.index,
                card: fresh,
                generation: view.generation,
              );
      }
      final visible = {
        if (_retained case final held?)
          (held.shelf, held.card.item, held.card.episode),
        for (final entry in page.shelves.entries)
          for (final card in entry.value) (entry.key, card.item, card.episode),
      };
      for (final key
          in _focus.keys.where((key) => !visible.contains(key)).toList()) {
        final old = _cards.remove(key);
        final node = _focus.remove(key)!;
        if (node.hasFocus && !_opening) {
          GcFocus.afterLayout(
            old == null ? widget.fallback : replacement(key.$1, old.index),
          );
        }
        // Let GcShelf see the old primary focus while choosing a successor.
        scheduleMicrotask(node.dispose);
      }
      if (!identical(_generation, view.generation)) {
        _generation = view.generation;
        _cards.clear();
      }
      if (_restore case final request?) {
        _restore = null;
        GcFocus.afterLayout(
          _focus[request.anchor] ?? replacement(request.shelf, request.index),
        );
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
          for (final entry in page.rows.entries)
            if (!recent.contains(entry.key))
              _shelf(entry.key, entry.value, view.generation),
          if (widget.status case final status?) status,
          for (final entry in page.rows.entries)
            if (recent.contains(entry.key))
              _shelf(entry.key, entry.value, view.generation),
        ],
      );
    },
  );
}
