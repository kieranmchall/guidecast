import 'dart:async';
import 'dart:typed_data';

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

final class SelectGroup extends CatalogueIntent {
  SelectGroup(this.shelf, this.id);
  final Shelf shelf;
  final String? id;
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

final class RefreshLibrary extends CatalogueIntent {}

final class ResumeLibrary extends CatalogueIntent {}

typedef SectionView = ({
  ListingPage? page,
  ImportFailure? failure,
  int? staged,
});
typedef LibraryState = Map<Shelf, SectionView>;

/// Subscribe before setup. The queue only reduces events. Import work and
/// database invalidations come back through typed events.
final class CatalogueBloc extends Bloc<CatalogueIntent, LibraryState> {
  CatalogueBloc(this._refresh) : super(const {}) {
    on<CatalogueIntent>(
      _handle,
      transformer: (events, mapper) => events.asyncExpand(mapper),
    );
  }
  final RefreshCatalogue _refresh;
  ImportCatalogue get _import => _refresh.library;
  StreamSubscription<void>? _changes;
  StreamSubscription<ImportProgress>? _work;

  final _windows = <(Shelf, String?, int), ListingPage>{};

  String? selectedGroup(Shelf shelf) => _groups[shelf];
  Listing? listing(ListingPage page, int index) {
    if (index < ImportCatalogue.firstOffset ||
        index >= (page.total ?? page.items.length) ||
        page.items.isEmpty)
      return null;
    if (index < page.items.length) return page.items[index];
    final offset = index ~/ page.items.length * page.items.length;
    final key = (page.shelf, _groups[page.shelf], offset);
    try {
      final window = _windows[key] ??= _import.read(page.shelf, offset, key.$2);
      if (_windows.length > ImportCatalogue.cachedWindows)
        _windows.remove(_windows.keys.first);
      if (window.offset != offset || index - offset >= window.items.length)
        return null;
      return window.items[index - offset];
    } on ImportFailure {
      return null;
    }
  }

  final _groups = <Shelf, String?>{};
  bool _closed = false;

  void _send(CatalogueIntent event) {
    if (!_closed) add(event);
  }

  SectionView _read(Shelf shelf, {bool? forward, bool reset = false}) {
    _windows.removeWhere((key, _) => key.$1 == shelf);
    final old = state[shelf];
    final page = reset ? null : old?.page;
    final group = _groups[shelf];
    try {
      final next = page == null
          ? _import.first(shelf, group)
          : forward == null
          ? _import.read(shelf, page.offset, group)
          : _import.next(page, forward: forward, group: group);
      return (page: next, failure: old?.failure, staged: old?.staged);
    } on ImportFailure catch (error) {
      // A failed re-read may follow a restriction change.
      return (page: null, failure: error, staged: null);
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
        _work = _refresh.progress.listen(
          (progress) => _send(_Progress(progress)),
        );
        _refresh.request();
      case ResumeLibrary():
        _refresh.request();
        return;
      case RefreshLibrary():
        _refresh.request(manual: true);
        return;
      case _Changed():
        for (final shelf in Shelf.values) {
          next[shelf] = _read(shelf);
        }
      case RetrySection(:final shelf):
        if (state[shelf]?.failure == null) return;
        next[shelf] = (page: state[shelf]?.page, failure: null, staged: null);
        _refresh.request(retry: shelf);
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
      case SelectGroup(:final shelf, :final id):
        if (_groups[shelf] == id) return;
        _groups[shelf] = id;
        next[shelf] = _read(shelf, reset: true);
      case TurnPage(:final shelf, :final forward):
        next[shelf] = _read(shelf, forward: forward);
    }
    emit(Map.unmodifiable(next));
  }

  @override
  Future<void> close() async {
    _closed = true;
    _refresh.dispose();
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
  final total = view?.page?.savedTotal;
  final count = view?.staged;
  final status = view?.failure != null
      ? 'Open to retry'
      : count != null
      ? (total == null ? 'Importing ($count)' : 'Refreshing ($count)')
      : total == null
      ? 'Waiting'
      : '$total saved';
  final updated = view?.page?.updated ?? 'Never updated';
  return '${shelf.label} · $status · $updated';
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
          return GcForm(
            children: [
              GcStatus(
                message: Shelf.values
                    .map((shelf) => _progress(shelf, state[shelf]))
                    .join('\n'),
                kind: failed
                    ? GcStatusKind.error
                    : busy
                    ? GcStatusKind.loading
                    : GcStatusKind.info,
              ),
              GcButton(
                label: 'Refresh library',
                onPressed: () => bloc.add(RefreshLibrary()),
              ),
            ],
          );
        },
      );
}

