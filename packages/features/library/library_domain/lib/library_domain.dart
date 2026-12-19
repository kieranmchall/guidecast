enum GroupFamily { live, movies, series }

enum ChannelGroupOperation {
  memberships('CG1'),
  position('CG2'),
  sidebar('CG3');

  const ChannelGroupOperation(this.prefix);
  final String prefix;
}

enum ChannelGroupCause {
  invalid('01'),
  busy('02'),
  closed('03'),
  finished('04'),
  storage('05'),
  migration('06'),
  unknown('00');

  const ChannelGroupCause(this.suffix);
  final String suffix;
}

final class ChannelGroupFailure implements Exception {
  const ChannelGroupFailure(this.operation, this.cause);
  final ChannelGroupOperation operation;
  final ChannelGroupCause cause;
  String get code => '${operation.prefix}${cause.suffix}';
}

abstract interface class ChannelGroupRepository {
  Stream<void> get changes;
  List<Group> memberships(String channel, int offset, int limit);
  int? position(String channel, String group);
}

enum GroupAction { up, down, hide, restore }

final class GroupFailure implements Exception {
  const GroupFailure(this.cause);
  static const unavailable = GroupFailure(ChannelGroupCause.unknown);
  final ChannelGroupCause cause;
  ChannelGroupFailure get sidebar =>
      ChannelGroupFailure(ChannelGroupOperation.sidebar, cause);
}

typedef Group = ({String id, String title, bool hidden});

/// The selection uses identity, never a label. A vanished selection falls
/// forward at the same position or back to the last remaining item.
Group? neighbour(List<Group> visible, String? id, int previous) {
  if (id == null || visible.isEmpty) return null;
  return visible.where((g) => g.id == id).firstOrNull ??
      visible[previous.clamp(0, visible.length - 1)];
}

abstract interface class GroupRepository {
  Stream<void> get changes;
  List<Group> read(int offset, int limit, {required bool includeHidden});
  int? index(String id, {required bool includeHidden});
  void change(String id, GroupAction action);
  void reset();
}

/// Provider IDs are unique only within their own section.
typedef FavouriteId = ({GroupFamily family, String id});

enum FavouriteFailure implements Exception { unavailable }

abstract interface class FavouriteRepository {
  Stream<void> get changes;
  bool? saved(FavouriteId item);
  void setSaved(FavouriteId item, {required bool enabled});
}

/// Only movies and episodes have viewing history.
typedef ViewingId = ({String listing, String? episode});
typedef ViewingState = ({Duration? position, bool watched});

typedef ViewingTracks = ({String? audio, String? subtitle});
typedef ViewingCheckpoint = ({ViewingState state, ViewingTracks tracks});

enum HistoryOperation {
  read('W1'),
  markWatched('W2'),
  markUnwatched('W3'),
  open('W4'),
  restart('W5'),
  checkpoint('W6');

  const HistoryOperation(this.prefix);
  final String prefix;
}

enum HistoryCause {
  invalid('01'),
  busy('02'),
  closed('03'),
  finished('04'),
  storage('05'),
  migration('06'),
  inaccessible('07'),
  unknown('00');

  const HistoryCause(this.suffix);
  final String suffix;
}

final class HistoryFailure implements Exception {
  const HistoryFailure(this.operation, this.cause);
  final HistoryOperation operation;
  final HistoryCause cause;
  String get code => '${operation.prefix}${cause.suffix}';
}

abstract interface class HistoryRepository {
  ViewingCheckpoint read(ViewingId id);
  void mark(ViewingId id, DateTime? watchedAt);
  HistoryWriter begin(ViewingId id, {required bool restart});
}

abstract interface class HistoryWriter {
  /// Null marks completion. A confirmed zero position clears a former save.
  bool save(Duration? position, DateTime at, ViewingTracks tracks);
  void close();
}
