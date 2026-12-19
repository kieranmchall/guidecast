import 'database_core.dart';

/// The original slot plus its projected instant identify a programme even
/// if a different feed later publishes an identical title at the same time.
typedef LibrarySlot = ({
  String source,
  String station,
  DateTime from,
  DateTime until,
});
typedef LibraryMatch = ({
  String id,
  String title,
  String? channel,
  DateTime? start,
  LibrarySlot? slot,
});

typedef LibraryMatches = ({
  bool visible,
  Map<LibraryKind, List<LibraryMatch>> titles,
  List<LibraryMatch> programmes,
});

/// Each title family and the guide have independent cursors.
enum SearchSection {
  channels(LibraryKind.live),
  programmes(null),
  movies(LibraryKind.movies),
  series(LibraryKind.series);

  const SearchSection(this.family);
  final LibraryKind? family;
}

abstract interface class LibrarySearchIndex {
  /// One bounded page per family from the same local read snapshot.
  /// With [offsets], only scan the requested sections at their own offsets.
  /// Without it, read every section from [offset].
  Future<LibraryMatches> read(
    String query, {
    required int offset,
    required int limit,
    Map<SearchSection, int>? offsets,
  });
  ListingRow? listing(LibraryKey key);
  bool contains(String live, String title, DateTime start, LibrarySlot slot);
}

/// Resolve one slot using the same manual override, unique station and
/// provider precedence rules as local guide reads.
({GuideSource source, String id, int minutes})? searchStation(
  LocalDatabase db,
  String live,
) {
  final settings = db.guideSettings(live);
  if (settings == null) return null;
  final id = settings.manual?.id ?? db.guideIdFor(live);
  if (id == null) return null;
  final source =
      settings.manual?.source ??
      (db.hasStation(GuideSource.provider, id)
          ? GuideSource.provider
          : GuideSource.extra);
  if (!db.hasStation(source, id)) return null;
  return (
    source: source,
    id: id,
    minutes:
        settings.channel +
        (source == GuideSource.provider ? settings.provider : settings.extra),
  );
}

bool matchesSearchStation(
  LocalDatabase db,
  String live,
  DateTime start,
  LibrarySlot slot,
) {
  final station = searchStation(db, live);
  return station != null &&
      station.id == slot.station &&
      station.source.name == slot.source &&
      slot.from.add(Duration(minutes: station.minutes)) == start;
}
