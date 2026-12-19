import 'package:database_core/database_core.dart';
import 'package:library_domain/library_domain.dart';

ChannelGroupCause _channelGroupCause(Object error) => switch (error) {
  DatabaseFailure.invalid => ChannelGroupCause.invalid,
  DatabaseFailure.busy => ChannelGroupCause.busy,
  DatabaseFailure.closed => ChannelGroupCause.closed,
  DatabaseFailure.finished => ChannelGroupCause.finished,
  DatabaseFailure.storage => ChannelGroupCause.storage,
  DatabaseFailure.migration => ChannelGroupCause.migration,
  _ => ChannelGroupCause.unknown,
};

final class StoredChannelGroups implements ChannelGroupRepository {
  StoredChannelGroups(this._database);
  final LocalDatabase _database;

  @override
  Stream<void> get changes => _database.changes
      .where(
        (change) => switch (change) {
          DatabaseChange.catalogue ||
          DatabaseChange.groups ||
          DatabaseChange.favourites ||
          DatabaseChange.reset => true,
          _ => false,
        },
      )
      .map<void>((_) {});

  T _read<T>(ChannelGroupOperation operation, T Function() query) {
    try {
      return query();
    } catch (error) {
      throw ChannelGroupFailure(operation, _channelGroupCause(error));
    }
  }

  @override
  List<Group> memberships(String channel, int offset, int limit) => _read(
    ChannelGroupOperation.memberships,
    () => [
      for (final row in _database.channelGroups(
        channel,
        offset: offset,
        limit: limit,
      ))
        (id: row.id, title: row.title, hidden: row.hidden),
    ],
  );

  @override
  int? position(String channel, String group) => _read(
    ChannelGroupOperation.position,
    () => _database.channelIndex(channel, group),
  );
}

final class StoredGroups implements GroupRepository {
  StoredGroups(this._database, GroupFamily family)
    : _kind = switch (family) {
        GroupFamily.live => LibraryKind.live,
        GroupFamily.movies => LibraryKind.movies,
        GroupFamily.series => LibraryKind.series,
      };
  final LocalDatabase _database;
  final LibraryKind _kind;

  T _guard<T>(T Function() read, {bool lookup = false}) {
    try {
      return read();
    } catch (failure) {
      if (lookup) throw GroupFailure(_channelGroupCause(failure));
      if (failure is DatabaseFailure) throw GroupFailure.unavailable;
      rethrow;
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
        lookup: true,
      );
  @override
  int? index(String id, {required bool includeHidden}) => _guard(
    () => _database.groupIndex(
      LibraryKey(_kind, id),
      includeHidden: includeHidden,
    ),
    lookup: true,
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

T _historyAction<T>(HistoryOperation operation, T Function() action) {
  try {
    return action();
  } on HistoryFailure {
    rethrow;
  } catch (error) {
    throw HistoryFailure(operation, switch (error) {
      DatabaseFailure.invalid => HistoryCause.invalid,
      DatabaseFailure.busy => HistoryCause.busy,
      DatabaseFailure.closed => HistoryCause.closed,
      DatabaseFailure.finished => HistoryCause.finished,
      DatabaseFailure.storage => HistoryCause.storage,
      DatabaseFailure.migration => HistoryCause.migration,
      _ => HistoryCause.unknown,
    });
  }
}

final class StoredHistory implements HistoryRepository {
  StoredHistory(LocalDatabase database) : _store = database.progress;
  final ProgressStore _store;

  ProgressKey _key(ViewingId id) => id.episode == null
      ? ProgressKey.movie(id.listing)
      : ProgressKey.episode(id.listing, id.episode!);

  @override
  ViewingCheckpoint read(ViewingId id) =>
      _historyAction(HistoryOperation.read, () {
        final row = _store.read(_key(id));
        return (
          state: (position: row?.position, watched: row?.watched ?? false),
          tracks: row?.tracks ?? (audio: null, subtitle: null),
        );
      });

  @override
  void mark(ViewingId id, DateTime? watchedAt) {
    final operation = watchedAt == null
        ? HistoryOperation.markUnwatched
        : HistoryOperation.markWatched;
    _historyAction(operation, () {
      if (!_store.markWatched(_key(id), watchedAt)) {
        throw HistoryFailure(operation, HistoryCause.inaccessible);
      }
    });
  }

  @override
  HistoryWriter begin(ViewingId id, {required bool restart}) => _historyAction(
    restart ? HistoryOperation.restart : HistoryOperation.open,
    () => _StoredWriter(_store.begin(_key(id), restart: restart)),
  );
}

final class _StoredWriter implements HistoryWriter {
  _StoredWriter(this._writer);
  final ProgressWriter _writer;

  @override
  bool save(Duration? position, DateTime at, ViewingTracks tracks) =>
      _historyAction(HistoryOperation.checkpoint, () {
        if (position == Duration.zero) return _writer.clearPosition();
        return _writer.save(
          position == null
              ? WatchProgress.watched(at)
              : WatchProgress.resume(position, at, tracks: tracks),
        );
      });

  @override
  void close() => _writer.close();
}
