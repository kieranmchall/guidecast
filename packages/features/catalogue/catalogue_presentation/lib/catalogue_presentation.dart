import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, StatelessWidget, ValueKey, Widget;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder, BlocSelector;

sealed class CatalogueIntent {}

final class OpenLibrary extends CatalogueIntent {}

final class RetrySection extends CatalogueIntent {
  RetrySection(this.shelf);
  final Shelf shelf;
}

final class TurnPage extends CatalogueIntent {
  TurnPage(this.shelf, {required this.forward});
  final Shelf shelf;
  final bool forward;
}

final class _Changed extends CatalogueIntent {}

final class _Progress extends CatalogueIntent {
  _Progress(this.progress);
  final ImportProgress progress;
}

final class _Done extends CatalogueIntent {}

typedef SectionView = ({
  ListingPage? page,
  ImportFailure? failure,
  int? staged,
});
typedef LibraryState = Map<Shelf, SectionView>;

/// Subscribe before setup. The queue only reduces events. Import work and
/// database invalidations come back through typed events.
final class CatalogueBloc extends Bloc<CatalogueIntent, LibraryState> {
  CatalogueBloc(this._import) : super(const {}) {
    on<CatalogueIntent>(
      _handle,
      transformer: (events, mapper) => events.asyncExpand(mapper),
    );
  }
  final ImportCatalogue _import;
  StreamSubscription<void>? _changes;
  StreamSubscription<ImportProgress>? _work;
  final _queue = <Shelf>{};
  bool _closed = false;

  void _send(CatalogueIntent event) {
    if (!_closed) add(event);
  }

  void _start([Shelf? retry]) {
    _work = _import(retry: retry).listen(
      (progress) => _send(_Progress(progress)),
      onDone: () => _send(_Done()),
    );
  }

  SectionView _read(Shelf shelf, {bool? forward}) {
    final old = state[shelf];
    final page = old?.page;
    try {
      final next = page == null
          ? _import.read(shelf)
          : forward == null
          ? _import.read(shelf, page.offset)
          : _import.next(page, forward: forward);
      return (page: next, failure: old?.failure, staged: old?.staged);
    } on ImportFailure catch (error) {
      return (page: page, failure: error, staged: null);
    }
  }

  void _handle(CatalogueIntent event, Emitter<LibraryState> emit) {
    if (_closed) return;
    final next = {...state};
    switch (event) {
      case OpenLibrary():
        if (_changes != null) return;
        _changes = _import.changes.listen((_) => _send(_Changed()));
        for (final shelf in Shelf.values) {
          next[shelf] = _read(shelf);
        }
        _start();
      case _Changed():
        for (final shelf in Shelf.values) {
          next[shelf] = _read(shelf);
        }
      case RetrySection(:final shelf):
        if (state[shelf]?.failure == null) return;
        next[shelf] = (page: state[shelf]?.page, failure: null, staged: null);
        if (_work == null) {
          _start(shelf);
        } else {
          _queue.add(shelf);
        }
      case _Progress(:final progress):
        final shelf = progress.shelf;
        next[shelf] = progress.complete
            ? _read(shelf)
            : (
                page: state[shelf]?.page,
                failure: progress.failure,
                staged: progress.failure == null ? progress.staged : null,
              );
        if (progress.complete) {
          final view = next[shelf]!;
          next[shelf] = (page: view.page, failure: view.failure, staged: null);
        }
      case TurnPage(:final shelf, :final forward):
        next[shelf] = _read(shelf, forward: forward);
      case _Done():
        _work = null;
        if (_queue.isNotEmpty) {
          final shelf = _queue.first;
          _queue.remove(shelf);
          _start(shelf);
        }
        return;
    }
    emit(Map.unmodifiable(next));
  }

  @override
  Future<void> close() async {
    _closed = true;
    _import.cancel();
    final observations = _changes?.cancel();
    final task = _work?.cancel();
    if (observations != null) await observations;
    if (task != null) await task;
    await super.close();
  }
}

extension on Shelf {
  String get label => switch (this) {
    Shelf.live => 'Live TV',
    Shelf.movies => 'Movies',
    Shelf.series => 'Series',
  };
  GcSymbol get symbol => switch (this) {
    Shelf.live => GcSymbol.live,
    Shelf.movies => GcSymbol.movies,
    Shelf.series => GcSymbol.series,
  };
}

