part of 'database_core.dart';

/// The parent series is part of episode identity. Neither a display name nor
/// a season/episode ordinal identifies an item.
final class ProgressKey {
  ProgressKey.movie(String id)
    : listing = LibraryKey(LibraryKind.movies, id),
      episodeId = null;

  ProgressKey.episode(String series, String episode)
    : listing = LibraryKey(LibraryKind.series, series),
      episodeId = episode {
    if (!LibraryRow._identifier.hasMatch(episode))
      throw DatabaseFailure.invalid;
  }

  final LibraryKey listing;
  final String? episodeId;

  @override
  bool operator ==(Object other) =>
      other is ProgressKey &&
      listing == other.listing &&
      episodeId == other.episodeId;

  @override
  int get hashCode => Object.hash(listing, episodeId);
}

/// A completed item has no resume position. An absent record means unstarted.
final class WatchProgress {
  WatchProgress.watched(DateTime at, {this.playbackCompletion = true})
    : tracks = (audio: null, subtitle: null),
      updated = at.toUtc(),
      position = null;

  WatchProgress.resume(
    Duration offset,
    DateTime at, {
    this.tracks = (audio: null, subtitle: null),
  }) : playbackCompletion = false,
       updated = at.toUtc(),
       position = offset {
    if (offset <= Duration.zero ||
        !_valid(tracks.audio) ||
        (tracks.subtitle != 'off' && !_valid(tracks.subtitle))) {
      throw DatabaseFailure.invalid;
    }
  }

  // Only bounded numeric fingerprints, with an optional duplicate count
  // and track ID. Never persist raw media tags, titles or addresses.
  static final _fingerprint = RegExp(
    r'^-?[0-9]{1,19}(:[1-9][0-9]{0,9}:[1-9][0-9]{0,9})?$',
  );
  static bool _valid(String? key) => key == null || _fingerprint.hasMatch(key);
  final ({String? audio, String? subtitle}) tracks;

  /// A watched record can retain a playback timestamp even when the viewer
  /// cleared the resume point manually. Legacy and unplayed edits have none.
  final bool playbackCompletion;
  final DateTime updated;
  DateTime? get _playedAt => !watched || playbackCompletion ? updated : null;
  final Duration? position;
  bool get watched => position == null;
}

/// A capability for one active playback. Closing is idempotent and prevents
/// delayed callbacks from overwriting a restart, even for the same item.
final class ProgressWriter {
  ProgressWriter._(this._key, this._persist);

  final ProgressKey _key;
  bool Function(ProgressKey, WatchProgress?)? _persist;

  /// Returns false if access or ownership was lost. Completion is terminal.
  bool save(WatchProgress value) {
    final stored = _persist?.call(_key, value) ?? false;
    if (!stored || value.watched) close();
    return stored;
  }

  /// A confirmed seek to the beginning clears the position without giving
  /// an old writer permission to reset a replacement session.
  bool clearPosition() {
    final stored = _persist?.call(_key, null) ?? false;
    if (!stored) close();
    return stored;
  }

  void close() => _persist = null;
}

/// Both adapters share the one-player writer lifetime. Adapters recheck
/// access at the point of each read and write, including manual edits.
final class ProgressStore {
  ProgressStore({
    required WatchProgress? Function(ProgressKey) read,
    required bool Function(ProgressKey) allowed,
    required bool Function(ProgressKey, WatchProgress?) persist,
  }) : _read = read,
       _allowed = allowed,
       _persist = persist;

  final WatchProgress? Function(ProgressKey) _read;
  final bool Function(ProgressKey) _allowed;
  final bool Function(ProgressKey, WatchProgress?) _persist;
  ProgressWriter? _writer;

  WatchProgress? read(ProgressKey key) => _read(key);

  /// Flush the previous item before calling this. A restart clears its
  /// previous position before any callback can checkpoint the new playback.
  ProgressWriter begin(ProgressKey key, {bool restart = false}) {
    if (!(restart ? _persist(key, null) : _allowed(key))) {
      throw DatabaseFailure.invalid;
    }
    invalidate();
    return _writer = ProgressWriter._(key, _persist);
  }

  /// A null time marks the item unwatched and clears its saved position.
  bool markWatched(ProgressKey key, DateTime? at) {
    // Changing an episode's status must neither erase its last playback nor
    // promote it above content played since. A never-played edit stays inert.
    final playedAt = at == null || key.episodeId == null
        ? null
        : _read(key)?._playedAt;
    final value = at == null
        ? null
        : WatchProgress.watched(
            playedAt ?? at,
            playbackCompletion: playedAt != null,
          );
    if (!_persist(key, value)) return false;
    if (_writer?._key == key) invalidate();
    return true;
  }

  void invalidate() {
    _writer?.close();
    _writer = null;
  }

  void recheckAccess() {
    final writer = _writer;
    if (writer == null || writer._persist == null) return;
    try {
      if (!_allowed(writer._key)) invalidate();
    } on DatabaseFailure {
      // Never retain a grant we cannot verify. An access read failure must
      // not suppress notifications about an already committed publication.
      invalidate();
    }
  }
}
