import 'package:database_core/database_core.dart';
import 'package:library_domain/library_domain.dart';

final class StoredGroups implements GroupRepository {
  StoredGroups(this._database, GroupFamily family)
    : _kind = switch (family) {
        GroupFamily.live => LibraryKind.live,
        GroupFamily.movies => LibraryKind.movies,
        GroupFamily.series => LibraryKind.series,
      };
  final LocalDatabase _database;
  final LibraryKind _kind;

  T _guard<T>(T Function() read) {
    try {
      return read();
    } on DatabaseFailure {
      throw GroupFailure.unavailable;
    }
  }

  @override
  Stream<void> get changes => _database.changes
      .where(
        (event) =>
            event == DatabaseChange.groups ||
            event == DatabaseChange.catalogue ||
            event == DatabaseChange.reset,
      )
      .map<void>((_) {});
  @override
  List<Group> read(int offset, int limit, {required bool includeHidden}) =>
      _guard(
        () => List.unmodifiable(
          _database
              .groups(
                LibraryPage(
                  _kind,
                  offset: offset,
                  limit: limit,
                  includeHidden: includeHidden,
                ),
              )
              .map((row) => (id: row.id, title: row.title, hidden: row.hidden)),
        ),
      );
  @override
  int? index(String id, {required bool includeHidden}) => _guard(
    () => _database.groupIndex(
      LibraryKey(_kind, id),
      includeHidden: includeHidden,
    ),
  );
  @override
  void change(String id, GroupAction action) => _guard(
    () => _database.changeGroup(LibraryKey(_kind, id), switch (action) {
      GroupAction.up => GroupChange.up,
      GroupAction.down => GroupChange.down,
      GroupAction.hide => GroupChange.hide,
      GroupAction.restore => GroupChange.restore,
    }),
  );
  @override
  void reset() => _guard(() => _database.resetGroups(_kind));
}

/// One repository per signed-in library, shared by the guide and title views.
final class StoredFavourites implements FavouriteRepository {
  StoredFavourites(this._database);
  final LocalDatabase _database;
  static const group = LibraryPage.favourites;

  @override
  Stream<void> get changes => _database.changes
      .where((event) => event != DatabaseChange.guide)
      .map<void>((_) {});

  T _guard<T>(FavouriteId item, T Function(LibraryKey) action) {
    try {
      final key = LibraryKey(
        LibraryKind.values.byName(item.family.name),
        item.id,
      );
      return action(key);
    } on DatabaseFailure {
      throw FavouriteFailure.unavailable;
    }
  }

  @override
  bool? saved(FavouriteId item) => _guard(
    item,
    (key) => _database.canAccessListing(key) ? _database.isSaved(key) : null,
  );

  @override
  void setSaved(FavouriteId item, {required bool enabled}) => _guard(item, (
    key,
  ) {
    if (!_database.canAccessListing(key)) throw FavouriteFailure.unavailable;
    _database.save(key, enabled: enabled);
  });
}

final class StoredHistory implements HistoryRepository {
  StoredHistory(LocalDatabase database) : _store = database.progress;
  final ProgressStore _store;

  T _use<T>(ViewingId id, T Function(ProgressKey) action) {
    try {
      final episode = id.episode;
      return action(
        episode == null
            ? ProgressKey.movie(id.listing)
            : ProgressKey.episode(id.listing, episode),
      );
    } on DatabaseFailure {
      throw HistoryFailure.unavailable;
    }
  }

  @override
  ViewingState read(ViewingId id) => _use(id, (key) {
    final row = _store.read(key);
    return (position: row?.position, watched: row?.watched ?? false);
  });

  @override
  void mark(ViewingId id, DateTime? watchedAt) => _use(id, (key) {
    if (!_store.markWatched(key, watchedAt)) throw HistoryFailure.unavailable;
  });

  @override
  HistoryWriter begin(ViewingId id, {required bool restart}) =>
      _use(id, (key) => _StoredWriter(_store.begin(key, restart: restart)));
}

final class _StoredWriter implements HistoryWriter {
  _StoredWriter(this._writer);
  final ProgressWriter _writer;

  @override
  bool save(Duration? position, DateTime at) {
    try {
      if (position == Duration.zero) return _writer.clearPosition();
      return _writer.save(
        position == null
            ? WatchProgress.watched(at)
            : WatchProgress.resume(position, at),
      );
    } on DatabaseFailure {
      throw HistoryFailure.unavailable;
    }
  }

  @override
  void close() => _writer.close();
}
