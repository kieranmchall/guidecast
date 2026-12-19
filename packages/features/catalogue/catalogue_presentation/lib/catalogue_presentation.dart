import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show
        BuildContext,
        FocusNode,
        StatelessWidget,
        StatefulWidget,
        State,
        ValueKey,
        Widget;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder, BlocSelector;

part 'poster.dart';
part 'series.dart';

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

final class _Changed extends CatalogueIntent {}

final class _LocalFailure extends CatalogueIntent {
  _LocalFailure(this.page, [this.issue]);
  final ImportIssue? issue;
  final ListingPage page;
}

final class _Progress extends CatalogueIntent {
  _Progress(this.progress);
  final ImportProgress progress;
}

final class RefreshLibrary extends CatalogueIntent {}

final class ResumeLibrary extends CatalogueIntent {}

typedef SectionView = ({
  ListingPage? page,
  ImportFailure? failure,
  ImportIssue? issue,
  int? staged,
});
typedef LibraryState = Map<Shelf, SectionView>;

/// Subscribe before setup. The queue only reduces events. Import work and
/// database invalidations come back through typed events.
final class CatalogueBloc extends Bloc<CatalogueIntent, LibraryState> {
  CatalogueBloc(this._refresh, {this.titles}) : super(const {}) {
    on<CatalogueIntent>(
      _handle,
      transformer: (events, mapper) => events.asyncExpand(mapper),
    );
  }
  final RefreshCatalogue _refresh;
  final BrowseTitles? titles;
  _TitleBloc? _openDetails;
  void concealDetails() {
    _openDetails?.revoke();
  }

  ImportCatalogue get _import => _refresh.library;
  StreamSubscription<void>? _changes;
  StreamSubscription<ImportProgress>? _work;

  // A later successful read clears only the read error. Another section
  // publishing must not acknowledge a failed download for this one.
  final _failedImports = <Shelf, ImportProgress>{};
  final _unreadable = <Shelf>{};
  final _windows = <(Shelf, String?, int), ListingPage>{};

  String? selectedGroup(Shelf shelf) => _groups[shelf];
  Listing? listing(ListingPage page, int index) {
    if (_unreadable.contains(page.shelf) ||
        index < page.offset ||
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
    } on ImportIssue catch (issue) {
      if (_unreadable.add(page.shelf)) _send(_LocalFailure(page, issue));
      return null;
    } on ImportFailure {
      if (_unreadable.add(page.shelf)) _send(_LocalFailure(page));
      return null;
    }
  }

  final _groups = <Shelf, String?>{};
  bool _closed = false;

  void _send(CatalogueIntent event) {
    if (!_closed) add(event);
  }

  SectionView _read(Shelf shelf) {
    _unreadable.remove(shelf);
    _windows.removeWhere((key, _) => key.$1 == shelf);
    final old = state[shelf];
    try {
      final next = _import.first(shelf, _groups[shelf]);
      return (
        page: next,
        failure: _failedImports[shelf]?.failure,
        issue: _failedImports[shelf]?.issue,
        staged: old?.staged,
      );
    } on ImportIssue catch (issue) {
      _unreadable.add(shelf);
      return (page: null, failure: issue.failure, issue: issue, staged: null);
    } on ImportFailure catch (error) {
      _unreadable.add(shelf);
      // A failed re-read may follow a restriction change.
      return (page: null, failure: error, issue: null, staged: null);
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
      case _LocalFailure(:final page, :final issue):
        if (state[page.shelf]?.page != page) return;
        next[page.shelf] = (
          page: null,
          failure: ImportFailure.storage,
          issue: issue,
          staged: null,
        );
      case RetrySection(:final shelf):
        if (_unreadable.contains(shelf)) {
          final read = next[shelf] = _read(shelf);
          if (read.page == null ||
              (read.failure == null && read.page?.savedTotal != null)) {
            break;
          }
        } else if (state[shelf]?.failure == null) {
          return;
        }
        _failedImports.remove(shelf);
        next[shelf] = (
          page: next[shelf]?.page,
          failure: null,
          issue: null,
          staged: null,
        );
        _refresh.request(retry: shelf);
      case _Progress(:final progress):
        final shelf = progress.shelf;
        if (progress.failure == null) {
          _failedImports.remove(shelf);
        } else {
          _failedImports[shelf] = progress;
        }
        next[shelf] = progress.complete
            ? _read(shelf)
            : (
                page: state[shelf]?.page,
                failure: progress.failure,
                issue: progress.issue,
                staged: progress.failure == null ? progress.staged : null,
              );
        if (progress.complete) {
          final view = next[shelf]!;
          next[shelf] = (
            page: view.page,
            failure: view.failure,
            issue: view.issue,
            staged: null,
          );
        }
      case SelectGroup(:final shelf, :final id):
        if (_groups[shelf] == id) return;
        _groups[shelf] = id;
        next[shelf] = _read(shelf);
    }
    emit(Map.unmodifiable(next));
  }

