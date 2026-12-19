import 'dart:io';
import 'dart:isolate';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void _playUntilInterrupted((String, SendPort) args) async {
  final db = openLocalDatabase(args.$1);
  final writer = db.progress.begin(ProgressKey.movie('1'));
  final saved = writer.save(
    WatchProgress.resume(const Duration(seconds: 15), DateTime.utc(2027)),
  );
  // Keep the handle alive and wait for the next tick. The test terminates
  // this isolate before it can run a normal shutdown or another save.
  final next = ReceivePort();
  args.$2.send(saved);
  await next.first;
  writer.close();
  db.close();
}

void main() {
  late String path;
  setUp(() {
    final directory = Directory.systemTemp.createTempSync(
      'guidecast_catalogue_',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    path = '${directory.path}/library.sqlite';
  });

  LocalDatabase open() {
    final db = openLocalDatabase(path);
    addTearDown(db.close);
    return db;
  }

  group('file-backed SQLite', () => databaseContract(open));
  test('v15 keeps legacy watched edits and the last known resume position', () {
    final db = open();
    db.beginSection(LibraryKind.series)
      ..stage([ListingRow('a', 'Show')])
      ..commit();
    db.cacheEpisodes('a', 'Show', [
      EpisodeRow('1', 'First'),
      EpisodeRow('2', 'Next'),
    ]);
    db.close();
    final old = sqlite3.open(path)
      ..execute('DROP INDEX playback_activity')
      ..execute('ALTER TABLE watch_progress DROP COLUMN playback_completion')
      ..execute(
        "INSERT INTO watch_progress VALUES('series','a','1',5000000,10,'12','off'),('series','a','2',NULL,20,NULL,NULL)",
      )
      ..userVersion = 15;
    old.close();
    final upgraded = open();
    final row = upgraded.unfinishedTitles(1).single;
    expect(row.episodeId, '1');
    expect(row.position, const Duration(seconds: 5));
    expect(upgraded.progress.read(ProgressKey.episode('a', '1'))!.tracks, (
      audio: '12',
      subtitle: 'off',
    ));
    expect(
      upgraded.progress.read(ProgressKey.episode('a', '2'))!.watched,
      isTrue,
    );
  });

  test(
    'v14 upgrades position in place and saves tracks together across reopen',
    () {
      final key = ProgressKey.movie('1');
      final db = open();
      db.beginSection(LibraryKind.movies)
        ..stage([ListingRow('1', 'Movie')])
        ..commit();
      db.close();
      final fixture = sqlite3.open(path)
        ..execute('DROP INDEX playback_activity')
        ..execute('ALTER TABLE watch_progress DROP COLUMN playback_completion')
        ..execute('ALTER TABLE watch_progress DROP COLUMN audio_track')
        ..execute('ALTER TABLE watch_progress DROP COLUMN subtitle_track')
        ..execute(
          "INSERT INTO watch_progress VALUES('movies','1','',5000000,10)",
        )
        ..userVersion = 14;
      fixture.close();
      final upgraded = open();
      final old = upgraded.progress.read(key)!;
      expect(old.position, const Duration(seconds: 5));
      expect(old.tracks, (audio: null, subtitle: null));
      const tracks = (audio: '25:2:1', subtitle: 'off');
      upgraded.progress
          .begin(key)
          .save(
            WatchProgress.resume(old.position!, old.updated, tracks: tracks),
          );
      upgraded.close();
      expect(open().progress.read(key)!.tracks, tracks);
    },
  );

  test('v11 preserves catalogue and preferences, stores movie and episode across relaunch', () {
    final old = open();
    for (final kind in [LibraryKind.movies, LibraryKind.series]) {
      old.beginSection(kind)
        ..stage([ListingRow('1', 'Same')])
        ..commit();
    }
    old.cacheEpisodes('1', 'Same', [EpisodeRow('1', 'Same')]);
    final movie = ProgressKey.movie('1');
    final episode = ProgressKey.episode('1', '1');
    old.save(movie.listing, enabled: true);
    old.close();
    final legacy = sqlite3.open(path)
      ..execute('DROP TABLE watch_progress')
      ..userVersion = 11;
    legacy.close();

    final upgraded = open();
    expect(upgraded.isSaved(movie.listing), isTrue);
    expect(upgraded.progress.read(movie), isNull);
    final at = DateTime.utc(2027, 2, 3, 4, 5, 6, 7, 8);
    const position = Duration(seconds: 87, milliseconds: 54);
    upgraded.progress.begin(movie).save(WatchProgress.watched(at));
    final last = upgraded.progress.begin(episode);
    last.save(WatchProgress.resume(position, at));
    // No final checkpoint on shutdown. The preceding checkpoint must survive.
    upgraded.close();

    final reopened = open();
    expect(last.save(WatchProgress.watched(at)), isFalse);
    expect(reopened.progress.read(movie)!.watched, isTrue);
    expect(reopened.progress.read(episode)!.updated, at);
    expect(reopened.progress.read(episode)!.position, position);
    reopened.progress.begin(episode, restart: true);
    reopened.close();
    expect(open().progress.read(episode), isNull);
  });

  test(
    'v12 backfill rolls back on failure, retries and persists across relaunch',
    () {
      const kind = LibraryKind.movies;
      final db = open();
      final rows = [
        ListingRow('1', 'No date'),
        ListingRow('2', 'Later', added: '2025-12-01'),
        ListingRow('3', 'Earlier', added: '2024-01-01'),
      ];
      db.beginSection(kind)
        ..stage(rows)
        ..commit(success: DateTime.utc(2025));
      final key = ProgressKey.movie('1');
      db.progress
          .begin(key)
          .save(
            WatchProgress.resume(
              const Duration(seconds: 12),
              DateTime.utc(2025),
            ),
          );
      db.close();
      final old = sqlite3.open(path)
        ..execute('DROP INDEX recent_titles')
        ..execute('DROP INDEX playback_activity')
        ..execute('DROP TABLE import_dates')
        ..execute('ALTER TABLE channels DROP COLUMN added_ms')
        ..execute('ALTER TABLE favourites RENAME TO missing')
        ..userVersion = 12;
      old.close();
      expect(open, throwsA(DatabaseFailure.migration));
      final retry = sqlite3.open(path);
      expect(retry.userVersion, 12);
      expect(
        retry.select('PRAGMA table_info(channels)').map((r) => r['name']),
        isNot(contains('added_ms')),
      );
      expect(retry.select('PRAGMA table_info(import_dates)'), isEmpty);
      retry.execute('ALTER TABLE missing RENAME TO favourites');
      retry.close();
      final upgraded = open();
      expect(upgraded.recentTitles(kind, 3).map((r) => r.id), ['2', '1', '3']);
      upgraded.beginSection(kind)
        ..stage(rows.reversed)
        ..commit(success: DateTime.utc(2027));
      upgraded.close();
      final reopened = open();
      expect(reopened.recentTitles(kind, 3).map((r) => r.id), ['2', '1', '3']);
      expect(reopened.unfinishedTitles(1).single.listing, key.listing);
      reopened.reset();
      reopened.close();
      final check = sqlite3.open(path);
      expect(check.select('SELECT * FROM import_dates'), isEmpty);
      check.close();
    },
  );

  test('a stale episode cache cannot attach to a different parent title', () {
    final db = open();
    db.beginSection(LibraryKind.series)
      ..stage([ListingRow('1', 'Original')])
      ..commit();
    db.cacheEpisodes('1', 'Original', [EpisodeRow('1', 'Former episode')]);
    final id = ProgressKey.episode('1', '1');
    db.progress
        .begin(id)
        .save(
          WatchProgress.resume(const Duration(seconds: 21), DateTime.utc(2026)),
        );
    db.close();
    final stale = sqlite3.open(path)
      ..execute("UPDATE channels SET title='Replacement' WHERE kind='series'");
    stale.close();
    final reopened = open();
    expect(reopened.unfinishedTitles(1), isEmpty);
    expect(reopened.progress.read(id), isNull);
    expect(
      () => reopened.cacheEpisodes('1', 'Original', [
        EpisodeRow('1', 'Stale response'),
      ]),
      throwsA(DatabaseFailure.invalid),
    );
    expect(reopened.seriesDetails('1', 'Replacement'), isNull);
  });

  // The channel observations branch can set user_version before progress ships.
  void channelOnlyV12() {
    final seed = open();
    for (final kind in LibraryKind.values) {
      seed.beginSection(kind)
        ..stage([ListingRow('1', 'Same')])
        ..commit();
    }
    seed.cacheEpisodes('1', 'Same', [EpisodeRow('1', 'Pilot')]);
    seed.close();
    final fixture = sqlite3.open(path)
      ..execute('DROP TABLE watch_progress')
      ..execute('''CREATE TABLE IF NOT EXISTS channel_video(
        id TEXT PRIMARY KEY NOT NULL, codec TEXT, width INTEGER,
        height INTEGER, fps REAL)''')
      ..execute("INSERT INTO channel_video VALUES('1','hevc',3840,2160,59.94)")
      ..userVersion = 12;
    fixture.close();
  }

  void checkChannel(Database db, {int version = 16}) {
    expect(db.userVersion, version);
    expect(db.select('SELECT * FROM channel_video').single.values, [
      '1',
      'hevc',
      3840,
      2160,
      59.94,
    ]);
  }

  test('one reset clears both video and progress after upgrades', () {
    channelOnlyV12();
    final db = open();
    final key = ProgressKey.movie('1');
    expect(
      db.progress.begin(key).save(WatchProgress.watched(DateTime.utc(2027))),
      isTrue,
    );
    expect(db.channelVideos({'1'}), isNotEmpty);
    expect(db.progress.read(key), isNotNull);
    db.reset();
    db.close();
    final reopened = sqlite3.open(path);
    expect(reopened.select('SELECT * FROM channel_video'), isEmpty);
    expect(reopened.select('SELECT * FROM watch_progress'), isEmpty);
    reopened.close();
  });

  test('channel-only v12 gains progress without losing video observations', () {
    channelOnlyV12();
    final db = open();
    final movie = ProgressKey.movie('1');
    final episode = ProgressKey.episode('1', '1');
    final at = DateTime.utc(2027);
    const position = Duration(seconds: 42);
    expect(db.progress.read(movie), isNull);
    final writer = db.progress.begin(movie);
    expect(writer.save(WatchProgress.resume(position, at)), isTrue);
    expect(writer.save(WatchProgress.watched(at)), isTrue);
    expect(
      db.progress.begin(episode).save(WatchProgress.resume(position, at)),
      isTrue,
    );
    db.close();

    final reopened = open();
    expect(reopened.progress.read(movie)!.watched, isTrue);
    expect(reopened.progress.read(episode)!.position, position);
    expect(reopened.progress.markWatched(movie, null), isTrue);
    reopened.close();
    final persisted = sqlite3.open(path);
    checkChannel(persisted);
    expect(
      persisted.select('SELECT kind FROM watch_progress').single['kind'],
      'series',
    );
    persisted.close();
  });

  test(
    'v12 rejects an invalid progress conflict target and preserves both tables',
    () {
      channelOnlyV12();
      final broken = sqlite3.open(path)
        ..execute(
          '''CREATE TABLE watch_progress(
        kind TEXT, listing TEXT, episode TEXT, position_us INTEGER, updated_us INTEGER)''',
        )
        ..execute(
          "INSERT INTO watch_progress VALUES('movies','1','',5000000,10)",
        );
      broken.close();
      expect(open, throwsA(DatabaseFailure.migration));
      final retry = sqlite3.open(path);
      checkChannel(retry, version: 12);
      expect(retry.select('SELECT * FROM watch_progress').single.values, [
        'movies',
        '1',
        '',
        5000000,
        10,
      ]);
      retry.execute(
        'CREATE UNIQUE INDEX ids ON watch_progress(kind,listing,episode)',
      );
      retry.close();
      expect(
        open().progress.read(ProgressKey.movie('1'))!.position,
        const Duration(seconds: 5),
      );
    },
  );

  test(
    'v12 rolls back progress creation when later schema validation fails',
    () {
      channelOnlyV12();
      final broken = sqlite3.open(path)
        ..execute('ALTER TABLE favourites RENAME TO saved_favourites');
      broken.close();
      expect(open, throwsA(DatabaseFailure.migration));
      final retry = sqlite3.open(path);
      checkChannel(retry, version: 12);
      expect(
        retry.select(
          "SELECT name FROM sqlite_master WHERE name='watch_progress'",
        ),
        isEmpty,
      );
      retry.execute('ALTER TABLE saved_favourites RENAME TO favourites');
      retry.close();
      expect(open().progress.read(ProgressKey.movie('1')), isNull);
    },
  );

  test(
    'an interrupted writer leaves its last committed checkpoint readable',
    () async {
      final db = open();
      db.beginSection(LibraryKind.movies)
        ..stage([ListingRow('1', 'Movie')])
        ..commit();
      db.close();
      final ready = ReceivePort(), exited = ReceivePort();
      final isolate = await Isolate.spawn(
        _playUntilInterrupted,
        (path, ready.sendPort),
        onError: ready.sendPort,
        onExit: exited.sendPort,
      );
      try {
        expect(await ready.first, isTrue);
      } finally {
        isolate.kill(priority: Isolate.immediate);
        await exited.first;
        ready.close();
        exited.close();
      }
      expect(
        open().progress.read(ProgressKey.movie('1'))!.position,
        const Duration(seconds: 15),
      );
    },
  );

  test(
    'incomplete progress schema rolls back the v11 upgrade and preserves data',
    () {
      final db = open();
      final key = LibraryKey(LibraryKind.movies, '1');
      db.save(key, enabled: true);
      db.close();
      final broken = sqlite3.open(path)
        ..execute('DROP TABLE watch_progress')
        ..execute('CREATE TABLE watch_progress (kind TEXT)')
        ..userVersion = 11;
      broken.close();
      expect(open, throwsA(DatabaseFailure.migration));
      final retry = sqlite3.open(path);
      expect(retry.userVersion, 11);
      retry.execute('DROP TABLE watch_progress');
      retry.close();
      expect(open().isSaved(key), isTrue);
    },
  );

  test(
    'v11 upgrade refuses progress columns without a unique conflict target',
    () {
      final db = open();
      final key = LibraryKey(LibraryKind.movies, '1');
      db.save(key, enabled: true);
      db.close();
      final broken = sqlite3.open(path)
        ..execute('DROP TABLE watch_progress')
        ..execute(
          'CREATE TABLE watch_progress(kind TEXT,listing TEXT,episode TEXT,position_us INTEGER,updated_us INTEGER)',
        )
        ..userVersion = 11;
      broken.close();
      expect(open, throwsA(DatabaseFailure.migration));
      final retry = sqlite3.open(path);
      expect(retry.userVersion, 11);
      retry.execute(
        'CREATE UNIQUE INDEX ids ON watch_progress(kind,listing,episode)',
      );
      retry.close();
      expect(open().isSaved(key), isTrue);
    },
  );

  test('a failed progress write leaves the last checkpoint intact and emits nothing', () async {
    final db = open();
    db.beginSection(LibraryKind.movies)
      ..stage([ListingRow('1', 'Movie')])
      ..commit();
    final key = ProgressKey.movie('1');
    final writer = db.progress.begin(key);
    final at = DateTime.utc(2027);
    const position = Duration(seconds: 15);
    writer.save(WatchProgress.resume(position, at));
    final control = sqlite3.open(path);
    control.execute(
      "CREATE TRIGGER block_checkpoint BEFORE UPDATE ON watch_progress BEGIN SELECT RAISE(ABORT,'blocked'); END",
    );
    control.close();
    final events = <DatabaseChange>[];
    final subscription = db.changes.listen(events.add);
    addTearDown(subscription.cancel);
    expect(
      () => writer.save(WatchProgress.watched(at)),
      throwsA(DatabaseFailure.storage),
    );
    expect(db.progress.read(key)!.position, position);
    await Future<void>.delayed(Duration.zero);
    expect(events, isEmpty);
  });

  test('v11 adds channel observations, persists across restart and isolates libraries', () {
    final old = open();
    old.beginSection(LibraryKind.live)
      ..stage([ListingRow('1', 'Live')])
      ..commit();
    old.close();
    final fixture = sqlite3.open(path)
      ..execute('DROP TABLE channel_video')
      ..userVersion = 11;
    fixture.close();
    const video = (
      codec: ChannelCodec.hevc,
      width: 3840,
      height: 2160,
      fps: 59.94,
    );
    final db = open();
    db.observeChannel('1', video);
    db.close();
    expect(open().channelVideos({'1'})['1'], video);
    final other = openLocalDatabase('$path.other');
    addTearDown(other.close);
    other.beginSection(LibraryKind.live)
      ..stage([ListingRow('1', 'Live')])
      ..commit();
    expect(other.channelVideos({'1'}), isEmpty);
  });
  test(
    'watch-progress v12 gains channel observations without losing progress',
    () {
      final seed = open();
      seed.beginSection(LibraryKind.live)
        ..stage([ListingRow('1', 'Live')])
        ..commit();
      seed.close();
      final fixture = sqlite3.open(path)
        ..execute('DROP TABLE channel_video')
        ..execute('DROP TABLE watch_progress')
        ..execute('''CREATE TABLE watch_progress(
        kind TEXT NOT NULL, listing TEXT NOT NULL, episode TEXT NOT NULL,
        position_us INTEGER CHECK (position_us > 0), updated_us INTEGER NOT NULL,
        CHECK ((kind='movies' AND episode='') OR (kind='series' AND episode!='')),
        PRIMARY KEY(kind,listing,episode))''')
        ..execute(
          "INSERT INTO watch_progress VALUES('movies','1','',5000000,10)",
        )
        ..userVersion = 12;
      fixture.close();
      const video = (
        codec: ChannelCodec.av1,
        width: 1920,
        height: 1080,
        fps: 50.0,
      );
      final upgraded = open();
      upgraded.observeChannel('1', video);
      upgraded.close();
      final saved = sqlite3.open(path);
      expect(saved.userVersion, 16);
      expect(saved.select('SELECT * FROM watch_progress').single.values, [
        'movies',
        '1',
        '',
        5000000,
        10,
        null,
        null,
        0,
      ]);
      saved.close();
      expect(open().channelVideos({'1'})['1'], video);
    },
  );

  for (final version in [10, 12]) {
    test(
      'v$version refuses missing channel conflict target and rolls back',
      () {
        open().close();
        final fixture = sqlite3.open(path)
          ..execute('DROP TABLE channel_video')
          ..execute(
            'CREATE TABLE channel_video(id TEXT,codec TEXT,width INTEGER,height INTEGER,fps REAL)',
          )
          ..execute("INSERT INTO channel_video VALUES('1','av1',1920,1080,50)")
          ..userVersion = version;
        if (version == 10) fixture.execute('DROP TABLE guide_offsets');
        fixture.close();
        expect(open, throwsA(DatabaseFailure.migration));
        final original = sqlite3.open(path);
        expect(original.userVersion, version);
        expect(original.select('SELECT * FROM channel_video').single.values, [
          '1',
          'av1',
          1920,
          1080,
          50.0,
        ]);
        if (version == 10) {
          expect(
            original.select(
              "SELECT name FROM sqlite_master WHERE name='guide_offsets'",
            ),
            isEmpty,
          );
        }
        original.execute(
          'CREATE UNIQUE INDEX observation_id ON channel_video(id)',
        );
        original.close();
        open().close();
      },
    );
  }

  test(
    'v9 guide survives upgrade and retains descriptions on refresh and restart',
    () {
      final at = DateTime.utc(2027);
      final end = at.add(const Duration(hours: 1));
      const source = GuideSource.provider;
      final window = GuideWindow(source, 'channel', at, end);
      void publish(LocalDatabase db) {
        db.beginGuide(source)
          ..stage([
            GuideStation('channel'),
            GuideInterval(
              'channel',
              at,
              end,
              'Programme',
              description: 'Synopsis',
            ),
          ])
          ..commit(at);
      }

      final old = open();
      publish(old);
      old.close();
      final fixture = sqlite3.open(path)
        ..execute('ALTER TABLE guide_entries DROP COLUMN description')
        ..userVersion = 9;
      fixture.close();
      final upgraded = open();
      expect(upgraded.programmes(window).single.title, 'Programme');
      expect(upgraded.programmes(window).single.description, isNull);
      publish(upgraded);
      upgraded.close();
      expect(open().programmes(window).single.description, 'Synopsis');
    },
  );

  for (final legacyShape in ['v9', 'v10 descriptions', 'v10 corrections']) {
    test(
      '$legacyShape preserves stations and reopens mappings and descriptions at v16',
      () {
        final labels = legacyShape == 'v10 corrections';
        final descriptions = legacyShape == 'v10 descriptions';
        final old = open();
        final at = DateTime.utc(2027);
        old.beginSection(LibraryKind.live)
          ..stage([ListingRow('1', 'News', guideId: 'a')])
          ..commit();
        void publish(LocalDatabase db, String name) {
          db.beginGuide(GuideSource.provider)
            ..stage([
              GuideStation('a', name),
              GuideInterval(
                'a',
                at,
                at.add(const Duration(hours: 1)),
                'Report',
                description: 'Summary',
              ),
            ])
            ..commit(at);
        }

        const settings = GuideSettings(
          manual: (source: GuideSource.provider, id: 'a'),
          provider: 60,
          extra: -90,
          channel: -15,
        );
        publish(old, 'Old');
        if (labels) old.saveGuideSettings('1', settings);
        old.close();
        final legacy = sqlite3.open(path);
        if (!labels) {
          legacy.execute('DROP TABLE guide_mapping');
          legacy.execute('DROP TABLE guide_offsets');
          legacy.execute('ALTER TABLE guide_stations DROP COLUMN label');
        }
        if (!descriptions)
          legacy.execute('ALTER TABLE guide_entries DROP COLUMN description');
        legacy.userVersion = legacyShape == 'v9' ? 9 : 10;
        legacy.close();
        final db = open();
        final window = GuideWindow(
          GuideSource.provider,
          'a',
          at,
          at.add(const Duration(hours: 1)),
        );
        expect(
          db.programmes(window).single.description,
          descriptions ? 'Summary' : null,
        );
        expect(db.findStations('a', 0).single.name, labels ? 'Old' : null);
        if (labels) {
          expect(db.guideSettings('1')!.manual, settings.manual);
          expect(db.guideSettings('1')!.channel, -15);
        } else {
          db.saveGuideSettings('1', settings);
        }
        publish(db, 'Regional');
        db.close();
        final upgraded = sqlite3.open(path);
        expect(upgraded.userVersion, 16);
        upgraded.close();
        final restored = open();
        expect(restored.programmes(window).single.description, 'Summary');
        expect(restored.findStations('Reg', 0).single.key, settings.manual);
        final actual = restored.guideSettings('1')!;
        expect(
          [actual.provider, actual.extra, actual.channel, actual.manual],
          [60, -90, -15, settings.manual],
        );
      },
    );
  }
  test(
    'removing the extra guide clears only its mappings, even after reopening',
    () {
      final db = open();
      final start = DateTime.utc(2027);
      db.beginSection(LibraryKind.live)
        ..stage([ListingRow('1', 'One', guideId: 'a'), ListingRow('2', 'Two')])
        ..commit();
      for (final feed in GuideSource.values) {
        db.beginGuide(feed)
          ..stage([
            GuideStation('a'),
            GuideInterval(
              'a',
              start,
              start.add(const Duration(hours: 1)),
              'News',
            ),
          ])
          ..commit(start);
      }
      const provider = (source: GuideSource.provider, id: 'a');
      db.saveGuideSettings(
        '1',
        const GuideSettings(
          manual: (source: GuideSource.extra, id: 'a'),
          channel: -15,
        ),
      );
      db.saveGuideSettings(
        '2',
        const GuideSettings(
          manual: provider,
          channel: 20,
          provider: 60,
          extra: -90,
        ),
      );
      db.removeExtraGuide();
      db.close();
      final restored = open();
      expect(restored.guideSettings('1')!.manual, isNull);
      expect(restored.guideSettings('1')!.channel, -15);
      expect(restored.guideSettings('1')!.provider, 60);
      expect(restored.guideSettings('1')!.extra, -90);
      expect(restored.guideSettings('2')!.manual, provider);
      expect(restored.guideSettings('2')!.channel, 20);
      expect(restored.hasStation(GuideSource.provider, 'a'), isTrue);
      expect(restored.hasStation(GuideSource.extra, 'a'), isFalse);
    },
  );
  test('saved IDs survive rename, disappearance, restoration and file reopen independently', () {
    final db = open();
    void publish(LocalDatabase store, LibraryKind kind, String? title) {
      store.beginSection(kind)
        ..stage([
          if (title != null) ListingRow('7', title),
          ListingRow('8', 'Other'),
        ])
        ..commit();
    }

    for (final kind in LibraryKind.values) {
      publish(db, kind, 'Initial');
      db.save(LibraryKey(kind, '7'), enabled: true);
    }
    publish(db, LibraryKind.movies, 'Renamed');
    publish(db, LibraryKind.series, null);
    db.close();
    final restored = open();
    List<String> saved(LibraryKind kind) => restored
        .listings(LibraryPage(kind, group: LibraryPage.favourites))
        .map((e) => e.title)
        .toList();
    expect(saved(LibraryKind.movies), ['Renamed']);
    expect(saved(LibraryKind.series), isEmpty);
    publish(restored, LibraryKind.series, 'Returned');
    restored.save(LibraryKey(LibraryKind.live, '7'), enabled: false);
    expect(saved(LibraryKind.live), isEmpty);
    expect(saved(LibraryKind.movies), ['Renamed']);
    expect(saved(LibraryKind.series), ['Returned']);
  });
  test('v8 library reopens episodes and specials offline', () {
    final old = open();
    old.beginSection(LibraryKind.series)
      ..stage([ListingRow('1', 'Cached series')])
      ..commit();
    old.close();
    final fixture = sqlite3.open(path)
      ..execute('DROP TABLE episodes')
      ..execute('DROP TABLE series_cache')
      ..userVersion = 8;
    fixture.close();
    final upgraded = open();
    upgraded.cacheEpisodes(
      '1',
      'Cached series',
      [EpisodeRow('22', 'Pilot', season: 0, summary: 'Introduction')],
      extras: TitleExtras(
        summary: 'Series synopsis',
        year: '2026',
        rating: '8',
      ),
    );
    upgraded.close();
    final saved = open().seriesDetails('1', 'Cached series')!;
    expect(saved.extras?.summary, 'Series synopsis');
    expect(saved.extras?.year, '2026');
    expect(saved.extras?.rating, '8');
    final row = saved.rows.single;
    expect(row.season, 0);
    expect(row.summary, 'Introduction');
  });
  test('v7 library upgrades in place and reopens movie details offline', () {
    final old = open();
    old.beginSection(LibraryKind.movies)
      ..stage([ListingRow('1', 'Cached film')])
      ..commit();
    old.close();
    final fixture = sqlite3.open(path)
      ..execute('DROP TABLE movie_extras')
      ..userVersion = 7;
    fixture.close();
    final upgraded = open();
    upgraded.cacheMovie(
      '1',
      'Cached film',
      TitleExtras(duration: '76 minutes'),
    );
    upgraded.close();
    expect(open().movieExtras('1', 'Cached film')?.duration, '76 minutes');
  });

  ChannelRecord row(int id) =>
      ChannelRecord(ChannelId(id), ChannelGroupId(1), 'Station $id');
  final first = ChannelPage(limit: 1);

  test('v6 migration and relaunch persist restrictions and throttling but discard grants', () {
    const kind = LibraryKind.movies;
    final key = LibraryKey(kind, 'stable');
    final db = open();
    db.beginSection(kind)
      ..stage([
        GroupRow(key.id, 'Group'),
        ListingRow('item', 'Title', groups: [key.id]),
      ])
      ..commit();
    db.close();
    final fixture = sqlite3.open(path)
      ..execute('DROP TABLE protected_groups')
      ..execute('DROP TABLE pin_state')
      ..userVersion = 6;
    fixture.close();
    final upgraded = open();
    expect(upgraded.visibleCount(kind), 1);
    upgraded.setProtected(key, enabled: true);
    upgraded.unlockGroup(key);
    final attempts = (failures: 4, retryAfter: DateTime.utc(2027));
    upgraded.recordAttempts(attempts);
    expect(upgraded.visibleCount(kind), 1);
    upgraded.close();
    final reopened = open();
    expect(reopened.groupAccess(key), GroupAccess.locked);
    expect(reopened.visibleCount(kind), 0);
    expect(reopened.pinAttempts, attempts);
    reopened.markResetPending();
    reopened.close();
    expect(open().resetPending, isTrue);
  });

  test('v5 upgrades preserve provider order, custom order and hidden flags survive relaunch', () async {
    const kind = LibraryKind.live;
    final first = open();
    first.beginSection(kind)
      ..stage([GroupRow('1', 'First'), GroupRow('2', 'Second')])
      ..commit();
    first.close();
    final legacy = sqlite3.open(path)
      ..execute('DROP TABLE group_preferences')
      ..userVersion = 5;
    legacy.close();
    final upgraded = open();
    upgraded.changeGroup(LibraryKey(kind, '1'), GroupChange.down);
    upgraded.changeGroup(LibraryKey(kind, '2'), GroupChange.hide);
    upgraded.close();
    final db = open();
    final refresh = db.beginLoad(kind);
    await refresh.add([
      GroupRow('3', 'Third'),
      GroupRow('1', 'First'),
      GroupRow('2', 'Second'),
    ]);
    await refresh.finish();
    db.close();
    final again = open();
    expect(again.groups(LibraryPage(kind)).map((r) => r.id), ['1', '3']);
    expect(
      again.groups(LibraryPage(kind, includeHidden: true)).first.hidden,
      isTrue,
    );
    again.changeGroup(LibraryKey(kind, '2'), GroupChange.restore);
    expect(again.groups(LibraryPage(kind)).map((r) => r.id), ['2', '1', '3']);
    again.resetGroups(kind);
    expect(again.groups(LibraryPage(kind)).map((r) => r.id), ['3', '1', '2']);
  });
  test('guide snapshot and UTC freshness survive an offline restart', () {
    const source = GuideSource.provider;
    final time = DateTime.utc(2026);
    final db = open();
    db.beginGuide(source)
      ..stage([
        GuideStation('a'),
        GuideInterval('a', time, time.add(const Duration(hours: 1)), 'News'),
      ])
      ..commit(time);
    db.close();
    final restored = open();
    expect(restored.guideSuccess(source), time);
    expect(
      restored
          .programmes(
            GuideWindow(
              source,
              'a',
              time,
              time.add(const Duration(minutes: 5)),
            ),
          )
          .single
          .title,
      'News',
    );
  });
  test(
    'only committed rows and personal data survive reopen, reset persists',
    () {
      final db = open();
      db.beginCatalogue()
        ..stage(ChannelBatch([row(1)]))
        ..commit();
      db.setFavourite(ChannelId(1), enabled: true);
      db.beginCatalogue().stage(ChannelBatch([row(2)]));
      db.close();
      final restored = open();
      expect(restored.channels(first).single.channel.id, ChannelId(1));
      expect(restored.channels(first).single.favourite, isTrue);
      restored.reset();
      restored.close();
      final cleared = open();
      expect(cleared.channels(first), isEmpty);
      cleared.beginCatalogue()
        ..stage(ChannelBatch([row(1)]))
        ..commit();
      expect(cleared.channels(first).single.favourite, isFalse);
    },
  );

  test(
    'v2 upgrades preserve live rows and favourites, including after reopening',
    () {
      final old = sqlite3.open(path);
      old.execute(
        'CREATE TABLE channels (id INTEGER PRIMARY KEY,group_id INTEGER NOT NULL,title TEXT NOT NULL)',
      );
      old.execute('CREATE TABLE favourites (id INTEGER PRIMARY KEY)');
      old.execute("INSERT INTO channels VALUES(9,3,'Live')");
      old.execute('INSERT INTO favourites VALUES(9)');
      old.userVersion = 2;
      old.close();
      final db = open();
      expect(LibraryKind.values.map(db.count), [1, null, null]);
      expect(db.listings(LibraryPage(LibraryKind.live)).single.groups, ['3']);
      db.beginSection(LibraryKind.movies).commit();
      db.close();
      final restored = open();
      expect(LibraryKind.values.map(restored.count), [1, 0, null]);
      expect(restored.channels(first).single.favourite, isTrue);
    },
  );

  test(
    'immediate reopen after cancelling the writer preserves the last snapshot',
    () async {
      const kind = LibraryKind.live;
      var db = open();
      db.beginSection(kind)
        ..stage([ListingRow('9', 'Saved')])
        ..commit();
      for (var attempt = 0; attempt < 10; attempt++) {
        final pending = db.beginLoad(kind);
        final work = pending.add([ListingRow('3', 'Unexpected')]);
        pending.rollback();
        await expectLater(work, throwsA(DatabaseFailure.finished));
        final staged = db.beginLoad(kind);
        await staged.add([ListingRow('4', 'Temporary')]);
        db.close();
        await expectLater(staged.finish(), throwsA(DatabaseFailure.finished));
        db = open();
        expect(db.listings(LibraryPage(kind)).single.title, 'Saved');
      }
    },
  );

  test(
    'v3 upgrades keep dormant preferences and never invent a publication time',
    () {
      final original = open();
      original.beginSection(LibraryKind.movies)
        ..stage([ListingRow('3', 'Saved')])
        ..commit();
      original.close();
      final legacy = sqlite3.open(path);
      legacy.execute('ALTER TABLE published DROP COLUMN success_ms');
      legacy.execute('DROP TABLE favourites');
      legacy.execute(
        'CREATE TABLE favourites(id INTEGER PRIMARY KEY CHECK(id>0))',
      );
      legacy.execute('INSERT INTO favourites VALUES(3)');
      for (final table in [
        'group_preferences',
        'guide_sources',
        'guide_stations',
        'guide_entries',
      ]) {
        legacy.execute('DROP TABLE $table');
      }
      legacy.userVersion = 3;
      legacy.close();
      final restored = open();
      expect(restored.lastSuccess(LibraryKind.movies), isNull);
      expect(
        restored.listings(LibraryPage(LibraryKind.movies)).single.title,
        'Saved',
      );
      expect(restored.isSaved(LibraryKey(LibraryKind.live, '3')), isTrue);
      expect(restored.isSaved(LibraryKey(LibraryKind.movies, '3')), isFalse);
    },
  );

  test(
    'stationary refresh skips position churn and updates all metadata',
    () async {
      const kind = LibraryKind.movies;
      final db = open();
      db.beginSection(kind)
        ..stage([
          GroupRow('a', 'A'),
          GroupRow('b', 'B'),
          ListingRow('1', 'Original', groups: ['b', 'a']),
        ])
        ..commit();
      final control = sqlite3.open(path);
      addTearDown(control.close);
      // Fail if an unchanged position is evacuated, or a membership whose
      // only mutable field is its position is rewritten at all.
      for (final table in ['channels', 'provider_groups', 'memberships']) {
        final guard = table == 'memberships'
            ? ''
            : 'WHEN NEW.position != OLD.position';
        control.execute(
          '''CREATE TRIGGER guard_$table BEFORE UPDATE ON $table $guard
           BEGIN SELECT RAISE(ABORT,'redundant write'); END''',
        );
      }
      final refresh = db.beginLoad(kind);
      await refresh.add([GroupRow('a', 'Updated'), GroupRow('b', 'B')]);
      await refresh.add([
        ListingRow(
          '1',
          'New',
          groups: ['b', 'a'],
          artwork: '/poster.png',
          summary: 'Summary',
          rating: '9',
          year: '2026',
          added: '1700000000',
          format: 'mkv',
          guideId: 'station',
        ),
      ]);
      await refresh.finish();
      expect(db.groups(LibraryPage(kind)).first.title, 'Updated');
      final row = db.listings(LibraryPage(kind)).single;
      expect(row.groups, ['b', 'a']);
      expect(
        [
          row.title,
          row.artwork,
          row.summary,
          row.rating,
          row.year,
          row.added,
          row.format,
          row.guideId,
        ],
        [
          'New',
          '/poster.png',
          'Summary',
          '9',
          '2026',
          '1700000000',
          'mkv',
          'station',
        ],
      );
      final values = control
          .select('SELECT numeric_id,added_ms FROM channels')
          .single;
      expect(values['numeric_id'], 1);
      expect(values['added_ms'], 1700000000000);
    },
  );

  test(
    'mixed swaps preserve composite membership order and locked access',
    () async {
      const kind = LibraryKind.movies;
      final db = open();
      db.beginSection(kind)
        ..stage([
          GroupRow('a', 'A'),
          GroupRow('b', 'B'),
          GroupRow('c', 'C'),
          ListingRow('1', 'First', groups: ['a', 'b']),
          ListingRow('2', 'Second', groups: ['a']),
          ListingRow('3', 'Third', groups: ['b']),
          ListingRow('4', 'Removed', groups: ['c']),
        ])
        ..commit();
      final locked = LibraryKey(kind, 'b');
      db.setProtected(locked, enabled: true);
      final refresh = db.beginLoad(kind);
      await refresh.add([
        GroupRow('b', 'B'),
        GroupRow('a', 'A'),
        GroupRow('d', 'D'),
        ListingRow('1', 'First', groups: ['b', 'a']),
        ListingRow('3', 'Third', groups: ['b']),
        ListingRow('2', 'Second', groups: ['a']),
        ListingRow('5', 'Inserted', groups: ['d']),
      ]);
      await refresh.finish();
      final page = LibraryPage(kind);
      expect(db.listings(page).map((row) => row.id), ['2', '5']);
      db.unlockGroup(locked);
      expect(db.groups(page).map((row) => row.id), ['b', 'a', 'd']);
      final rows = db.listings(page);
      expect(rows.map((row) => row.id), ['1', '3', '2', '5']);
      expect(rows.map((row) => row.groups), [
        ['b', 'a'],
        ['b'],
        ['a'],
        ['d'],
      ]);
      db.relockGroups();
      expect(db.listings(page).map((row) => row.id), ['2', '5']);
    },
  );

  test(
    'late publication fault rolls back rows, order and success time together',
    () async {
      const kind = LibraryKind.live;
      final yesterday = DateTime.utc(2026, 11, 19);
      final db = open();
      db.beginSection(kind)
        ..stage([ListingRow('7', 'News'), ListingRow('6', 'Travel')])
        ..commit(success: yesterday);
      final control = sqlite3.open(path);
      addTearDown(control.close);
      int rowId() =>
          control
                  .select("SELECT rowid FROM channels WHERE id='7'")
                  .single['rowid']
              as int;
      final initial = rowId();
      control.execute(
        "CREATE TRIGGER fail BEFORE INSERT ON published BEGIN SELECT RAISE(ABORT,'simulated'); END",
      );
      final events = <DatabaseChange>[];
      final sub = db.changes.listen(events.add);
      addTearDown(sub.cancel);
      final today = yesterday.add(const Duration(days: 1));
      Future<void> publish() async {
        final tx = db.beginLoad(kind);
        await tx.add([ListingRow('6', 'Travel'), ListingRow('7', 'Renamed')]);
        await tx.finish(success: today);
      }

      await expectLater(publish(), throwsA(DatabaseFailure.storage));
      expect(db.lastSuccess(kind), yesterday);
      expect(db.listings(LibraryPage(kind)).first.title, 'News');
      expect(events, isEmpty);
      control.execute('DROP TRIGGER fail');
      await publish();
      expect(rowId(), initial);
      expect(db.listings(LibraryPage(kind)).last.title, 'Renamed');
      expect(db.lastSuccess(kind), today);
      db.close();
      expect(open().lastSuccess(kind), today);
    },
  );

  void prior({required int group}) {
    final fixture = sqlite3.open(path);
    fixture.execute(
      'CREATE TABLE channels (id INTEGER PRIMARY KEY, group_id INTEGER, title TEXT, favourite INTEGER)',
    );
    fixture.execute("INSERT INTO channels VALUES(9, ?, 'Local', 1)", [group]);
    fixture.userVersion = 1;
    fixture.close();
  }

  test('upgrade preserves typed IDs and splits out preferences', () {
    prior(group: 4);
    final db = open();
    final view = db.channels(first).single;
    expect(view.channel.group, ChannelGroupId(4));
    expect(view.channel.id, ChannelId(9));
    expect(view.channel.title, 'Local');
    expect(view.favourite, isTrue);
    db.beginCatalogue()
      ..stage(ChannelBatch([row(9)]))
      ..commit();
    db.close();
    expect(open().channels(first).single.favourite, isTrue);
  });

  test('failed migration rolls back DDL, rows and version, then can retry', () {
    prior(group: 0);
    expect(open, throwsA(DatabaseFailure.migration));
    final original = sqlite3.open(path);
    expect(original.userVersion, 1);
    expect(original.select('SELECT * FROM channels').single.values, [
      9,
      0,
      'Local',
      1,
    ]);
    expect(
      original
          .select("SELECT name FROM sqlite_master WHERE type='table'")
          .single['name'],
      'channels',
    );
    original.execute('UPDATE channels SET group_id = 1');
    original.close();
    expect(open().channels(first).single.favourite, isTrue);
  });

  test('do not migrate a provider address disguised as a title', () {
    prior(group: 1);
    final legacy = sqlite3.open(path);
    legacy.execute(
      "UPDATE channels SET title = 'https://synthetic.invalid/?token=test'",
    );
    legacy.close();
    expect(open, throwsA(DatabaseFailure.migration));
    final original = sqlite3.open(path);
    expect(original.userVersion, 1);
    original.close();
  });

  test('refuse a newer version without rewriting it', () {
    final fixture = sqlite3.open(path)..userVersion = 17;
    fixture.close();
    expect(open, throwsA(DatabaseFailure.migration));
    final original = sqlite3.open(path);
    expect(original.userVersion, 17);
    original.close();
  });

  test(
    'failure after deleting the prior snapshot rolls back without an event',
    () async {
      final db = open();
      db.beginCatalogue()
        ..stage(ChannelBatch([row(1)]))
        ..commit();
      final control = sqlite3.open(path);
      control.execute(
        "CREATE TRIGGER fail BEFORE INSERT ON channels BEGIN SELECT RAISE(ABORT, 'interrupted'); END",
      );
      control.close();
      final events = <DatabaseChange>[];
      final sub = db.changes.listen(events.add);
      addTearDown(sub.cancel);
      final refresh = db.beginCatalogue()..stage(ChannelBatch([row(2)]));
      expect(refresh.commit, throwsA(DatabaseFailure.storage));
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);
      expect(db.channels(first).single.channel.id, ChannelId(1));
      db.close();
      expect(open().channels(first).single.channel.id, ChannelId(1));
    },
  );

  test('page through a 20,000 channel import without exposing staged rows', () {
    final db = open();
    final tx = db.beginCatalogue();
    for (var i = 0; i < 20000; i += 500) {
      tx.stage(ChannelBatch(Iterable.generate(500, (j) => row(i + j + 1))));
      expect(db.channels(first), isEmpty);
    }
    tx.commit();
    ChannelId? cursor;
    for (var page = 1; page <= 100; page++) {
      final rows = db.channels(ChannelPage(after: cursor, limit: 200));
      expect(rows.length, 200);
      cursor = rows.last.channel.id;
      expect(cursor, ChannelId(page * 200));
    }
    expect(db.channels(ChannelPage(after: cursor, limit: 200)), isEmpty);
  });
}
