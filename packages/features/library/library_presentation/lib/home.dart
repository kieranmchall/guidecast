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

final class _HomeBloc extends Bloc<_Intent, HomePage> {
  _HomeBloc(ObserveHome feed) : super(feed.read()) {
    on<_Intent>((event, emit) {
      if (_closed) return;
      // Re-read the precise shortcut before dispatch. A removed favourite,
      // completed episode or replaced listing cannot activate a stale press.
      final next = feed.read();
      emit(next);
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
  HomeShelves({required this.feed, required this.fallback, required this.open})
    : super(key: ValueKey(feed));
  final ObserveHome feed;
  final FocusNode fallback;
  final Future<void> Function(BuildContext, HomeCard) open;

  @override
  State<HomeShelves> createState() => _HomeState();
}

class _HomeState extends State<HomeShelves> {
  late final _bloc = _HomeBloc(widget.feed);
  final _focus = <_Anchor, FocusNode>{};
  late final StreamSubscription<_Open> _requests;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    _requests = _bloc._requests.stream.listen(_open);
  }

  Future<void> _open(_Open request) async {
    if (_opening || !mounted) return;
    _opening = true;
    try {
      await widget.open(context, request.card);
    } finally {
      _opening = false;
      if (mounted) {
        final first = _bloc.state.shelves[request.shelf]?.firstOrNull;
        final fallback = first == null
            ? null
            : _focus[(request.shelf, first.item, first.episode)];
        GcFocus.afterLayout(
          _focus[request.anchor] ?? fallback ?? widget.fallback,
        );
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

  Widget _card(HomeShelf shelf, HomeCard card) {
    final anchor = (shelf, card.item, card.episode);
    return GcTile(
      key: ValueKey(anchor),
      focusNode: _focus.putIfAbsent(anchor, FocusNode.new),
      label: card.title,
      detail: switch (card.position) {
        final position? => [
          if (card.episodeTitle case final episode?) episode,
          'Resume from ${ManageHistory.time(position)}',
        ].join(' · '),
        null => switch (card.item.family) {
          GroupFamily.live => 'Live TV · Preview',
          GroupFamily.movies => 'Movie · Details',
          GroupFamily.series => 'Series · Details',
        },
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
  Widget build(BuildContext context) => BlocBuilder<_HomeBloc, HomePage>(
    bloc: _bloc,
    builder: (_, page) {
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
      return GcSectionsList(
        children: [
          if (page.failures.isNotEmpty)
            GcForm(
              children: [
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
            GcShelf(
              key: ValueKey(entry.key),
              title: entry.key.label,
              fallback: widget.fallback,
              children: [
                for (final card in entry.value) _card(entry.key, card),
              ],
            ),
        ],
      );
    },
  );
}
