part of 'database_testing.dart';

// SQLite BINARY compares UTF-8, so supplementary characters sort after
// the BMP rather than at the UTF-16 surrogate boundary.
int _compareTitles(String a, String b) {
  final left = a.runes.iterator, right = b.runes.iterator;
  while (left.moveNext()) {
    if (!right.moveNext()) return 1;
    final order = left.current.compareTo(right.current);
    if (order != 0) return order;
  }
  return right.moveNext() ? -1 : 0;
}

List<ListingRow> _recent(
  MemoryDatabase db,
  LibraryKind kind,
  int limit,
  int offset,
) {
  db._check();
  if (kind == LibraryKind.live) throw DatabaseFailure.invalid;
  final rows = db
      ._visible(LibraryPage(kind, limit: limit, offset: offset))
      .toList();
  int time(ListingRow row) =>
      additionMillis(row.added) ?? db._firstSeen[LibraryKey(kind, row.id)]!;
  rows.sort((a, b) {
    final date = time(b).compareTo(time(a));
    if (date != 0) return date;
    final title = _compareTitles(a.title, b.title);
    return title != 0 ? title : a.id.compareTo(b.id);
  });
  return List.unmodifiable(
    rows.skip(offset).take(limit).map((row) => ListingRow(row.id, row.title)),
  );
}

List<UnfinishedRow> _unfinished(
  MemoryDatabase db,
  int limit,
  int offset,
  bool Function(UnfinishedRow)? supported,
) {
  db._check();
  if (offset < 0 || limit <= 0 || limit > ChannelPage.maximum)
    throw DatabaseFailure.invalid;
  final entries = db._progress.entries
      .where(
        (e) =>
            (!e.value.watched ||
                (e.key.episodeId != null && e.value.playbackCompletion)) &&
            db._progressAllowed(e.key),
      )
      .toList();
  entries.sort((a, b) {
    final time = b.value.updated.compareTo(a.value.updated);
    if (time != 0) return time;
    final kind = a.key.listing.kind.name.compareTo(b.key.listing.kind.name);
    if (kind != 0) return kind;
    final listing = a.key.listing.id.compareTo(b.key.listing.id);
    if (listing != 0) return listing;
    return (a.key.episodeId ?? '').compareTo(b.key.episodeId ?? '');
  });
  final rows = entries
      .map((entry) {
        final key = entry.key.listing;
        final row = db._rows[key.kind]!.singleWhere((r) => r.id == key.id);
        final identity = (key.id, row.title);
        final details = key.kind == LibraryKind.movies
            ? db._extras[identity]
            : db._episodes[identity]?.extras;
        final episode = entry.key.episodeId == null
            ? null
            : db._episodes[identity]!.rows.singleWhere(
                (e) => e.id == entry.key.episodeId,
              );
        return (
          listing: key,
          title: row.title,
          rating: details?.rating ?? row.rating,
          format: episode == null ? row.format : episode.format,
          episodeId: episode?.id,
          episodeTitle: episode?.title,
          position: entry.value.position,
        );
      })
      .where((row) => supported?.call(row) ?? true)
      .toList();
  final unfinished = {
    for (final row in rows)
      if (row.position != null) row.listing,
  };
  return List.unmodifiable(
    rows
        .where((row) => unfinished.remove(row.listing))
        .skip(offset)
        .take(limit),
  );
}

