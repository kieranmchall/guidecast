enum SearchKind { channel, programme, movie, series }

/// A title-only projection. No provider route, artwork or credentials.
typedef SearchHit = ({
  SearchKind kind,
  String id,
  String title,
  String? channel,
  DateTime? start,
  ({String source, String station, DateTime from, DateTime until})? slot,
});

enum SearchFailure implements Exception {
  busy('S101'),
  closed('S102'),
  storage('S103'),
  invalid('S104'),
  migration('S105'),
  finished('S106'),
  stale('S107'),
  unknown('S100');

  const SearchFailure(this.code);
  final String code;
}

final class SearchQuery {
  SearchQuery(
    String text, {
    this.offset = 0,
    Map<SearchKind, int>? offsets,
    this.size = limit,
  }) : text = text.trim().toLowerCase(),
       offsets = offsets == null ? null : Map.unmodifiable(offsets);
  static const limit = 6;
  final String text;
  final int offset, size;
  final Map<SearchKind, int>? offsets;
}

final class SearchPage {
  SearchPage(
    this.visible, {
    Iterable<SearchHit> hits = const [],
    Iterable<SearchKind> continued = const [],
  }) : hits = List.unmodifiable(hits),
       continued = Set.unmodifiable(continued);
  final bool visible;
  final Set<SearchKind> continued;
  bool get more => continued.isNotEmpty;
  final List<SearchHit> hits;
}

/// Each subscription covers one immutable window and can be cancelled.
abstract interface class SearchSource {
  Stream<void> get changes;
  Stream<SearchPage> read(SearchQuery query);
  bool allows(SearchHit hit);
}
