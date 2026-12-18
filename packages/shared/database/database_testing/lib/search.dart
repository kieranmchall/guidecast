part of 'database_testing.dart';

final class _MemorySearch implements LibrarySearchIndex {
  _MemorySearch(this.store);
  final MemoryDatabase store;

  @override
  ListingRow? listing(LibraryKey key) => store
      ._visible(LibraryPage(key.kind, includeHidden: true))
      .where((row) => row.id == key.id)
      .firstOrNull;

  @override
  bool contains(String live, String title, DateTime start, LibrarySlot slot) {
    if (!matchesSearchStation(store, live, start, slot)) return false;
    final first = store._schedules[GuideSource.values.byName(slot.source)]!
        .whereType<GuideInterval>()
        .where(
          (show) => show.channel == slot.station && show.start == slot.from,
        )
        .firstOrNull;
    return first != null && first.title == title && first.end == slot.until;
  }

  @override
  Future<LibraryMatches> read(
    String query, {
    required int offset,
    required int limit,
    Map<SearchSection, int>? offsets,
  }) async {
    final visible = LibraryKind.values.any(
      (kind) =>
          store._visible(LibraryPage(kind, includeHidden: true)).isNotEmpty,
    );
    if (!visible || query.isEmpty)
      return (
        visible: visible,
        titles: const <LibraryKind, List<LibraryMatch>>{},
        programmes: const <LibraryMatch>[],
      );
    if (query.length > 1024) throw DatabaseFailure.invalid;
    final term = query.toLowerCase();
    final requested =
        offsets ??
        {for (final section in SearchSection.values) section: offset};
    Iterable<LibraryMatch> matches(SearchSection section) sync* {
      final kind = section.family ?? LibraryKind.live;
      final programmes = section == SearchSection.programmes;
      final offset = requested[section]!;
      for (final row in store._visible(
        LibraryPage(kind, includeHidden: true, offset: offset, limit: limit),
      )) {
        if (!programmes) {
          if (row.title.toLowerCase().contains(term)) {
            yield (
              id: row.id,
              title: row.title,
              channel: null,
              start: null,
              slot: null,
            );
          }
          continue;
        }
        final station = searchStation(store, row.id);
        if (station == null) continue;
        final (:source, :id, :minutes) = station;
        final shows =
            store._schedules[source]!
                .whereType<GuideInterval>()
                .where((show) => show.channel == id)
                .indexed
                .toList()
              ..sort((a, b) {
                final byStart = a.$2.start.compareTo(b.$2.start);
                return byStart == 0 ? a.$1.compareTo(b.$1) : byStart;
              });
        final seen = <DateTime>{};
        for (final (_, show) in shows) {
          if (!seen.add(show.start) || !show.title.toLowerCase().contains(term))
            continue;
          yield (
            id: row.id,
            title: show.title,
            channel: row.title,
            slot: (
              source: source.name,
              station: id,
              from: show.start,
              until: show.end,
            ),
            start: show.start.add(Duration(minutes: minutes)),
          );
        }
      }
    }

    List<LibraryMatch> page(SearchSection section) => List.unmodifiable(
      matches(section).skip(requested[section]!).take(limit),
    );
    return (
      visible: true,
      titles: {
        for (final section in requested.keys)
          if (section.family case final family?) family: page(section),
      },
      programmes: requested.containsKey(SearchSection.programmes)
          ? page(SearchSection.programmes)
          : const <LibraryMatch>[],
    );
  }
}

