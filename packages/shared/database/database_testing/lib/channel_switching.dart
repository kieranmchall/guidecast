part of 'database_testing.dart';

ChannelLabel? _liveChannel(
  MemoryDatabase db,
  String id,
  LiveLookup lookup,
  String? group,
) {
  const kind = LibraryKind.live;
  final history = lookup == LiveLookup.accessible;
  final rows = db
      ._visible(
        LibraryPage(
          kind,
          group: history ? null : group,
          includeHidden: history && db.isSaved(LibraryKey(kind, id)),
        ),
      )
      .toList();
  final current = rows.indexWhere((row) => row.id == id);
  final index = switch (lookup) {
    LiveLookup.previous => current < 0 ? rows.length - 1 : current - 1,
    LiveLookup.next => current + 1,
    _ => current,
  };
  if (index < 0 || index >= rows.length) return null;
  return (id: rows[index].id, title: rows[index].title);
}

void _channelSwitchingContract(LocalDatabase Function() open) {
  test('live neighbours respect provider order, favourite membership and all locks', () {
    final db = open();
    const kind = LibraryKind.live;
    final first = LibraryKey(kind, '80');
    final last = LibraryKey(kind, '12');
    final blocked = LibraryKey(kind, 'locked');
    final group = LibraryKey(kind, 'group');
    db.beginSection(kind)
      ..stage([
        GroupRow('group', 'Group'),
        GroupRow('locked', 'Protected'),
        ListingRow('80', 'First', groups: ['group']),
        ListingRow('44', 'Other'),
        ListingRow('35', 'Shared', groups: ['group', 'locked']),
        ListingRow('12', 'Last', groups: ['group']),
      ])
      ..commit();
    String? lookup(
      String id,
      LiveLookup action, {
      String? selected = 'group',
    }) => db.liveChannel(id, action, group: selected)?.id;
    expect(lookup('80', LiveLookup.previous), isNull);
    expect(lookup('80', LiveLookup.next), '35');
    expect(lookup('44', LiveLookup.next), '80');
    expect(lookup('44', LiveLookup.previous), '12');
    expect(lookup('12', LiveLookup.next), isNull);
    expect(lookup('80', LiveLookup.next, selected: null), '44');
    db.save(first, enabled: true);
    db.save(last, enabled: true);
    db.save(LibraryKey(kind, '35'), enabled: true);
    db.setProtected(blocked, enabled: true);
    expect(lookup('80', LiveLookup.next), '12');
    expect(lookup('12', LiveLookup.previous), '80');
    expect(lookup('35', LiveLookup.accessible), isNull);
    db.changeGroup(group, GroupChange.hide);
    expect(lookup('80', LiveLookup.inGroup), isNull);
    expect(lookup('80', LiveLookup.accessible), '80');
    expect(
      lookup('80', LiveLookup.next, selected: LibraryPage.favourites),
      '12',
    );
    db.save(last, enabled: false);
    expect(
      lookup('80', LiveLookup.next, selected: LibraryPage.favourites),
      isNull,
    );
    expect(lookup('12', LiveLookup.accessible), isNull);
    db.markResetPending();
    expect(lookup('80', LiveLookup.accessible), isNull);
    expect(lookup('80', LiveLookup.next, selected: null), isNull);
  });
}
