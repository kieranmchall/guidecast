part of 'database_sqlite.dart';

List<GroupRow> _channelGroups(_SqliteStore store, String id, LibraryPage page) {
  store._check();
  return guideRead(
    () => List.unmodifiable(
      store._db
          .select(
            '''
    SELECT g.id, g.title
    FROM channels c JOIN memberships m ON m.kind=c.kind AND m.id=c.id
    JOIN provider_groups g ON g.kind=m.kind AND g.id=m.group_id
    LEFT JOIN group_preferences p ON p.kind=g.kind AND p.id=g.id
    WHERE c.kind='live' AND c.id=? AND COALESCE(p.hidden,0)=0 AND $allowedListing
    ORDER BY COALESCE(p.rank,g.position) LIMIT ? OFFSET ?
  ''',
            [id, page.limit, page.offset],
          )
          .map((r) => GroupRow(r['id'] as String, r['title'] as String)),
    ),
  );
}

int? _channelIndex(_SqliteStore store, String id, String group) {
  store._check();
  // Count only earlier visible positions in the same read snapshot. Never
  // materialise channel metadata or enumerate the pages preceding a jump.
  final saved = group == LibraryPage.favourites;
  final source = saved
      ? '''favourites f JOIN channels c ON c.kind=f.kind AND c.id=f.id
           WHERE f.kind='live' AND $allowedListing'''
      : '''${groupedSource(includeHidden: false, restricted: true)}
           AND EXISTS(SELECT 1 FROM provider_groups g
             WHERE g.kind=selected.kind AND g.id=selected.group_id)''';
  return guideRead(
    () =>
        store._db
                .select(
                  '''
    WITH available AS (SELECT c.id, c.position FROM $source)
    SELECT (SELECT COUNT(*) FROM available WHERE position < target.position) idx
    FROM available target WHERE target.id=?
  ''',
                  [
                    if (!saved) ...['live', group],
                    id,
                  ],
                )
                .firstOrNull?['idx']
            as int?,
  );
}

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