  @override
  Future<void> close() async {
    _closed = true;
    concealDetails();
    titles?.dispose();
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

String _explain(ImportIssue issue) {
  final step = switch (issue.step) {
    ImportStep.open => 'Preparing local storage',
    ImportStep.login => 'Reading your saved login',
    ImportStep.groups => 'Downloading groups',
    ImportStep.listings => 'Downloading listings',
    ImportStep.publish => 'Saving the library',
    ImportStep.read => 'Opening saved listings',
  };
  final guidance = switch (issue.cause) {
    ImportCause.missing => 'Login missing. Check your account in Settings.',
    ImportCause.inaccessible => 'Unlock the device and retry.',
    ImportCause.denied => 'Allow secure storage access and retry.',
    ImportCause.invalidLogin =>
      'Login unreadable. Keep app data and request help.',
    ImportCause.secureStorage => 'Check secure storage access and retry.',
    ImportCause.cleanup => 'Reopen Guidecast to finish the reset.',
    ImportCause.vaultClosed ||
    ImportCause.closed ||
    ImportCause.clientClosed ||
    ImportCause.finished => 'Reopen Guidecast and retry.',
    ImportCause.unauthorized =>
      'Provider refused access. Check your account in Settings.',
    ImportCause.forbidden =>
      'Provider blocked access. Check your subscription.',
    ImportCause.provider => 'Provider unavailable. Retry later.',
    ImportCause.malformed => 'Unreadable response. Retry later.',
    ImportCause.empty => 'Empty update. Check with your provider.',
    ImportCause.offline => 'Provider unreachable. Check your connection.',
    ImportCause.timeout => 'Connection timed out. Retry later.',
    ImportCause.interrupted =>
      'Connection interrupted. Check your network and retry.',
    ImportCause.tls => 'Certificate check failed. Check the server address.',
    ImportCause.noAddress => 'Server not found. Check the server address.',
    ImportCause.redirectDisabled ||
    ImportCause.redirectLoop ||
    ImportCause.redirectLimit ||
    ImportCause.redirectDowngrade ||
    ImportCause.redirectAmbiguous ||
    ImportCause.privateReference ||
    ImportCause.nonPublicAddress ||
    ImportCause.refused =>
      'Unsafe connection blocked. Check the server address.',
    ImportCause.invalidResponse => 'Invalid network response. Retry later.',
    ImportCause.cancelled => 'Download cancelled. Retry when ready.',
    ImportCause.busy => 'Local storage is busy. Wait and retry.',
    ImportCause.storage => 'Check device storage and free space, then retry.',
    ImportCause.migration =>
      'Library upgrade failed. Keep app data and request help.',
    ImportCause.invalidData => 'Invalid library data. Retry later.',
    ImportCause.unknown => 'Retry or request help with this code.',
  };
  return '$step failed. $guidance (${issue.code})';
}

/// Only mounted by the signed-in host for a library with no publications.
class FirstLibraryDownload extends StatelessWidget {
  const FirstLibraryDownload({
    super.key,
    required this.bloc,
    required this.openHome,
  });
  final CatalogueBloc bloc;
  final void Function() openHome;

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<CatalogueBloc, LibraryState>(
        bloc: bloc,
        builder: (_, state) {
          final failed = [
            for (final shelf in Shelf.values)
              if (state[shelf]?.failure != null) shelf,
          ];
          final pending = Shelf.values.any((shelf) {
            final view = state[shelf];
            return view?.failure == null &&
                (view?.page?.savedTotal == null || view?.staged != null);
          });
          final empty =
              !pending &&
              failed.isEmpty &&
              state.values.every((view) => view.page?.publishedEmpty == true);
          final errors = <String, List<String>>{};
          for (final shelf in failed) {
            final issue = state[shelf]?.issue;
            final detail = issue == null
                ? 'Download failed. Retry or check Settings. (LI199)'
                : _explain(issue);
            (errors[detail] ??= []).add(shelf.label);
          }
          Widget section(Shelf shelf) {
            final view = state[shelf];
            final total = view?.page?.savedTotal;
            final count = view?.staged;
            final status = count != null
                ? 'Downloading ($count)'
                : total == null
                ? 'Waiting'
                : view?.page?.publishedEmpty == true
                ? 'No listings'
                : '$total saved';
            return GcStatus(
              kind: count == null ? GcStatusKind.info : GcStatusKind.loading,
              message: '${shelf.label} · $status',
            );
          }

          final retry = failed.isNotEmpty && !pending;
          return GcBack(
            onBack: openHome,
            child: GcPage(
              title: 'Signed in on this device',
              description: pending
                  ? 'Downloading your library…'
                  : retry
                  ? 'Library download incomplete. Retry the failed sections.'
                  : empty
                  ? 'Your provider returned an empty library.'
                  : 'Your library is ready.',
              body: GcForm(
                menu: true,
                children: [
                  // Keep the focused action mounted as sections finish or
                  // identical errors collapse into one status.
                  GcForm(
                    children: [
                      for (final shelf in Shelf.values)
                        if (!failed.contains(shelf)) section(shelf),
                      for (final entry in errors.entries)
                        GcStatus(
                          kind: GcStatusKind.error,
                          message: '${entry.value.join(', ')} · ${entry.key}',
                        ),
                    ],
                  ),
                  GcButton(
                    label: retry ? 'Retry download' : 'Open Home',
                    autofocus: true,
                    onPressed: retry
                        ? () {
                            for (final shelf in failed) {
                              bloc.add(RetrySection(shelf));
                            }
                          }
                        : openHome,
                  ),
                  if (retry)
                    GcButton(
                      label: 'Open Home',
                      kind: GcButtonKind.secondary,
                      onPressed: openHome,
                    ),
                ],
              ),
            ),
          );
        },
      );
}

String _progress(Shelf shelf, SectionView? view) {
  final total = view?.page?.savedTotal;
  final count = view?.staged;
  final status = switch (view?.failure) {
    _ when view?.issue != null => _explain(view!.issue!),
    ImportFailure.denied =>
      'Can’t use login. Check account access in Settings. (LI101)',
    ImportFailure.unreachable =>
      'Provider unreachable. Check your connection. (LI102)',
    ImportFailure.blocked =>
      'Connection blocked. Check the server in Edit login. (LI103)',
    ImportFailure.storage =>
      'Library unavailable. Check device storage. (LI104)',
    ImportFailure.unexpectedEmpty =>
      'Empty update. Check with your provider. (LI105)',
    ImportFailure.malformed => 'Couldn’t read update. Try again later. (LI106)',
    ImportFailure.cancelled =>
      'Update interrupted. Check the library later. (LI107)',
    null when count != null =>
      total == null ? 'Importing ($count)' : 'Refreshing ($count)',
    null => total == null ? 'Waiting' : '$total saved',
  };
  final updated = view?.page?.updated ?? 'Never updated';
  return '${shelf.label} · $status · $updated';
}

class LibraryProgress extends StatefulWidget {
  const LibraryProgress({super.key, required this.bloc});
  final CatalogueBloc bloc;

  @override
  State<LibraryProgress> createState() => _LibraryProgressState();
}

class _LibraryProgressState extends State<LibraryProgress> {
  final _refresh = FocusNode();

  @override
  void dispose() {
    _refresh.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<CatalogueBloc, LibraryState>(
        bloc: widget.bloc,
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
                focusNode: _refresh,
                onPressed: () => widget.bloc.add(RefreshLibrary()),
              ),
              for (final shelf in Shelf.values)
                if (state[shelf]?.failure
                    case ImportFailure.unreachable ||
                        ImportFailure.storage ||
                        ImportFailure.unexpectedEmpty ||
                        ImportFailure.malformed)
                  GcButton(
                    key: ValueKey(shelf),
                    label: 'Retry ${shelf.label}',
                    kind: GcButtonKind.secondary,
                    onPressed: () {
                      widget.bloc.add(RetrySection(shelf));
                      GcFocus.afterLayout(_refresh);
                    },
                  ),
            ],
          );
        },
      );
}

