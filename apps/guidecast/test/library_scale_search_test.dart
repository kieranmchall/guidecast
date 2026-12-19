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
        ListingRow('1', 'Movie 000001$suffix', groups: ['g']),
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

  final denied = throwsA(ScaleCheck.searchAccessDenied);
  final badPage = throwsA(ScaleCheck.searchMalformed);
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
        expect(() => retry.validate(page, search, postRefresh: false), denied);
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
      final other = await search.read(SearchQuery('movie 000001')).first;
      expect(search.allows(other.hits.single), isTrue);
      final page = await search.read(movie).first;
      void fails(ScaleCheck cause) => expect(
        () => check.validate(page, search, postRefresh: false),
        throwsA(cause),
      );
      writer.beginSection(LibraryKind.series)
        ..stage([ListingRow('1', 'Series')])
        ..commit(success: scaleNow);
      publishMovies(' new', scaleSeedTime);
      fails(ScaleCheck.searchAccessDenied);
      publishMovies(' unexpected', scaleNow);
      fails(ScaleCheck.searchReplacementRejected);
      publishMovies(' new', scaleNow);
      db.setProtected(LibraryKey(LibraryKind.movies, 'g'), enabled: true);
      fails(ScaleCheck.searchReplacementRejected);
      db.unlockGroup(LibraryKey(LibraryKind.movies, 'g'));
      expect(() => baseline.validate(page, search, postRefresh: false), denied);
      expect(
        () => check.validate(page, search, postRefresh: true),
        throwsA(ScaleCheck.searchPostRefreshTitle),
      );
      for (final malformed in [
        other,
        SearchPage(true, hits: page.hits, continued: [SearchKind.movie]),
        SearchPage(false, hits: page.hits),
        SearchPage(true),
      ]) {
        expect(
          () => check.validate(malformed, search, postRefresh: false),
          badPage,
        );
      }
    },
  );

  test('programmes depend on channel and guide publications independently', () async {
    void channels(bool refresh) {
      writer.beginSection(LibraryKind.live)
        ..stage([
          ListingRow('20000', 'Channel 020000${refresh ? ' new' : ''}'),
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
          for (var i = 1; i <= scaleSlots; i++)
            GuideInterval(
              's1',
              scaleGuideStart.add(Duration(minutes: (i - 1) * 30)),
              scaleGuideStart.add(Duration(minutes: i * 30)),
              'Programme ${i.toString().padLeft(6, '0')}${refresh ? ' new' : ''}',
            ),
        ])
        ..commit(refresh ? scaleNow : scaleSeedTime);
    }

    channels(false);
    guide(false);
    for (final (index, query) in [
      (0, 'programme 000050'),
      (3, 'absent'),
      (4, 'channel 020000'),
    ]) {
      final check = ScalePageCheck(db, index, refresh: true);
      final page = await search.read(SearchQuery(query)).first;
      expect(check.validate(page, search, postRefresh: false), isTrue);
    }
    final next = SearchQuery('programme', offset: SearchQuery.limit);
    for (final publish in [channels, guide]) {
      final check = ScalePageCheck(db, 2, refresh: true);
      final page = await search.read(next).first;
      publish(true);
      expect(check.validate(page, search, postRefresh: false), isFalse);
      for (final malformed in [
        SearchPage(true, hits: page.hits),
        SearchPage(true, hits: page.hits, continued: [SearchKind.movie]),
        SearchPage(true, hits: page.hits.reversed, continued: page.continued),
        SearchPage(
          true,
          hits: [
            page.hits.first,
            page.hits[2],
            page.hits[1],
            ...page.hits.skip(3),
          ],
          continued: page.continued,
        ),
        SearchPage(
          true,
          hits: [page.hits.first, page.hits[2], ...page.hits.skip(2)],
          continued: page.continued,
        ),
      ]) {
        expect(
          () => check.validate(malformed, search, postRefresh: false),
          badPage,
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
