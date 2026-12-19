import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_application/library_application.dart';
import 'package:library_data/library_data.dart';
import 'package:library_domain/library_domain.dart';
import 'package:library_presentation/library_presentation.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

DateTime _now() => DateTime.utc(2027);
const ViewingId _movie = (listing: '1', episode: null);

void _seed(LocalDatabase db) {
  for (final kind in [LibraryKind.movies, LibraryKind.series]) {
    db.beginSection(kind)
      ..stage([
        GroupRow('g', 'Group'),
        ListingRow('1', 'Same', groups: ['g']),
        ListingRow('2', 'Same'),
      ])
      ..commit();
  }
  db.cacheEpisodes('1', 'Same', [EpisodeRow('3', 'Same', format: 'mkv')]);
}

void main() {
  testWidgets(
    'periodic save, completion threshold, stale callbacks and manual correction',
    (tester) async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      _seed(db);
      final library = ManageHistory(StoredHistory(db), _now);
      final writer = library.begin(_movie, restart: false);
      const total = Duration(seconds: 100);
      writer.observe(const Duration(seconds: 14), total);
      await tester.pump(const Duration(seconds: 14));
      expect(library.read(_movie).position, isNull);
      writer.observe(const Duration(seconds: 15), total);
      await tester.pump(const Duration(seconds: 1));
      expect(library.read(_movie).position, const Duration(seconds: 15));
      const choices = (audio: '2', subtitle: 'off');
      writer.rememberTracks(choices);
      expect(db.progress.read(ProgressKey.movie('1'))!.tracks, choices);
      final newer = library.begin(_movie, restart: true);
      writer.finish(true);
      expect(library.read(_movie), (position: null, watched: false));
      newer.observe(const Duration(seconds: 94), total);
      newer.flush();
      expect(library.read(_movie).watched, isFalse);
      newer.observe(const Duration(seconds: 95), total);
      expect(library.read(_movie), (position: null, watched: true));
      library.mark(_movie, watched: false);
      newer.finish(true);
      expect(library.read(_movie), (position: null, watched: false));
      expect(
        ManageHistory.time(const Duration(hours: 2, minutes: 1, seconds: 3)),
        '2:01:03',
      );
    },
  );

  test('only saved playback can move Last watched', () {
    final db = MemoryDatabase();
    addTearDown(db.close);
    _seed(db);
    final library = ManageHistory(StoredHistory(db), _now);
    const id = (listing: '1', episode: '3');
    ViewingSession begin() => library.begin(id, restart: false);
    final unopened = begin()..finish(false);
    expect(unopened.playbackRecorded, isFalse);
    final zero = begin()
      ..observe(Duration.zero, null)
      ..finish(false);
    expect(zero.playbackRecorded, isFalse);
    final stale = begin()..observe(const Duration(seconds: 10), null);
    final current = begin();
    stale.finish(false);
    expect(stale.playbackRecorded, isFalse);
    current.finish(true);
    expect(current.playbackRecorded, isTrue);
  });

  for (final episode in [false, true]) {
    test(
      'reopen ${episode ? 'episode' : 'movie'} from SQLite, pause, seek, retry and natural end',
      () async {
        final dir = Directory.systemTemp.createTempSync('progress_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = '${dir.path}/library.db';
        final driver = ScriptedPlayer();
        addTearDown(driver.dispose);
        final vault = FakeVaultStore().open(VaultAccount.generate());
        addTearDown(vault.close);
        await vault.replace(
          ProviderCredentials(
            'https://example.invalid',
            'synthetic',
            'fixture',
          ),
        );
        final item = OnDemandTarget(
          '1',
          'Same',
          format: episode ? 'mkv' : 'mp4',
          episode: episode
              ? (id: '3', title: 'Same', number: null, season: null)
              : null,
        );
        final ViewingId id = (listing: '1', episode: item.episode?.id);
        late LocalDatabase db;
        late ManageHistory history;
        late XtreamOnDemandSession session;
        void launch() {
          db = openLocalDatabase(path);
          history = ManageHistory(StoredHistory(db), _now);
          session = XtreamOnDemandSession(
            driver,
            db,
            vault,
            OriginPolicy(),
            beginHistory: (target) {
              final writer = history.begin(id, restart: target.restart);
              return (
                resume: writer.resume,
                tracks: writer.tracks,
                rememberTracks: writer.rememberTracks,
                observe: writer.observe,
                flush: writer.flush,
                finish: writer.finish,
              );
            },
          );
          addTearDown(db.close);
          addTearDown(session.stop);
        }

        Future<void> play(OnDemandTarget target) async {
          final event = await session
              .play(target, () => true)
              .firstWhere((event) => event.phase != OnDemandPhase.loading);
          expect(event.phase, OnDemandPhase.playing);
        }

        launch();
        _seed(db);
        await play(item);
        driver.advance(const Duration(seconds: 23));
        session.pause(true);
        await Future<void>.delayed(Duration.zero);
        expect(history.read(id).position, const Duration(seconds: 23));
        session.pause(false);
        session.seek(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(history.read(id).position, isNull);
        session.seek(const Duration(seconds: 33));
        await Future<void>.delayed(Duration.zero);
        expect(history.read(id).position, const Duration(seconds: 33));
        driver.advance(const Duration(seconds: 37));
        await Future<void>.delayed(Duration.zero);
        session.stop();
        db.close();
        launch();
        await play(item);
        expect(driver.seeks.last, const Duration(seconds: 37));
        expect(history.read((listing: '2', episode: null)).position, isNull);
        driver.advance(const Duration(seconds: 45));
        driver.interrupt(PlayerFailure.decode);
        await Future<void>.delayed(Duration.zero);
        await play(item);
        expect(driver.seeks.last, const Duration(seconds: 45));
        driver.finish();
        await Future<void>.delayed(Duration.zero);
        expect(history.read(id), (position: null, watched: true));
        await play(item.fromStart());
        expect(history.read(id), (position: null, watched: false));
        driver.advance(const Duration(seconds: 8));
        await Future<void>.delayed(Duration.zero);
        final group = LibraryKey(
          episode ? LibraryKind.series : LibraryKind.movies,
          'g',
        );
        db.setProtected(group, enabled: true);
        await Future<void>.delayed(Duration.zero);
        db.unlockGroup(group);
        expect(history.read(id), (position: null, watched: false));
      },
    );
  }

  testWidgets('TV can reach the last action after a long synopsis', (
    tester,
  ) async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    _seed(db);
    final history = ManageHistory(StoredHistory(db), _now);
    final writer = history.begin(_movie, restart: false);
    writer.observe(const Duration(seconds: 70), null);
    writer.finish(false);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const GcApp(tv: true, home: GcStatus(message: 'Library')),
    );
    final context = tester.element(find.byType(GcStatus));
    final route = GcDetails.open(
      context,
      GcPanel(
        title: 'A long title ' * 8,
        child: GcForm(
          children: [
            GcStatus(message: 'A long synopsis. ' * 90),
            ViewingActions(
              history: history,
              id: _movie,
              focus: null,
              allowed: () => true,
              play: (_) => fail('Unexpected playback'),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(find.text('Mark watched').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(history.read(_movie).watched, isTrue);
    expect(find.text('Start over'), findsNothing);
    expect(find.text('Mark unwatched').hitTestable(), findsOneWidget);
    // With Start over gone, remote focus must stay on the same action.
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(history.read(_movie).watched, isFalse);
    expect(find.text('Mark watched').hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await route;
  });
}
