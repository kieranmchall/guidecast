// The plan regression exercises the same statements as the read-only
// search isolate and the guide. These strings stay inside the adapter.
const allowedListing = '''
NOT EXISTS (SELECT 1 FROM pin_state WHERE reset_pending=1)
AND NOT EXISTS (SELECT 1 FROM memberships mx JOIN protected_groups pg
  ON pg.kind=mx.kind AND pg.id=mx.group_id
  LEFT JOIN session_unlocks u ON u.kind=pg.kind AND u.id=pg.id
  WHERE mx.kind=c.kind AND mx.id=c.id AND u.id IS NULL)
''';

const visibleStation =
    '''
NOT EXISTS (SELECT 1 FROM pin_state WHERE reset_pending=1)
AND NOT EXISTS (SELECT 1 FROM channels c WHERE c.kind='live' AND c.guide_id=s.channel AND NOT ($allowedListing))
AND NOT EXISTS (SELECT 1 FROM guide_mapping m CROSS JOIN channels c ON c.kind='live' AND c.id=m.live
  WHERE m.station=s.channel AND m.source=s.source AND NOT ($allowedListing))
''';

const guideWindowSql =
    '''
SELECT p.start,p.stop,p.title,p.description FROM guide_entries p
JOIN guide_stations s ON s.source=p.source AND s.channel=p.channel
WHERE p.source=? AND p.channel=? AND s.occurrences=1
AND $visibleStation
AND p.start<? AND p.stop>? ORDER BY p.start,p.rowid LIMIT ?
''';

// Choose by title, never by query. A Unicode letter can fold to ASCII.
// Avoid crossing into Dart for plain ASCII rows of the UTF-8 catalogue.
String _fold(String column) =>
    'CASE WHEN length(CAST($column AS BLOB))=length($column) THEN lower($column) ELSE fold_title($column) END';

final titleSearchSql =
    '''
SELECT c.id,c.title FROM channels c
WHERE c.kind=? AND instr(${_fold('c.title')},?)>0 AND $allowedListing
ORDER BY c.position LIMIT ? OFFSET ?
''';

// Resolve the same unique station as the guide. A vanished manual
// station cannot fall back to automatic mapping. Never mix two feeds.
// SQLite may otherwise scan every programme for every channel. Keep
// provider order outermost, resolve at most two indexed station keys,
// then visit only those stations' intervals, including duplicate guards.
final programmeSearchSql =
    '''
WITH stations AS (
  SELECT s.source,s.channel FROM guide_stations s
  WHERE s.occurrences=1 AND $visibleStation
)
SELECT c.id,c.title AS channel,p.title,p.start,p.stop,p.source,p.channel AS station,
  COALESCE(m.minutes,0)+COALESCE(o.minutes,0) AS correction
FROM channels c
LEFT JOIN guide_mapping m ON m.live=c.id
CROSS JOIN stations a ON a.channel=COALESCE(m.station,c.guide_id)
CROSS JOIN guide_entries p ON p.channel=a.channel AND p.source=a.source
LEFT JOIN guide_offsets o ON o.source=a.source
WHERE c.kind='live' AND $allowedListing AND EXISTS (
  SELECT 1 FROM guide_search z WHERE z.channel=COALESCE(m.station,c.guide_id)
  AND (m.source IS NULL OR z.source=m.source)
  AND instr(z.folded,?1)>0
)
AND instr(${_fold('p.title')},?1)>0
AND (a.source=m.source OR (
  m.source IS NULL AND NOT EXISTS (
    SELECT 1 FROM channels x WHERE x.kind='live' AND x.guide_id=c.guide_id AND x.id<>c.id
  ) AND (a.source='provider' OR NOT EXISTS (
    SELECT 1 FROM stations b WHERE b.source='provider' AND b.channel=a.channel
  ))
))
AND NOT EXISTS (
  SELECT 1 FROM guide_entries d WHERE d.source=p.source AND d.channel=p.channel
    AND d.start=p.start AND d.rowid<p.rowid
)
ORDER BY c.position,p.start,p.rowid LIMIT ? OFFSET ?
''';

// A (kind, id, group_id) membership is unique. Starting at the group
// avoids probing every listing of that kind for a small visible page.
// Keep the full lock predicate across ALL memberships, before pagination.
String groupedSource({required bool includeHidden, required bool restricted}) =>
    '''
memberships selected CROSS JOIN channels c
  ON c.kind=selected.kind AND c.id=selected.id
LEFT JOIN group_preferences gp
  ON gp.kind=selected.kind AND gp.id=selected.group_id
WHERE selected.kind=? AND selected.group_id=?
  ${includeHidden ? '' : 'AND COALESCE(gp.hidden,0)=0'}
  ${restricted ? 'AND $allowedListing' : ''}
''';

// Only sort keys for the requested group. Join the listing metadata and
// all memberships after slicing so a shared listing occupies one slot.
String groupedPageSql(String source) =>
    '''
WITH slice AS (
  SELECT c.kind,c.position FROM $source ORDER BY c.position LIMIT ? OFFSET ?
)
SELECT c.*,m.group_id FROM slice s CROSS JOIN channels c
ON c.kind=s.kind AND c.position=s.position
LEFT JOIN memberships m ON m.kind=c.kind AND m.id=c.id
ORDER BY c.position,m.position
''';