final class _Listings implements GcListingFeed {
  _Listings({required this.count, required this.itemAt, this.schedule});
  @override
  final int count;
  @override
  final ({
    String id,
    String title,
    String? summary,
    String? detail,
    Future<Uint8List?> Function()? artwork,
  })?
  Function(int)
  itemAt;
  @override
  final List<GcAiring> Function(String, DateTime, DateTime)? schedule;
}

class CatalogueList extends StatelessWidget {
  const CatalogueList({
    super.key,
    required this.bloc,
    required this.shelf,
    required this.back,
    this.onPlay,
    this.continuous = false,
    this.schedule,
    this.preview,
    this.playingId,
    this.allowed,
    this.details = const {},
    this.footer,
  });
  final CatalogueBloc bloc;
  final Shelf shelf;
  final FocusNode back;
  final void Function(String)? onPlay;
  final bool continuous;
  final String? playingId;
  final Widget? preview;
  final List<GcAiring> Function(String id, DateTime from, DateTime until)?
  schedule;
  final bool Function(Listing)? allowed;
  final Map<String, String> details;
  final Widget? footer;

  @override
  Widget build(
    BuildContext context,
  ) => BlocSelector<CatalogueBloc, LibraryState, SectionView?>(
    bloc: bloc,
    selector: (state) => state[shelf],
    builder: (context, view) {
      final page = view?.page;
      final error = view?.failure;
      bool accessible(Listing item) => allowed?.call(item) ?? true;
      if (page != null && page.items.any((item) => !accessible(item))) {
        // The in-memory page may predate the latest synchronous relock.
        return const GcStatus(message: 'Updating visible listings…');
      }
      if (continuous && page != null && page.items.isNotEmpty) {
        return GcCollection(
          key: ValueKey((shelf, bloc.selectedGroup(shelf))),
          section: shelf.symbol,
          title: shelf.label,
          preview: preview,
          playingId: playingId,
          onPlay: onPlay,
          feed: _Listings(
            count: page.total ?? page.items.length,
            schedule: schedule,
            itemAt: (index) {
              final item = bloc.listing(page, index);
              if (item == null || !accessible(item)) return null;
              return (
                id: item.id.providerId,
                title: item.title,
                summary: item.summary,
                detail: item.subtitle,
                artwork: item.artwork,
              );
            },
          ),
        );
      }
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
                    ImportFailure.unexpectedEmpty => 'The provider returned an empty update. Your saved listings are unchanged.',
                    ImportFailure.malformed =>
                      'The provider returned an invalid listing.',
                    ImportFailure.cancelled => 'Import interrupted.',
                  },
                ),
                if (page?.total != null)
                  GcStatus(message: 'Showing saved listings. ${page!.updated}'),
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
            GcStatus(message: 'No visible ${shelf.label} listings.'),
          if (page != null && page.items.isNotEmpty) ...[
            GcShelf(
              key: ValueKey(shelf),
              title: page.range,
              fallback: back,
              children: [
                for (final item in page.items)
                  GcTile(
                    key: ValueKey(item.id),
                    label: item.title,
                    symbol: shelf.symbol,
                    detail:
                        details[item.id.providerId] ??
                        item.subtitle ??
                        switch (shelf) {
                          Shelf.live => 'Live channel',
                          Shelf.movies => 'Movie',
                          Shelf.series => 'Series',
                        },
                    onPressed: () {
                      if (!accessible(item)) return;
                      if (onPlay case final play?) {
                        play(item.id.providerId);
                        return;
                      }
                      GcConfirmation.ask(
                        context,
                        title: 'Playback unavailable',
                        message: 'Playback requires a connection to your provider. Your saved listings are available offline.',
                        cancel: 'Close',
                      );
                    },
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
          if (footer case final Widget component) component,
        ],
      );
    },
  );
}