void _homeContract(LocalDatabase Function() open) {
  const movies = LibraryKind.movies, series = LibraryKind.series;
  final first = DateTime.utc(2025), second = DateTime.utc(2026);
  for (final kind in [movies, series]) {
    test(
      'bounded $kind additions retain first import and apply access before limit',
      () async {
        final db = open();
        final old = ListingRow('old', 'Old', added: 'invalid');
        final group = LibraryKey(kind, 'g');
        db.beginSection(kind)
          ..stage([old])
          ..commit(success: first);
        db.beginSection(kind).commit(success: second);
        final load = db.beginLoad(kind);
        await load.add([
          GroupRow('g', 'Group'),
          ListingRow('latest', 'Top', groups: ['g'], added: '2026-02-01'),
          old,
          ListingRow('z', 'Same', added: '0'),
          ListingRow('a', 'Same', added: '2026-02-30'),
          ListingRow('other', 'Another'),
          ListingRow('middle', 'Middle', added: '2025-12-31T23:59:59Z'),
          ListingRow(
            'ms',
            'Milliseconds',
            added: '${DateTime.utc(2026, 1, 2).millisecondsSinceEpoch}',
          ),
          ListingRow(
            'sec',
            'Seconds',
            added: '${DateTime.utc(2026, 1, 3).millisecondsSinceEpoch ~/ 1000}',
          ),
        ]);
        await load.finish(success: second);
        expect(db.recentTitles(kind, 10).map((r) => r.id), [
          'latest',
          'sec',
          'ms',
          'other',
          'a',
          'z',
          'middle',
          'old',
        ]);
        expect(db.recentTitles(kind, 2, offset: 4).map((r) => r.id), [
          'a',
          'z',
        ]);
        expect(db.recentTitles(kind, 2, offset: 8), isEmpty);
        db.save(LibraryKey(kind, 'latest'), enabled: true);
        db.changeGroup(group, GroupChange.hide);
        expect(db.recentTitles(kind, 1).single.id, 'sec');
        db.changeGroup(group, GroupChange.restore);
        db.setProtected(group, enabled: true);
        expect(db.recentTitles(kind, 2, offset: 2).map((r) => r.id), [
          'other',
          'a',
        ]);
        expect(db.recentTitles(kind, 1).single.id, 'sec');
        db.unlockGroup(group);
        expect(db.recentTitles(kind, 1).single.id, 'latest');
        db.relockGroups();
        expect(db.recentTitles(kind, 1).single.id, 'sec');
        db.markResetPending();
        expect(db.recentTitles(kind, 1), isEmpty);
        db.reset();
        db.beginSection(kind)
          ..stage([old, ListingRow('middle', 'Middle', added: '2025-02-01')])
          ..commit(success: second);
        expect(db.recentTitles(kind, 1).single.id, 'old');
      },
    );
  }
  test(
    'unfinished movie and episode IDs share an activity order, never grants',
    () {
      final db = open();
      final movie = ProgressKey.movie('1'),
          pilot = ProgressKey.episode('1', '1');
      final next = ProgressKey.episode('1', '2');
      db.beginSection(movies)
        ..stage([ListingRow('1', 'Movie', format: 'mp4', rating: '8')])
        ..commit();
      db.beginSection(series)
        ..stage([
          GroupRow('a', 'Group A'),
          GroupRow('b', 'Group B'),
          ListingRow('1', 'Show', groups: ['a', 'b']),
        ])
        ..commit();
      final rows = [
        EpisodeRow('1', 'Pilot', format: 'mkv'),
        EpisodeRow('2', 'Second'),
      ];
      db.cacheEpisodes('1', 'Show', rows, extras: TitleExtras(rating: '7.5'));
      void save(ProgressKey key, DateTime at) => db.progress
          .begin(key)
          .save(WatchProgress.resume(const Duration(seconds: 12), at));
      save(movie, first);
      save(next, second);
      save(pilot, second);
      expect(db.unfinishedTitles(3).map((row) => row.episodeTitle), [
        'Pilot',
        null,
      ]);
      expect(db.unfinishedTitles(3).map((row) => row.rating), ['7.5', '8']);
      db.cacheMovie('1', 'Movie', TitleExtras(rating: '9'));
      expect(db.unfinishedTitles(3).last.rating, '9');
      expect(db.unfinishedTitles(3).map((row) => row.format), ['mkv', 'mp4']);
      expect(
        db
            .unfinishedTitles(1, supported: (row) => row.format == 'mp4')
            .single
            .listing,
        movie.listing,
      );
      final playable = db.unfinishedTitles(
        1,
        offset: 1,
        supported: (row) => row.format != null,
      );
      expect(playable.single.listing, movie.listing);
      expect(db.unfinishedTitles(1, offset: 1).single.listing, movie.listing);
      expect(db.unfinishedTitles(1, offset: 2), isEmpty);
      save(movie, second.add(const Duration(microseconds: 1)));
      expect(db.unfinishedTitles(1).single.listing, movie.listing);
      db.progress.markWatched(movie, second);
      db.cacheEpisodes('1', 'Show', rows.skip(1).toList());
      expect(db.unfinishedTitles(3).single.episodeId, '2');
      final a = LibraryKey(series, 'a'), b = LibraryKey(series, 'b');
      db.changeGroup(a, GroupChange.hide);
      db.changeGroup(b, GroupChange.hide);
      expect(db.unfinishedTitles(1), isEmpty);
      db.save(pilot.listing, enabled: true);
      expect(db.unfinishedTitles(1).single.episodeId, '2');
      db.setProtected(a, enabled: true);
      db.setProtected(b, enabled: true);
      db.unlockGroup(a);
      expect(db.unfinishedTitles(1), isEmpty);
      db.unlockGroup(b);
      expect(db.unfinishedTitles(1).single.episodeId, '2');
      db.relockGroups();
      expect(db.unfinishedTitles(1), isEmpty);
      db.unlockGroup(a);
      db.unlockGroup(b);
      db.progress.begin(next, restart: true);
      expect(db.unfinishedTitles(1), isEmpty);
      db.cacheEpisodes('1', 'Show', rows);
      expect(db.unfinishedTitles(1).single.episodeId, '1');
      db.beginSection(series).commit();
      expect(db.unfinishedTitles(1), isEmpty);
    },
  );
  test(
    'one card per playable series pages by playback, including completion',
    () {
      final db = open();
      final a = ProgressKey.episode('a', '1');
      final b = ProgressKey.episode('b', '1');
      final newer = ProgressKey.episode('a', '2');
      final manual = ProgressKey.episode('a', '3');
      db.beginSection(series)
        ..stage([ListingRow('a', 'Same'), ListingRow('b', 'Same')])
        ..commit();
      for (final id in ['a', 'b']) {
        db.cacheEpisodes(id, 'Same', [
          EpisodeRow('1', 'First', format: 'mp4'),
          EpisodeRow('2', 'Next', format: 'mkv'),
          EpisodeRow('3', 'Other', format: 'mp4'),
        ]);
      }
      void play(ProgressKey key, int tick) {
        db.progress
            .begin(key)
            .save(
              WatchProgress.resume(
                Duration(seconds: tick),
                first.add(Duration(seconds: tick)),
              ),
            );
      }

      play(a, 1);
      play(b, 2);
      play(newer, 3);
      db.progress.markWatched(manual, second);
      expect(db.unfinishedTitles(1).single.episodeId, '2');
      expect(db.unfinishedTitles(1, offset: 1).single.listing, b.listing);
      expect(db.unfinishedTitles(1, offset: 2), isEmpty);
      expect(
        db
            .unfinishedTitles(2, supported: (row) => row.format == 'mp4')
            .map((row) => row.listing),
        [b.listing, a.listing],
      );
      db.progress.begin(newer).save(WatchProgress.watched(second));
      final completed = db.unfinishedTitles(1).single;
      expect(completed.listing, a.listing);
      expect(completed.episodeId, newer.episodeId);
      expect(completed.position, isNull);
      expect(db.progress.read(a)!.position, const Duration(seconds: 1));
      expect(
        db.unfinishedTitles(1, supported: (row) => row.format == 'mkv'),
        isEmpty,
      );
      db.progress.begin(a).save(WatchProgress.watched(second));
      expect(db.unfinishedTitles(2).single.listing, b.listing);
    },
  );

  test(
    'mark watched keeps playback order until mark unwatched deletes the record',
    () {
      final db = open();
      final firstEpisode = ProgressKey.episode('1', '1');
      final latest = ProgressKey.episode('1', '2');
      final unplayed = ProgressKey.episode('1', '3');
      final movie = ProgressKey.movie('1');
      db.beginSection(movies)
        ..stage([ListingRow('1', 'Movie')])
        ..commit();
      db.beginSection(series)
        ..stage([ListingRow('1', 'Show')])
        ..commit();
      db.cacheEpisodes('1', 'Show', [
        EpisodeRow('1', 'Pilot'),
        EpisodeRow('2', 'Second'),
        EpisodeRow('3', 'Third'),
      ]);
      DateTime at(int tick) => first.add(Duration(seconds: tick));
      void play(ProgressKey key, int tick) {
        db.progress
            .begin(key)
            .save(WatchProgress.resume(Duration(seconds: tick), at(tick)));
      }

      play(firstEpisode, 1);
      play(movie, 2);
      play(latest, 3);
      expect(db.progress.markWatched(latest, at(4)), isTrue);
      final rows = db.unfinishedTitles(2);
      expect(rows.map((row) => row.listing), [latest.listing, movie.listing]);
      expect(rows.first.episodeId, latest.episodeId);
      expect(rows.first.position, isNull);
      expect(db.progress.read(latest)!.updated, at(3));
      expect(
        db.progress.read(firstEpisode)!.position,
        const Duration(seconds: 1),
      );

      play(movie, 5);
      db.progress.markWatched(latest, at(6));
      db.progress.markWatched(unplayed, at(7));
      expect(db.unfinishedTitles(2).map((row) => row.episodeId), [
        null,
        latest.episodeId,
      ]);
      expect(db.progress.read(latest)!.updated, at(3));
      expect(db.progress.markWatched(latest, null), isTrue);
      expect(db.progress.read(latest), isNull);
      expect(db.unfinishedTitles(2).map((row) => row.episodeId), [
        null,
        firstEpisode.episodeId,
      ]);
    },
  );

  test('Home reads are bounded and reject closed sessions', () {
    final db = open();
    expect(
      () => db.unfinishedTitles(1, offset: -1),
      throwsA(DatabaseFailure.invalid),
    );
    expect(
      () => db.recentTitles(movies, 1, offset: -1),
      throwsA(DatabaseFailure.invalid),
    );
    for (final limit in [0, -1, ChannelPage.maximum + 1]) {
      expect(
        () => db.unfinishedTitles(limit),
        throwsA(DatabaseFailure.invalid),
      );
      expect(
        () => db.recentTitles(movies, limit),
        throwsA(DatabaseFailure.invalid),
      );
    }
    expect(
      () => db.recentTitles(LibraryKind.live, 1),
      throwsA(DatabaseFailure.invalid),
    );
    db.close();
    expect(() => db.unfinishedTitles(1), throwsA(DatabaseFailure.closed));
    expect(() => db.recentTitles(series, 1), throwsA(DatabaseFailure.closed));
  });
}
