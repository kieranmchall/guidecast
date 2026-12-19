import 'database_core.dart' show DatabaseFailure, BatchLoad;

enum GuideSource { provider, extra }

sealed class GuideEntry {
  GuideEntry(this.channel) {
    if (channel.trim().isEmpty ||
        channel.length > 512 ||
        channel.contains('://')) {
      throw DatabaseFailure.invalid;
    }
  }
  final String channel;
}

final class GuideStation extends GuideEntry {
  GuideStation(super.channel, [this.name]) {
    if (name != null && (name!.length > 1024 || name!.contains('://')))
      throw DatabaseFailure.invalid;
  }
  final String? name;
}

final class GuideInterval extends GuideEntry {
  GuideInterval(
    super.channel,
    this.start,
    this.end,
    this.title, {
    this.description,
  }) {
    if (!start.isUtc ||
        !end.isUtc ||
        !end.isAfter(start) ||
        title.trim().isEmpty ||
        title.length > 1024 ||
        title.contains('://') ||
        (description != null &&
            (description!.length > 1024 || description!.contains('://'))))
      throw DatabaseFailure.invalid;
  }
  final DateTime start, end;
  final String title;
  final String? description;
}

final class GuideWindow {
  GuideWindow(
    this.source,
    this.channel,
    this.start,
    this.end, {
    this.limit = 100,
  }) {
    if (!start.isUtc ||
        !end.isUtc ||
        !end.isAfter(start) ||
        limit < 1 ||
        limit > 500) {
      throw DatabaseFailure.invalid;
    }
  }
  final GuideSource source;
  final String channel;
  final DateTime start, end;
  final int limit;
}

/// A guide writer positively identified exhausted storage. Generic I/O
/// errors remain DatabaseFailure.storage.
enum GuideWriteFailure implements Exception { full }

/// Stage an isolated snapshot. A failed batch invalidates the whole load.
final class GuideLoad implements BatchLoad<GuideEntry> {
  @override
  Future<void> add(List<GuideEntry> rows) async => stage(rows);
  @override
  Future<void> finish({DateTime? success}) async {
    if (success == null) {
      rollback();
      throw DatabaseFailure.invalid;
    }
    commit(success);
  }

  GuideLoad(this._stage, this._publish, this._discard);
  final void Function(List<GuideEntry>) _stage;
  final void Function(DateTime) _publish;
  final void Function() _discard;
  bool _finished = false;
  bool _stations = false, _programmes = false;
  static const maximum = 256;

  void stage(List<GuideEntry> batch) {
    if (_finished) throw DatabaseFailure.finished;
    try {
      if (batch.isEmpty || batch.length > maximum)
        throw DatabaseFailure.invalid;
      _stations |= batch.any((entry) => entry is GuideStation);
      _programmes |= batch.any((entry) => entry is GuideInterval);
      _stage(batch);
    } catch (_) {
      rollback();
      rethrow;
    }
  }

  void commit(DateTime time) {
    if (_finished) throw DatabaseFailure.finished;
    try {
      if (!_stations || !_programmes) throw DatabaseFailure.invalid;
      _publish(time.toUtc());
      _finished = true;
    } catch (_) {
      rollback();
      rethrow;
    }
  }

  @override
  void rollback() {
    if (_finished) return;
    _finished = true;
    _discard();
  }
}

typedef StationKey = ({GuideSource source, String id});
typedef StationMatch = ({StationKey key, String? name});

final class GuideSettings {
  const GuideSettings({
    this.manual,
    this.provider = 0,
    this.extra = 0,
    this.channel = 0,
  });
  final StationKey? manual;
  final int provider, extra, channel;
  void validate() {
    if ([provider, extra, channel].any((n) => n < -1440 || n > 1440))
      throw DatabaseFailure.invalid;
  }
}
