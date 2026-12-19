import 'guide.dart';
import 'search.dart';

export 'guide.dart';
export 'search.dart';

part 'home.dart';
part 'progress.dart';
part 'subtitle_offsets.dart';

enum DatabaseFailure implements Exception {
  invalid,
  busy,
  closed,
  finished,
  storage,
  migration,
}

/// Neighbours use the same filtered provider order as the guide. An anchor
/// outside the active group starts at the nearest edge (first or last).
/// History alone may resolve an accessible row outside that group.
enum LiveLookup { previous, next, inGroup, accessible }

typedef ChannelLabel = ({String id, String title});

enum GroupAccess { normal, locked, unlocked }

typedef PinAttempts = ({int failures, DateTime? retryAfter});

enum DatabaseChange { catalogue, groups, favourites, guide, progress, reset }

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
  const ChannelGroupId.ungrouped() : value = 0;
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
  ProgressStore get progress;
  SubtitleOffsets get subtitleOffsets;
  SubtitleChoices get subtitleChoices;

  /// In latest playback order. Filter access and availability, then group
  /// episodes by series before applying the offset and limit.
  List<UnfinishedRow> unfinishedTitles(
    int limit, {
    int offset = 0,
    bool Function(UnfinishedRow)? supported,
  });
  List<ListingRow> recentTitles(LibraryKind kind, int limit, {int offset = 0});

  /// Protection is independent of group order and hidden status. Grants
  /// expire with this handle and must never be persisted or shared.
  GroupAccess groupAccess(LibraryKey key);
  bool get hasProtection;
  void setProtected(LibraryKey key, {required bool enabled});
  void unlockGroup(LibraryKey key);
  void relockGroups([LibraryKey? only]);
  bool canAccessListing(LibraryKey key);
  PinAttempts get pinAttempts;
  void recordAttempts(PinAttempts attempts);
  bool get resetPending;
  void markResetPending();
  GuideSettings? guideSettings(String liveId);
  void saveGuideSettings(String liveId, GuideSettings settings);
  List<StationMatch> findStations(String query, int offset);
  String? guideIdFor(String liveId);
  GuideLoad beginGuide(GuideSource source);
  BatchLoad<GuideEntry> beginGuideLoad(GuideSource source);
  DateTime? guideSuccess(GuideSource source);

  /// Match a station independently of programmes in a particular time window.
  bool hasStation(GuideSource source, String channel);
  void removeExtraGuide();
  List<GuideInterval> programmes(GuideWindow window);
  List<ChannelView> channels(ChannelPage page);
  Stream<DatabaseChange> get changes;
  CatalogueTransaction beginCatalogue();
  SectionTransaction beginSection(LibraryKind kind);

  /// Backpressured import. Await each batch before sending the next.
  /// A dispatched commit is final. Rollback is safe until that point.
  SectionLoad beginLoad(LibraryKind kind);

  /// Null means no successful publication yet. Zero means valid empty data.
  int? count(LibraryKind kind);
  DateTime? lastSuccess(LibraryKind kind);
  bool containsListing(LibraryKey key);

  /// The enclosing database is scoped to one account and playlist.
  /// Only accessible live rows in the requested page may be returned.
  Map<String, ChannelVideo> channelVideos(Set<String> ids);
  void observeChannel(String id, ChannelVideo video);
  bool isSaved(LibraryKey key);
  void save(LibraryKey key, {required bool enabled});
  List<ListingRow> listings(LibraryPage page);

  /// Search includes hidden groups. Any locked membership still excludes the
  /// entire listing and its associated programmes before paging.
  LibrarySearchIndex get search;

  /// Only real, visible provider groups of this accessible channel.
  List<GroupRow> channelGroups(
    String id, {
    required int offset,
    required int limit,
  });

  /// Zero-based index in the filtered guide, including its Favourites filter.
  /// A vanished, hidden or inaccessible destination has no position.
  int? channelIndex(String id, String group);
  ChannelLabel? liveChannel(String id, LiveLookup lookup, {String? group});
  bool visibleMovie(String id, String title);
  bool visibleSeries(String id, String title);
  SeriesCache? seriesDetails(String id, String title);
  void cacheEpisodes(
    String id,
    String title,
    List<EpisodeRow> rows, {
    TitleExtras? extras,
  });
  TitleExtras? movieExtras(String id, String title);
  void cacheMovie(String id, String title, TitleExtras extras);
  List<GroupRow> groups(LibraryPage page);
  int? visibleCount(LibraryKind kind, {String? group});
  int? groupIndex(LibraryKey key, {required bool includeHidden});
  void changeGroup(LibraryKey key, GroupChange change);
  void resetGroups(LibraryKind kind);
  void setFavourite(ChannelId id, {required bool enabled});

  /// Keep the recovery barrier until the vault has also been cleared.
  void reset({bool keepPending = false});
  void close();
}

