import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:guidecast/windows_search.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/search.dart';
import 'package:test/test.dart';

import 'library_scale_benchmark.dart' show ScalePageCheck;
import 'library_scale_diagnostics.dart';
import 'library_scale_fixture.dart';

void main() {
  late LocalDatabase db, writer;
  late StoredSearch search;
  late List<SearchSnapshotTiming> attempts;
  final movie = SearchQuery('movie 100000');
  void publishMovies(String suffix, DateTime success) {
    writer.beginSection(LibraryKind.movies)
      ..stage([
        GroupRow('g', 'Synthetic'),
        ListingRow('100000', 'Movie 100000$suffix', groups: ['g']),
      ])
      ..commit(success: success);
  }

  setUp(() {
    final root = Directory.systemTemp.createTempSync('scale_race_');
    addTearDown(() => root.deleteSync(recursive: true));
    final path = '${root.path}/library.sqlite';
    attempts = [];
    db = openLocalDatabase(path, onSearchTiming: attempts.add);
    addTearDown(db.close);
    // Commit independently, like the background writer before its owner
    // receives the acknowledgement. No scheduler delay or notification.
    writer = openLocalDatabase(path);
    addTearDown(writer.close);
    publishMovies('', scaleSeedTime);
    search = StoredSearch(db);
    addTearDown(() => search.retire());
  });

  final failed = throwsA(ScaleCheck.searchPage);
  for (final reader in ['one-shot', 'comparison', 'Windows']) {
    test('$reader rejects a page superseded after delivery', () async {
      if (reader == 'Windows') search = windowsSearch(db);
      Future<void> run() async {
        final check = ScalePageCheck(db, 1, refresh: true);
        final page = await search.read(movie).first;
        expect(page.hits.single.title, 'Movie 100000');
        expect(search.allows(page.hits.single), isTrue);
        publishMovies(' new', scaleNow);
        expect(search.allows(page.hits.single), isFalse);
        expect(check.validate(page, search, postRefresh: false), isFalse);
        final retry = ScalePageCheck(db, 1, refresh: true);
        // A stale result from a read launched AFTER commit is a hard failure.
        expect(() => retry.validate(page, search, postRefresh: false), failed);
        final replacement = await search.read(movie).first;
        expect(replacement.hits.single.title, 'Movie 100000 new');
        expect(retry.validate(replacement, search, postRefresh: false), isTrue);
        expect(attempts, hasLength(2));
      }

      if (reader == 'comparison') {
        expect((await compareCachedSearch(db, run)).attempts, 2);
      } else {
        await run();
      }
    });
  }

  test(
    'only the relevant committed replacement can explain a denial',
    () async {
      final check = ScalePageCheck(db, 1, refresh: true);
      final baseline = ScalePageCheck(db, 1, refresh: false);
      final page = await search.read(movie).first;
      void fails() => expect(
        () => check.validate(page, search, postRefresh: false),
        failed,
      );
      writer.beginSection(LibraryKind.series)
        ..stage([ListingRow('1', 'Series')])
        ..commit(success: scaleNow);
      publishMovies(' new', scaleSeedTime);
      fails();
      publishMovies(' unexpected', scaleNow);
      fails();
      publishMovies(' new', scaleNow);
      db.setProtected(LibraryKey(LibraryKind.movies, 'g'), enabled: true);
      fails();
      db.unlockGroup(LibraryKey(LibraryKind.movies, 'g'));
      expect(() => baseline.validate(page, search, postRefresh: false), failed);
      expect(() => check.validate(page, search, postRefresh: true), failed);
      for (final malformed in [
        SearchPage(false, hits: page.hits),
        SearchPage(true),
      ]) {
        expect(
          () => check.validate(malformed, search, postRefresh: false),
          failed,
        );
      }
    },
  );

  test('programmes depend on channel and guide publications independently', () async {
    void channels(bool refresh) {
      writer.beginSection(LibraryKind.live)
        ..stage([
          ListingRow(
            '1',
            'Channel 000001${refresh ? ' new' : ''}',
            guideId: 's1',
          ),
        ])
        ..commit(success: refresh ? scaleNow : scaleSeedTime);
    }

    void guide(bool refresh) {
      writer.beginGuide(GuideSource.provider)
        ..stage([
          GuideStation('s1'),
          for (var i = 1; i <= 13; i++)
            GuideInterval(
              's1',
              scaleNow.add(Duration(hours: i)),
              scaleNow.add(Duration(hours: i + 1)),
              'Programme ${i.toString().padLeft(6, '0')}${refresh ? ' new' : ''}',
            ),
        ])
        ..commit(refresh ? scaleNow : scaleSeedTime);
    }

    channels(false);
    guide(false);
    final next = SearchQuery('programme', offset: SearchQuery.limit);
    for (final publish in [channels, guide]) {
      final check = ScalePageCheck(db, 2, refresh: true);
      final page = await search.read(next).first;
      publish(true);
      expect(check.validate(page, search, postRefresh: false), isFalse);
      for (final malformed in [
        SearchPage(true, hits: page.hits),
        SearchPage(true, hits: page.hits.reversed, continued: page.continued),
      ]) {
        expect(
          () => check.validate(malformed, search, postRefresh: false),
          failed,
        );
      }
    }
    final page = await search.read(next).first;
    expect(
      ScalePageCheck(
        db,
        2,
        refresh: false,
      ).validate(page, search, postRefresh: true),
      isTrue,
    );
  });
}