void _searchContract(LocalDatabase Function() open) {
  test('independent cursors read only requested families, preserving provider order and access', () async {
    final db = open();
    for (final family in LibraryKind.values) {
      db.beginSection(family)
        ..stage([
          GroupRow('locked', 'Locked'),
          for (var i = 0; i < 50; i++)
            ListingRow(
              '$i',
              'Star $i',
              groups: i == 4 ? ['locked'] : [],
              guideId: 's$i',
            ),
        ])
        ..commit();
      db.setProtected(LibraryKey(family, 'locked'), enabled: true);
    }
    final now = DateTime.utc(2026);
    db.beginGuide(GuideSource.provider)
      ..stage([
        for (var i = 0; i < 50; i++) ...[
          GuideStation('s$i'),
          GuideInterval(
            's$i',
            now,
            now.add(const Duration(hours: 1)),
            'Star programme $i',
          ),
        ],
      ])
      ..commit(now);
    final window = await db.search.read(
      'star',
      offset: 0,
      limit: 3,
      offsets: {SearchSection.movies: 3, SearchSection.series: 24},
    );
    expect(window.titles[LibraryKind.movies]!.map((e) => e.id), [
      '3',
      '5',
      '6',
    ]);
    expect(window.titles[LibraryKind.series]!.map((e) => e.id), [
      '25',
      '26',
      '27',
    ]);
    expect(window.titles.containsKey(LibraryKind.live), isFalse);
    expect(window.programmes, isEmpty);
    final guide = await db.search.read(
      'star',
      offset: 0,
      limit: 2,
      offsets: {SearchSection.programmes: 14},
    );
    expect(guide.titles, isEmpty);
    expect(guide.programmes.map((e) => e.id), ['15', '16']);
  });
  test('ASCII queries match Unicode letters folded into ASCII in titles and programmes', () async {
    final db = open();
    db.beginSection(LibraryKind.live)
      ..stage([ListingRow('1', 'Kelvin', guideId: 'a')])
      ..commit();
    final start = DateTime.utc(2026);
    db.beginGuide(GuideSource.provider)
      ..stage([
        GuideStation('a'),
        GuideInterval(
          'a',
          start,
          start.add(const Duration(hours: 1)),
          'Kelvin show',
        ),
      ])
      ..commit(start);
    final found = await db.search.read('kelvin', offset: 0, limit: 1);
    expect(found.titles[LibraryKind.live]!.single.title, 'Kelvin');
    expect(found.programmes.single.title, 'Kelvin show');
  });
  test('search filters before paging and uses corrected, unambiguous local programmes', () async {
    final db = open();
    db.beginSection(LibraryKind.live)
      ..stage([
        GroupRow('1', 'Public'),
        GroupRow('2', 'Protected'),
        ListingRow('1', 'À la carte', groups: ['1', '2'], guideId: 'a'),
        ListingRow('2', 'À la fête', groups: ['1'], guideId: 'b'),
        ListingRow('3', 'Classic', groups: ['1'], guideId: 'c'),
      ])
      ..commit();
    final start = DateTime.utc(2026);
    for (final source in GuideSource.values) {
      db.beginGuide(source)
        ..stage([
          for (final id in ['a', 'b', 'c']) ...[
            GuideStation(id),
            for (var i = 0; i < 4; i++)
              GuideInterval(
                id,
                start,
                start.add(const Duration(hours: 1)),
                'Night $id ${source.name}',
              ),
          ],
        ])
        ..commit(start);
    }
    db.saveGuideSettings(
      '2',
      const GuideSettings(provider: 10, extra: 30, channel: -5),
    );
    db.saveGuideSettings(
      '3',
      const GuideSettings(
        provider: 10,
        extra: 30,
        manual: (source: GuideSource.extra, id: 'a'),
      ),
    );
    db.setProtected(LibraryKey(LibraryKind.live, '2'), enabled: true);
    db.changeGroup(LibraryKey(LibraryKind.live, '1'), GroupChange.hide);
    Future<LibraryMatches> read(String text, {int offset = 0}) =>
        db.search.read(text, offset: offset, limit: 1);
    expect((await read('à LA')).titles[LibraryKind.live]!.single.id, '2');
    expect((await read('%')).titles[LibraryKind.live], isEmpty);
    final match = (await read('NIGHT')).programmes.single;
    expect(match.title, 'Night b provider');
    expect(match.start, start.add(const Duration(minutes: 5)));
    expect(match.channel, 'À la fête');
    bool available(LibraryMatch hit) =>
        db.search.contains(hit.id, hit.title, hit.start!, hit.slot!);
    expect(available(match), isTrue);
    db.unlockGroup(LibraryKey(LibraryKind.live, '2'));
    final next = (await read('night', offset: 2)).programmes.single;
    expect(next.title, 'Night a extra');
    expect(available(next), isTrue);
    db.relockGroups();
    expect(available(next), isFalse);
    expect((await read('Night a')).programmes, isEmpty);
    db.saveGuideSettings(
      '2',
      const GuideSettings(
        manual: (source: GuideSource.extra, id: 'b'),
        channel: 5,
      ),
    );
    expect(available(match), isFalse);
    final replacement = (await read('night')).programmes.single;
    expect(available(replacement), isTrue);
    db.saveGuideSettings(
      '2',
      const GuideSettings(
        manual: (source: GuideSource.extra, id: 'b'),
        channel: 6,
      ),
    );
    expect(available(replacement), isFalse);
  });
}