String _progress(Shelf shelf, SectionView? view) {
  final total = view?.page?.total;
  final count = view?.staged;
  final status = view?.failure != null
      ? 'Open to retry'
      : count != null
      ? 'Importing ($count)'
      : total == null
      ? 'Waiting'
      : '$total saved';
  return '${shelf.label} · $status';
}

class LibraryProgress extends StatelessWidget {
  const LibraryProgress({super.key, required this.bloc});
  final CatalogueBloc bloc;
  @override
  Widget build(BuildContext context) =>
      BlocBuilder<CatalogueBloc, LibraryState>(
        bloc: bloc,
        builder: (_, state) {
          final busy = state.values.any((view) => view.staged != null);
          final failed = state.values.any((view) => view.failure != null);
          return GcStatus(
            message: Shelf.values
                .map((shelf) => _progress(shelf, state[shelf]))
                .join('     '),
            kind: failed
                ? GcStatusKind.error
                : busy
                ? GcStatusKind.loading
                : GcStatusKind.info,
          );
        },
      );
}

class CatalogueList extends StatelessWidget {
  const CatalogueList({
    super.key,
    required this.bloc,
    required this.shelf,
    required this.back,
  });
  final CatalogueBloc bloc;
  final Shelf shelf;
  final FocusNode back;

  @override
  Widget build(
    BuildContext context,
  ) => BlocSelector<CatalogueBloc, LibraryState, SectionView?>(
    bloc: bloc,
    selector: (state) => state[shelf],
    builder: (context, view) {
      final page = view?.page;
      final error = view?.failure;
      void navigate(bool forward) {
        bloc.add(TurnPage(shelf, forward: forward));
        GcFocus.afterLayout(back);
      }

      return GcSectionsList(
        children: [
          if (error != null)
            GcForm(
              children: [
                GcStatus(
                  kind: GcStatusKind.error,
                  message: switch (error) {
                    ImportFailure.denied => 'Your provider login was not accepted. Check the account.',
                    ImportFailure.unreachable =>
                      'Provider unreachable. Check your connection.',
                    ImportFailure.blocked =>
                      'Unsafe connection blocked. Check the server address.',
                    ImportFailure.storage =>
                      'Could not save the library. Check available storage.',
                    ImportFailure.malformed =>
                      'The provider returned an invalid listing.',
                    ImportFailure.cancelled => 'Import interrupted.',
                  },
                ),
                GcButton(
                  label: 'Retry ${shelf.label}',
                  onPressed: () {
                    bloc.add(RetrySection(shelf));
                    GcFocus.afterLayout(back);
                  },
                ),
              ],
            )
          else if (page?.total == null || view?.staged != null)
            GcStatus(
              kind: GcStatusKind.loading,
              message: _progress(shelf, view),
            )
          else if (page!.items.isEmpty)
            GcStatus(message: 'Your provider has no ${shelf.label} listings.'),
          if (page != null && page.items.isNotEmpty) ...[
            GcShelf(
              title: page.range,
              fallback: back,
              children: [
                for (final item in page.items)
                  GcTile(
                    key: ValueKey(item.id),
                    label: item.title,
                    symbol: shelf.symbol,
                    detail:
                        item.subtitle ??
                        switch (shelf) {
                          Shelf.live => 'Live channel',
                          Shelf.movies => 'Movie',
                          Shelf.series => 'Series',
                        },
                    onPressed: () => GcConfirmation.ask(
                      context,
                      title: item.title,
                      message: 'Playback requires a connection to your provider. Your saved listings are available offline.',
                      cancel: 'Close',
                    ),
                  ),
              ],
            ),
            if (page.hasPrevious || page.hasMore)
              GcForm(
                children: [
                  if (page.hasPrevious)
                    GcButton(
                      label: 'Previous page',
                      onPressed: () => navigate(false),
                    ),
                  if (page.hasMore)
                    GcButton(
                      label: 'Next page',
                      onPressed: () => navigate(true),
                    ),
                ],
              ),
          ],
        ],
      );
    },
  );
}