enum ChannelCodec {
  h264('H.264'),
  hevc('HEVC'),
  av1('AV1'),
  vp9('VP9'),
  vp8('VP8'),
  mpeg2('MPEG-2'),
  mpeg4('MPEG-4'),
  mpeg1('MPEG-1'),
  vc1('VC-1'),
  theora('Theora');

  const ChannelCodec(this.label);
  final String label;
}

/// Source properties only. An unavailable field replaces the prior value.
typedef ChannelVideo = ({
  ChannelCodec? codec,
  int? width,
  int? height,
  double? fps,
});

/// Only known codec names and complete dimension pairs may be persisted.
ChannelVideo watchedVideo({
  required String? codec,
  required int? width,
  required int? height,
  required double? fps,
}) {
  return (
    codec: ChannelCodec.values.where((c) => c.label == codec).firstOrNull,
    width: height == null ? null : width,
    height: width == null ? null : height,
    fps: fps,
  );
}

void validateChannelVideo(ChannelVideo value) {
  if ((value.width == null) != (value.height == null) ||
      (value.width ?? 1) <= 0 ||
      (value.height ?? 1) <= 0 ||
      !(value.fps ?? 1).isFinite ||
      (value.fps ?? 1) <= 0) {
    throw DatabaseFailure.invalid;
  }
}

enum GroupChange { up, down, hide, restore }

enum LibraryKind { live, movies, series }

/// Independent of the display name, original order or current membership.
final class LibraryKey {
  LibraryKey(this.kind, this.id) {
    if (!LibraryRow._identifier.hasMatch(id)) throw DatabaseFailure.invalid;
  }
  final LibraryKind kind;
  final String id;

  @override
  int get hashCode => Object.hash(kind, id);
  @override
  bool operator ==(Object other) =>
      other is LibraryKey && other.kind == kind && other.id == id;
}

final class LibraryPage {
  /// A virtual, read-only group outside the provider identifier alphabet.
  /// A saved listing may be hidden, but must still be accessible.
  static const favourites = '@favourites';

  LibraryPage(
    this.kind, {
    this.offset = 0,
    this.limit = ChannelPage.maximum,
    this.includeHidden = false,
    this.group,
  }) {
    if (offset < 0 || limit <= 0 || limit > ChannelPage.maximum)
      throw DatabaseFailure.invalid;
  }
  final LibraryKind kind;
  final int offset, limit;
  final String? group;
  final bool includeHidden;
}

sealed class LibraryRow {
  LibraryRow(this.id, this.title) {
    if (!_identifier.hasMatch(id) || title.trim().isEmpty || !_safe(title))
      throw DatabaseFailure.invalid;
  }
  static final _identifier = RegExp(
    r'^(?:0|[1-9][0-9]{0,127}|(?=[a-zA-Z0-9_.-]*[a-zA-Z_])[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127})$',
  );
  final String id;
  final String title;

  static bool _safe(String text) =>
      text.length <= 1024 &&
      !ChannelRecord._sensitive.hasMatch(text) &&
      !ChannelRecord._unpairedSurrogate.hasMatch(text);
}

/// Only display fields. Never store the provider response or a media route.
final class TitleExtras {
  TitleExtras({this.summary, this.duration, this.year, this.rating}) {
    if ([summary, duration, year, rating].whereType<String>().any(
      (s) => s.trim().isEmpty || !LibraryRow._safe(s),
    )) {
      throw DatabaseFailure.invalid;
    }
  }
  final String? summary, duration, year, rating;
}

typedef SeriesCache = ({List<EpisodeRow> rows, TitleExtras? extras});

/// Sanitised episode metadata. Episode identity never depends on ordinal.
final class EpisodeRow {
  final String id, title;
  EpisodeRow(
    this.id,
    this.title, {
    this.season,
    this.number,
    this.format,
    this.summary,
  }) {
    if (!LibraryRow._identifier.hasMatch(id) ||
        title.trim().isEmpty ||
        !LibraryRow._safe(title) ||
        [season, number].whereType<int>().any((n) => n < 0 || n > 999999) ||
        [format, summary].whereType<String>().any((s) => !LibraryRow._safe(s)))
      throw DatabaseFailure.invalid;
  }
  final int? season, number;
  final String? format, summary;
}

final class GroupRow extends LibraryRow {
  GroupRow(super.id, super.title, {this.hidden = false});
  final bool hidden;
}

/// No rejected address or input fragment survives the import.
enum ArtworkRejection { invalid, private }

