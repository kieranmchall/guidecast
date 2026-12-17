import 'package:catalogue_domain/catalogue_domain.dart';

typedef ImportProgress = ({
  Shelf shelf,
  int staged,
  ImportFailure? failure,
  bool complete,
});

/// Only missing sections are fetched at setup. Retry is scoped to one family.
final class ImportCatalogue {
  const ImportCatalogue(this._repository);
  final CatalogueRepository _repository;
  static const _recordsPerPage = 12;
  ListingPage read(Shelf shelf, [int offset = 0]) =>
      _repository.read(shelf, offset, _recordsPerPage);
  ListingPage next(ListingPage page, {required bool forward}) {
    if (forward ? !page.hasMore : !page.hasPrevious) return page;
    return read(
      page.shelf,
      page.offset + (forward ? _recordsPerPage : -_recordsPerPage),
    );
  }

  Stream<void> get changes => _repository.changes;

  Stream<ImportProgress> call({Shelf? retry}) async* {
    for (final shelf in retry == null ? Shelf.values : [retry]) {
      try {
        if (retry == null && read(shelf).total != null) continue;
        yield (shelf: shelf, staged: 0, failure: null, complete: false);
        await for (final count in _repository.importSection(shelf)) {
          yield (shelf: shelf, staged: count, failure: null, complete: false);
        }
        yield (
          shelf: shelf,
          staged: read(shelf).total!,
          failure: null,
          complete: true,
        );
      } on ImportFailure catch (reason) {
        if (reason == ImportFailure.cancelled) return;
        yield (shelf: shelf, staged: 0, failure: reason, complete: false);
      }
    }
  }

  void cancel() => _repository.cancel();
}
