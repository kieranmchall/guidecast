import 'dart:async';

import 'package:catalogue_domain/catalogue_domain.dart';

typedef ImportProgress = ({
  Shelf shelf,
  int staged,
  ImportFailure? failure,
  ImportIssue? issue,
  bool complete,
});

/// Only missing sections are fetched at setup. Retry is scoped to one family.
final class ImportCatalogue {
  const ImportCatalogue(this._repository);
  final CatalogueRepository _repository;
  ListingPage first(Shelf shelf, String? group) => read(shelf, 0, group);
  static const _recordsPerPage = 12;
  static const cachedWindows = 5;
  static const firstOffset = 0;
  ListingPage read(Shelf shelf, [int offset = 0, String? group]) =>
      _repository.read(shelf, offset, _recordsPerPage, group: group);
  ListingPage next(ListingPage page, {required bool forward, String? group}) {
    if (forward ? !page.hasMore : !page.hasPrevious) return page;
    return read(
      page.shelf,
      page.offset + (forward ? _recordsPerPage : -_recordsPerPage),
      group,
    );
  }

  Stream<void> get changes => _repository.changes;

  Stream<ImportProgress> call({Shelf? retry}) async* {
    for (final shelf in retry == null ? Shelf.values : [retry]) {
      try {
        if (retry == null && read(shelf).savedTotal != null) continue;
        yield (
          shelf: shelf,
          staged: 0,
          failure: null,
          issue: null,
          complete: false,
        );
        await for (final count in _repository.importSection(shelf)) {
          yield (
            shelf: shelf,
            staged: count,
            failure: null,
            issue: null,
            complete: false,
          );
        }
        yield (
          shelf: shelf,
          staged: read(shelf).savedTotal!,
          failure: null,
          issue: null,
          complete: true,
        );
      } on ImportIssue catch (issue) {
        yield (
          shelf: shelf,
          staged: 0,
          failure: issue.failure,
          issue: issue,
          complete: false,
        );
      } on ImportFailure catch (reason) {
        if (reason == ImportFailure.cancelled) return;
        yield (
          shelf: shelf,
          staged: 0,
          failure: reason,
          issue: null,
          complete: false,
        );
      }
    }
  }

  void cancel() => _repository.cancel();
}

/// Session-scoped scheduler. One queue owns setup, retries, manual updates and
/// automatic refreshes. A new request joins the work already covering it.
final class RefreshCatalogue {
  RefreshCatalogue(this.library, {DateTime Function() now = DateTime.now})
    : _now = now;
  final ImportCatalogue library;
  final DateTime Function() _now;
  final _updates = StreamController<ImportProgress>.broadcast();
  Stream<ImportProgress> get progress => _updates.stream;
  static const _day = Duration(days: 1);
  final _pending = <Shelf>{};
  final _covered = <Shelf>{};
  final _attempted = <Shelf, DateTime>{};
  Shelf? _active;
  Timer? _alarm;
  bool _closed = false;

  /// Launch and resume always check actual last success. After failure, the
  /// in-session timer waits a day, without suppressing explicit retries.
  void request({bool manual = false, Shelf? retry}) {
    if (_closed) return;
    for (final shelf in retry == null ? Shelf.values : [retry]) {
      if (shelf == _active || _pending.contains(shelf)) continue;
      if (retry == null && _covered.contains(shelf)) continue;
      if (retry != null || manual || _due(shelf) <= Duration.zero)
        _pending.add(shelf);
    }
    _start();
  }

  Duration _due(Shelf shelf, {bool scheduled = false}) {
    DateTime? success;
    try {
      success = library.read(shelf).lastSuccess;
    } on ImportIssue {
      // The section state carries the diagnostic.
    } on ImportFailure {
      // A storage failure is reported through the normal section state.
    }
    final now = _now().toUtc();
    final attempt = _attempted[shelf];
    if (scheduled &&
        attempt != null &&
        (success == null || success.isAfter(now) || success.isBefore(attempt)))
      success = attempt;
    if (success == null || success.isAfter(now)) return Duration.zero;
    return success.add(_day).difference(now);
  }

  void _start() {
    if (_closed || _active != null) return;
    _alarm?.cancel();
    if (_pending.isNotEmpty) {
      final shelf = _pending.first;
      _active = shelf;
      _covered.add(shelf);
      _pending.remove(shelf);
      unawaited(_run(shelf));
      return;
    }
    _covered.clear();
    final delay = Shelf.values
        .map((s) => _due(s, scheduled: true))
        .reduce((a, b) => a < b ? a : b);
    _alarm = Timer(delay, () {
      if (_closed) return;
      for (final shelf in Shelf.values) {
        if (_due(shelf, scheduled: true) <= Duration.zero) _pending.add(shelf);
      }
      _start();
    });
  }

  Future<void> _run(Shelf shelf) async {
    ImportProgress? result;
    try {
      await for (final progress in library(retry: shelf)) {
        if (_closed) return;
        if (progress.complete || progress.failure != null) {
          result = progress;
        } else {
          _updates.add(progress);
        }
      }
    } finally {
      _attempted[shelf] = _now().toUtc();
      _active = null;
      // A listener can immediately retry a reported failure. Release the
      // writer first so its retry never joins work that has already ended.
      if (!_closed && result != null) _updates.add(result);
      _start();
    }
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    _alarm?.cancel();
    _pending.clear();
    library.cancel();
    _updates.close();
  }
}

final class BrowseTitles {
  BrowseTitles(this._repository);
  final TitleRepository _repository;
  bool visible(Listing item) =>
      item.id.shelf != Shelf.live && _repository.visible(item);
  TitleDetails? cached(Listing item) =>
      visible(item) ? _repository.cached(item) : null;
  Future<TitleDetails> refresh(Listing item) => _repository.refresh(item);
  Future<PosterResult?> poster(Listing item, {Future<void>? released}) async =>
      visible(item) ? _repository.loadPoster(item, released: released) : null;
  void dispose() => _repository.dispose();
}