final class ListingRow extends LibraryRow {
  ListingRow(
    super.id,
    super.title, {
    Iterable<String> groups = const [],
    this.artwork,
    this.artworkRejection,
    this.summary,
    this.rating,
    this.year,
    this.added,
    this.format,
    this.guideId,
  }) : groups = List.unmodifiable(groups.toSet()) {
    if (this.groups.any((id) => !LibraryRow._identifier.hasMatch(id)) ||
        [
          summary,
          rating,
          year,
          added,
          format,
          guideId,
        ].whereType<String>().any((value) => !LibraryRow._safe(value)) ||
        (artwork != null &&
            (artworkRejection != null || !publicPoster(artwork!)))) {
      throw DatabaseFailure.invalid;
    }
  }
  final List<String> groups;
  // The original channel cursor predates opaque provider IDs.
  int? get numericId => int.tryParse(id, radix: 10);
  final ArtworkRejection? artworkRejection;
  final String? artwork, summary, rating, year, added, format, guideId;

  // Channel logos keep their original path, suffix and host policy.
  static bool publicArtwork(String text) =>
      !text.contains('[') &&
      !text.contains('%') &&
      _logoPath.hasMatch(text) &&
      publicPoster(text);

  static final _logoPath = RegExp(
    r'^(?:https?://[a-z0-9.-]+(?::[0-9]+)?)?/(?:[a-z0-9_-]+/)*'
    r'[a-z0-9_.-]+\.(?:png|jpe?g|webp|gif|avif)$',
    caseSensitive: false,
  );
  static final _poster = RegExp(
    r'^(?:https?://(?:[a-z0-9.-]+|\[[a-f0-9:.]{2,45}\])(?::[0-9]+)?)?/'
    // A directory dot must separate two words. Keep dot segments invalid.
    r'(?:[a-z0-9_-]+(?:(?:\.| +)[a-z0-9_-]+)*/)*'
    r'[a-z0-9_.-]+(?: +[a-z0-9_.-]+)*(?: \([0-9]{4}\))?'
    r'\.(?:png|jpe?g|jpgv|jpe|jfif|bmp|webp|gif|avif)$',
    caseSensitive: false,
  );
  static final _private = RegExp(
    r'/(?:live|movie|series|play)/|(?:^|[/_. -])(?:token|auth|access[_ -]?token|auth[_ -]?token|signed|signature|sig|password|username|credentials?|api[_ -]?key|secret|bearer|hmac|expires?)(?:[/_. -])',
    caseSensitive: false,
  );

  // Only %20 can be an escape. Validate the decoded spelling without
  // resolving segments or changing the stored spelling. No spaces in hosts.
  static bool publicPoster(String text) {
    if (text.length > 1024 || text.contains(' ')) return false;
    final decoded = text.replaceAll('%20', ' ');
    if (!_poster.hasMatch(decoded) ||
        _private.hasMatch(text) ||
        _private.hasMatch(decoded))
      return false;
    // Check syntax before Uri can normalise an ambiguous authority.
    return !text.contains('[') || Uri.tryParse(text) != null;
  }
}

typedef SectionLoad = BatchLoad<LibraryRow>;

abstract interface class BatchLoad<T> {
  Future<void> add(List<T> rows);
  Future<void> finish({DateTime? success});
  void rollback();
}

/// Provider order is the order in which rows are staged within each family.
/// One transaction replaces one section, including a successful empty import.
final class SectionTransaction implements SectionLoad {
  @override
  Future<void> add(List<LibraryRow> rows) async => stage(rows);
  @override
  Future<void> finish({DateTime? success}) async => commit(success: success);

  SectionTransaction({
    required void Function(List<LibraryRow>) stage,
    required void Function(DateTime?) publish,
    required void Function() discard,
  }) : _stage = stage,
       _publish = publish,
       _discard = discard;
  final void Function(List<LibraryRow>) _stage;
  final void Function(DateTime?) _publish;
  final void Function() _discard;
  bool _finished = false;

  void stage(Iterable<LibraryRow> source) {
    if (_finished) throw DatabaseFailure.finished;
    try {
      final rows = source.take(ChannelBatch.maximum + 1).toList();
      if (rows.isEmpty || rows.length > ChannelBatch.maximum)
        throw DatabaseFailure.invalid;
      _stage(rows);
    } catch (_) {
      rollback();
      rethrow;
    }
  }

  void commit({DateTime? success}) {
    if (_finished) throw DatabaseFailure.finished;
    try {
      _publish(success?.toUtc());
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

/// Adapt the original channel-only publication API to the same live store.
CatalogueTransaction channelImport(SectionTransaction tx) =>
    CatalogueTransaction(
      stage: (batch) => tx.stage(
        batch.records.map(
          (row) => ListingRow(
            row.id.value.toString(),
            row.title,
            groups: [row.group.value.toString()],
          ),
        ),
      ),
      publish: tx.commit,
      discard: tx.rollback,
    );
