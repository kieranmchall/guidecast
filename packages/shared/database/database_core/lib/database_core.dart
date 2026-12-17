enum DatabaseFailure implements Exception {
  invalid,
  busy,
  closed,
  finished,
  storage,
  migration,
}

enum DatabaseChange { catalogue, favourites, reset }

final class ChannelId {
  ChannelId(this.value) {
    if (value <= 0) throw DatabaseFailure.invalid;
  }
  final int value;

  @override
  bool operator ==(Object other) => other is ChannelId && value == other.value;
  @override
  int get hashCode => value.hashCode;
}

final class ChannelGroupId {
  ChannelGroupId(this.value) {
    if (value <= 0) throw DatabaseFailure.invalid;
  }
  final int value;

  @override
  bool operator ==(Object other) =>
      other is ChannelGroupId && value == other.value;
  @override
  int get hashCode => value.hashCode;
}

/// Display metadata only. There is deliberately no provider payload,
/// credentials, playback address or artwork URL in this projection.
final class ChannelRecord {
  ChannelRecord(this.id, this.group, this.title) {
    if (title.trim().isEmpty ||
        title.length > 1024 ||
        _unpairedSurrogate.hasMatch(title) ||
        _sensitive.hasMatch(title)) {
      throw DatabaseFailure.invalid;
    }
  }

  // Unicode mode treats valid surrogate pairs as one scalar. Reject isolated
  // halves before SQLite's UTF-8 encoding can silently substitute U+FFFD.
  static final _unpairedSurrogate = RegExp(r'[\uD800-\uDFFF]', unicode: true);
  static final _sensitive = RegExp(
    r'[\x00-\x1f]|://|//|[?&][^\s=]+=|(?:password|username|token|signature)\s*=',
    caseSensitive: false,
  );

  final ChannelId id;
  final ChannelGroupId group;
  final String title;
}

typedef ChannelView = ({ChannelRecord channel, bool favourite});

/// Ascending numeric channel IDs, exclusive cursor, optionally one group.
final class ChannelPage {
  ChannelPage({this.after, this.group, required this.limit}) {
    if (limit <= 0 || limit > maximum) throw DatabaseFailure.invalid;
  }
  static const maximum = 200;
  final ChannelId? after;
  final ChannelGroupId? group;
  final int limit;
}

/// Immutable, bounded input. Construct batches outside the storage call.
final class ChannelBatch {
  ChannelBatch(Iterable<ChannelRecord> source)
    : records = List.unmodifiable(source.take(maximum + 1)) {
    if (records.isEmpty || records.length > maximum)
      throw DatabaseFailure.invalid;
  }
  static const maximum = 500;
  final List<ChannelRecord> records;
}

/// A single-use replacement. The repository owns validation and must roll
/// back on cancellation, including parsing and network failures.
final class CatalogueTransaction {
  CatalogueTransaction({
    required void Function(ChannelBatch) stage,
    required void Function() publish,
    required void Function() discard,
  }) : _stage = stage,
       _publish = publish,
       _discard = discard;

  final void Function(ChannelBatch) _stage;
  final void Function() _publish;
  final void Function() _discard;
  bool _finished = false;

  void _apply(void Function() action) {
    if (_finished) throw DatabaseFailure.finished;
    try {
      action();
    } catch (_) {
      rollback();
      rethrow;
    }
  }

  void stage(ChannelBatch batch) => _apply(() => _stage(batch));

  void commit() {
    _apply(_publish);
    _finished = true;
  }

  void rollback() {
    if (_finished) return;
    _finished = true;
    _discard();
  }
}

/// One app-private database for the current installation. Changes are
/// non-replaying invalidations. Re-read a bounded page after each commit.
abstract interface class LocalDatabase {
  List<ChannelView> channels(ChannelPage page);
  Stream<DatabaseChange> get changes;
  CatalogueTransaction beginCatalogue();
  void setFavourite(ChannelId id, {required bool enabled});
  void reset();
  void close();
}