final class _Listings implements GcListingFeed {
  _Listings(this.count, this.itemAt);
  @override
  final int count;
  @override
  final ({String id, String label, String? detail, void Function() activate})?
  Function(int)
  itemAt;
}

final class _Posters extends _Listings implements GcPosterFeed {
  _Posters(super.count, super.itemAt, this.load);
  final Future<GcPosterArtwork?> Function(int, Future<void>) load;
  @override
  Future<GcPosterArtwork?> Function(int, Future<void>) get poster => load;
}

typedef _Info = ({TitleDetails? details, bool busy, bool failed});

enum _TitleAction { refresh, revoke }

final class _TitleBloc extends Bloc<_TitleAction, _Info?> {
  _TitleBloc(BrowseTitles titles, Listing movie, {bool loadMissing = true})
    : super((details: titles.cached(movie), busy: false, failed: false)) {
    on<_TitleAction>((event, emit) async {
      if (event == _TitleAction.revoke) {
        emit(null);
        return;
      }
      final previous = state;
      if (revoked ||
          previous == null ||
          previous.busy ||
          !titles.visible(movie))
        return;
      emit((details: previous.details, busy: true, failed: false));
      try {
        final updated = await titles.refresh(movie);
        if (!revoked && !emit.isDone)
          emit((details: updated, busy: false, failed: false));
      } catch (_) {
        if (!revoked && !emit.isDone)
          emit((details: previous.details, busy: false, failed: true));
      }
    });
    if (loadMissing && state?.details == null) add(_TitleAction.refresh);
  }

