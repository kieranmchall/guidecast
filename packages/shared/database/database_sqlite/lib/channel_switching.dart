part of 'database_sqlite.dart';

ChannelLabel? _liveChannel(
  _SqliteStore store,
  String id,
  LiveLookup lookup,
  String? group,
) {
  store._check();
  return _storage(() {
    final history = lookup == LiveLookup.accessible;
    final filter = history
        ? _SqliteStore._playable
        : store._filter(LibraryPage(LibraryKind.live, group: group));
    final args = [
      if (!history && group != null && group != LibraryPage.favourites) group,
    ];
    const source = "FROM channels c WHERE c.kind='live'";
    final exact = history || lookup == LiveLookup.inGroup;
    final next = lookup == LiveLookup.next;
    // Seek directly by (kind, position) after an indexed (kind, id) lookup.
    // The anchor and target share one read snapshot and visibility predicate.
    final anchor = '(SELECT c.position $source AND c.id=? AND $filter)';
    final range = next
        ? 'c.position > COALESCE($anchor, -1)'
        : 'c.position < COALESCE($anchor, 9223372036854775807)';
    final row = store._db.select(
      'SELECT c.id,c.title $source AND ${exact ? 'c.id=?' : range} AND $filter '
      'ORDER BY c.position ${next ? 'ASC' : 'DESC'} LIMIT 1',
      [id, if (!exact) ...args, ...args],
    ).firstOrNull;
    if (row == null) return null;
    final checked = ListingRow(row['id'] as String, row['title'] as String);
    return (id: checked.id, title: checked.title);
  });
}