  // Invalidate immediately even when the database cannot publish a relock.
  bool revoked = false;
  void revoke() {
    if (revoked) return;
    revoked = true;
    if (!isClosed) add(_TitleAction.revoke);
  }
}

class CatalogueList extends StatelessWidget {
  const CatalogueList({
    super.key,
    required this.bloc,
    required this.shelf,
    required this.back,
    this.allowed,
    this.details = const {},
    this.localDetail,
    this.playMovie,
    this.viewingActions,
    this.canPlayEpisode,
    this.playEpisode,
    this.canPlay,
    this.favourite,
    this.isFavourite,
    this.statusOnly = false,
    this.footer,
  });
  final CatalogueBloc bloc;
  final Shelf shelf;
  final FocusNode back;
  final bool Function(Listing)? allowed;
  final Map<String, String> details;
  final Widget Function(
    Listing,
    Episode?,
    FocusNode?,
    bool Function(),
    void Function(bool),
  )?
  viewingActions;
  final Future<void> Function(
    BuildContext,
    Listing,
    bool Function(),
    bool restart,
  )?
  playMovie;
  final bool Function(Listing)? canPlay;
  final bool Function(Listing, Episode)? canPlayEpisode;

  /// Returns the last episode with a saved playback checkpoint, if any.
  final Future<String?> Function(
    BuildContext,
    Listing,
    Episode,
    bool Function(),
    bool restart,
    EpisodeWindow? Function(String currentId) following,
    void Function(String selectedId) advanced,
  )?
  playEpisode;
  final String? Function(String)? localDetail;
  final Widget Function(
    String id,
    String title, {
    required void Function() afterRemoval,
  })?
  favourite;
  final bool? Function(String id)? isFavourite;
  final bool statusOnly;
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
      final header = GcForm(
        children: [
          if (error != null)
            GcForm(
              children: [
                GcStatus(
                  kind: GcStatusKind.error,
                  message: switch (error) {
                    _ when view?.issue != null => _explain(view!.issue!),
                    ImportFailure.denied => 'Your provider refused library access. Check your account in Settings. (LI101)',
                    ImportFailure.unreachable =>
                      'Provider unreachable. Check your connection.',
                    ImportFailure.blocked =>
                      'Unsafe connection blocked. Check the server address.',
                    ImportFailure.storage =>
                      'Library storage unavailable. Check available storage.',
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
        ],
      );
      final titles = bloc.titles;
      if (shelf != Shelf.live && titles != null && page != null) {
        Listing? itemAt(int index) {
          if (page != bloc.state[shelf]?.page) return null;
          final item = bloc.listing(page, index);
          return item != null && accessible(item) ? item : null;
        }

        Future<void> open(Listing item) async {
          if (page != bloc.state[shelf]?.page ||
              !accessible(item) ||
              !titles.visible(item))
            return;
          await _showDetails(
            context,
            item,
            titles,
            accessible,
            loadMissing: true,
          );
        }

        return GcCollection(
          section: shelf.symbol,
          group: bloc.selectedGroup(shelf),
          header: header,
          isFavourite: isFavourite,
          feed: _Posters(
            page.total ?? page.items.length,
            (index) {
              final item = itemAt(index);
              return item == null
                  ? null
                  : (
                      id: item.id.providerId,
                      label: item.title,
                      detail: item.subtitle,
                      activate: () => open(item),
                    );
            },
            (index, released) async {
              final item = itemAt(index);
              return item == null
                  ? null
                  : posterArtwork(
                      await titles.poster(item, released: released),
                    );
            },
          ),
        );
      }
      if (statusOnly)
        return GcSectionsList(children: [header, if (footer != null) footer!]);
      return GcCollection(
        section: shelf.symbol,
        group: bloc.selectedGroup(shelf),
        header: header,
        footer: footer,
        feed: _Listings(
          page?.total ?? page?.items.length ?? ImportCatalogue.firstOffset,
          (index) {
            if (page == null || page != bloc.state[shelf]?.page) return null;
            final item = bloc.listing(page, index);
            if (item == null || !accessible(item)) return null;
            return (
              id: item.id.providerId,
              label: item.title,
              detail:
                  details[item.id.providerId] ??
                  localDetail?.call(item.id.providerId) ??
                  item.subtitle,
              activate: () {
                if (bloc.state[shelf]?.page != page || !accessible(item))
                  return;
                GcConfirmation.ask(
                  context,
                  title: 'Playback unavailable',
                  message: 'Playback requires a connection to your provider. Your saved listings are available offline.',
                  cancel: 'Close',
                );
              },
            );
          },
        ),
      );
    },
  );

  /// A local result can sit outside the current catalogue page. Its caller
  /// must revalidate the exact hit. Stay local unless the user has selected
  /// a shortcut that should fetch missing details as in the library.
  Future<void> openSaved(
    BuildContext context,
    Listing item,
    bool Function() current, {
    bool loadMissing = false,
    String? resumeEpisode,
  }) async {
    final titles = bloc.titles;
    bool accessible(Listing item) {
      try {
        return current() && (allowed?.call(item) ?? false);
      } catch (_) {
        return false;
      }
    }

    if (titles == null ||
        shelf == Shelf.live ||
        item.id.shelf != shelf ||
        !accessible(item))
      return;
    await _showDetails(
      context,
      item,
      titles,
      accessible,
      loadMissing: loadMissing,
      resumeEpisode: resumeEpisode,
    );
  }

  Future<void> _showDetails(
    BuildContext context,
    Listing item,
    BrowseTitles titles,
    bool Function(Listing) accessible, {
    required bool loadMissing,
    String? resumeEpisode,
  }) async {
    if (bloc._openDetails != null) return;
    var requested = false, restart = false;
    var removed = false;
    final save = favourite?.call(
      item.id.providerId,
      item.title,
      afterRemoval: () => removed = true,
    );
    final play = playMovie;
    final info = bloc._openDetails = _TitleBloc(
      titles,
      item,
      loadMissing: loadMissing,
    );
    try {
      await GcDetails.open(
        context,
        BlocBuilder<CatalogueBloc, LibraryState>(
          bloc: bloc,
          builder: (_, library) => BlocBuilder<_TitleBloc, _Info?>(
            bloc: info,
            builder: (dialog, state) {
              if (state == null ||
                  info.revoked ||
                  bloc.isClosed ||
                  (loadMissing && !titles.visible(item)) ||
                  !accessible(item)) {
                info.revoke();
                return GcForm(
                  children: [
                    GcStatus(
                      message: shelf == Shelf.series
                          ? 'This series is no longer available.'
                          : 'This movie is no longer available.',
                    ),
                    GcButton(
                      label: 'Back',
                      autofocus: true,
                      onPressed: () => GcTheatre.dismissDetails(dialog),
                    ),
                  ],
                );
              }
              bool allowed() =>
                  !info.revoked &&
                  !bloc.isClosed &&
                  accessible(item) &&
                  titles.visible(item);
              void request(bool fromStart) {
                if (requested || !allowed()) return;
                requested = true;
                restart = fromStart;
                GcTheatre.dismissDetails(dialog);
              }

              if (shelf == Shelf.series) {
                bool supports(Episode episode) =>
                    canPlayEpisode?.call(item, episode) == true;
                // The Home shortcut and any subsequent selection use the
                // same cached browser. A provider may reuse an episode ID.
                bool permitted(Episode episode) {
                  if (!dialog.mounted ||
                      bloc._openDetails != info ||
                      episode.id.series != item.id ||
                      !allowed()) {
                    return false;
                  }
                  if (resumeEpisode == null) return true;
                  final seasons = titles.cached(item)?.seasons;
                  return _locate(seasons, episode.id)?.episode == episode;
                }

                Future<String?> playSelected(
                  Episode episode,
                  bool fromStart,
                  void Function(String) advanced,
                ) async {
                  if (permitted(episode)) {
                    return await playEpisode?.call(
                      dialog,
                      item,
                      episode,
                      () => permitted(episode),
                      fromStart,
                      (id) {
                        if (!dialog.mounted || !allowed()) return null;
                        final seasons = titles.cached(item)?.seasons;
                        if (seasons == null) return null;
                        return nextRegularEpisode(seasons, (
                          series: item.id,
                          providerId: id,
                        ));
                      },
                      advanced,
                    );
                  }
                  return null;
                }

                _EpisodeLocation? shortcut;
                if (resumeEpisode != null) {
                  shortcut = _locate(state.details?.seasons, (
                    series: item.id,
                    providerId: resumeEpisode,
                  ));
                  if (shortcut == null ||
                      viewingActions == null ||
                      !supports(shortcut.episode)) {
                    return _episodeUnavailable(dialog);
                  }
                }
                return _SeriesView(
                  key: ValueKey(state.details?.seasons),
                  item: item,
                  shortcut: shortcut,
                  favourite: save,
                  supports: supports,
                  viewingActions: viewingActions,
                  allowed: permitted,
                  play: playSelected,
                  info: state,
                  refresh: () => info.add(_TitleAction.refresh),
                );
              }
              final playable =
                  play != null &&
                  canPlay?.call(item) == true &&
                  titles.visible(item);
              final d = state.details;
              final rating = d?.rating ?? item.rating;
              final facts = [
                d?.year ?? item.year,
                d?.duration,
                if (rating != null) 'Rating $rating',
              ].whereType<String>().join(' · ');
              return GcPanel(
                title: item.title,
                child: GcForm(
                  children: [
                    if (facts.isNotEmpty) GcStatus(message: facts),
                    GcStatus(
                      message:
                          d?.summary ??
                          item.summary ??
                          'No synopsis available.',
                    ),
                    if (save != null) save,
                    if (playable)
                      viewingActions?.call(
                            item,
                            null,
                            null,
                            allowed,
                            request,
                          ) ??
                          GcButton(
                            label: 'Play',
                            autofocus: true,
                            onPressed: () => request(false),
                          ),
                    if (state.busy)
                      const GcStatus(
                        message: 'Loading movie details…',
                        kind: GcStatusKind.loading,
                      )
                    else if (state.failed) ...[
                      const GcStatus(
                        message: 'Couldn’t update details. Showing saved information.',
                      ),
                      GcButton(
                        label: 'Retry details',
                        autofocus: !playable,
                        kind: GcButtonKind.secondary,
                        onPressed: () => info.add(_TitleAction.refresh),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
      );
    } finally {
      bloc._openDetails = null;
      unawaited(info.close());
    }
    if (removed && context.mounted) GcFocus.afterLayout(back);
    if (requested &&
        shelf == Shelf.movies &&
        context.mounted &&
        play != null &&
        !info.revoked &&
        !bloc.isClosed &&
        accessible(item) &&
        titles.visible(item)) {
      await play(
        context,
        item,
        () => !bloc.isClosed && accessible(item) && titles.visible(item),
        restart,
      );
    }
  }
}
