import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:library_domain/home.dart';
import 'package:library_presentation/library_presentation.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final _now = DateTime.utc(2027, 2, 5, 18);
const _show = 'Coast road';
final _last = ProgressKey.episode('1', '810');
final _earlier = ProgressKey.episode('1', '102');
final _watched = ProgressKey.episode('1', '101');
final _new = ProgressKey.episode('1', '103');

List<EpisodeRow> _episodes({String earlier = 'Harbour', bool long = false}) => [
  EpisodeRow('101', 'Landfall', season: 1, number: 1, format: 'mp4'),
  EpisodeRow('102', earlier, season: 1, number: 2, format: 'mkv'),
  EpisodeRow('103', 'New faces', season: 1, number: 3, format: 'mp4'),
  for (var i = 2; i < 8; i++)
    EpisodeRow('${i}01', 'Homecoming', season: i, number: 1, format: 'mp4'),
  for (var i = 1; i < 10; i++)
    EpisodeRow('80$i', 'Voyage $i', season: 8, number: i, format: 'mp4'),
  EpisodeRow(
    '810',
    'Safe haven',
    season: 8,
    number: 10,
    format: 'mp4',
    summary: 'The crew shelters from a storm. ' * (long ? 30 : 1),
  ),
];

void _seed(LocalDatabase db, {bool long = false}) {
  db.beginGuide(GuideSource.provider)
    ..stage([
      GuideStation('a'),
      GuideInterval('a', _now, _now.add(const Duration(hours: 1)), 'News'),
    ])
    ..commit(_now);
  db.beginSection(LibraryKind.live).commit(success: _now);
  db.beginSection(LibraryKind.movies)
    ..stage([
      for (var i = 1; i <= 4; i++) ListingRow('$i', 'Film $i', format: 'mp4'),
    ])
    ..commit(success: _now);
  db.beginSection(LibraryKind.series)
    ..stage([
      GroupRow('g', 'Drama'),
      ListingRow(
        '1',
        _show,
        groups: ['g'],
        summary: 'A voyage around the coast.',
      ),
    ])
    ..commit(success: _now);
  db.cacheEpisodes('1', _show, _episodes(long: long));
  void resume(ProgressKey key, int seconds, int age) {
    db.progress
        .begin(key)
        .save(
          WatchProgress.resume(
            Duration(seconds: seconds),
            _now.subtract(Duration(minutes: age)),
          ),
        );
  }

  for (var i = 1; i <= 4; i++) {
    resume(ProgressKey.movie('$i'), i * 30, i);
  }
  resume(_last, 315, 5);
  resume(_earlier, 47, 6);
  db.progress.markWatched(_watched, _now);
}

void _focused(String text) {
  final focus = FocusManager.instance.primaryFocus!.context!;
  expect(
    find
        .descendant(of: find.byWidget(focus.widget), matching: find.text(text))
        .hitTestable(),
    findsOneWidget,
  );
}

Future<void> _capture(WidgetTester tester, String name) async {
  final folder = Platform.environment['GUIDECAST_EVIDENCE'];
  if (folder == null) return;
  final pending = captureImage(tester.element(find.byType(GcApp)));
  await tester.runAsync(() async {
    final image = await pending;
    final data = await image.toByteData();
    image.dispose();
    await File('$folder/$name.rgba').writeAsBytes(data!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Future<ByteData> font(String name) => File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
    ).readAsBytes().then(ByteData.sublistView);
    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  late String path;
  late DateTime now;
  late LocalDatabase db;
  late ScriptedPlayer player;
  late FakeNetworkTransport network;
  setUp(() {
    now = _now;
    final dir = Directory.systemTemp.createTempSync('continue_series_');
    addTearDown(() => dir.deleteSync(recursive: true));
    path = '${dir.path}/library.sqlite';
    db = openLocalDatabase(path);
    network = FakeNetworkTransport((_, _) => throw NetworkFailure.offline);
  });

  // A series keeps one card no matter how many episodes have checkpoints.
  Finder cardFor(WidgetTester tester, ProgressKey key) {
    final rows = db.unfinishedTitles(ChannelPage.maximum);
    final index = rows.indexWhere(
      (row) => row.listing == key.listing && row.episodeId == key.episodeId,
    );
    expect(index, isNonNegative);
    final shelf = find.byKey(const ValueKey(HomeShelf.unfinished));
    final cards = find.descendant(
      of: shelf,
      matching: find.byType(GcPosterCard),
    );
    final labels = tester
        .widgetList<GcPosterCard>(cards)
        .map((card) => card.label)
        .toList();
    expect(labels, hasLength(5));
    final mounted = rows.take(labels.length);
    expect(labels, mounted.map((row) => row.title));
    expect(
      find.descendant(
        of: shelf,
        matching: find.widgetWithText(GcPosterCard, _show),
      ),
      findsOneWidget,
    );
    expect(labels[index], _show);
    return cards.at(index);
  }

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    final select = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
    final down = LogicalKeyboardKey.arrowDown;
    final up = LogicalKeyboardKey.arrowUp;

    Future<void> launch(WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      player = ScriptedPlayer();
      final account = VaultAccount.generate(), vault = FakeVaultStore();
      final handle = vault.open(account);
      await handle.replace(
        ProviderCredentials('https://fixture.invalid', 'test', 'synthetic'),
      );
      handle.close();
      await tester.pumpWidget(
        GcApp(
          key: ValueKey(db),
          tv: tv,
          home: SignedInLibrary(
            now: () => now,
            video: (_) => const GcStatus(message: 'Synthetic picture'),
            openSession: () => GuidecastSession(
              OriginPolicy(),
              account: account,
              databasePath: path,
              openDatabase: (_) => db,
              openVault: vault.open,
              createPlayer: (_) => player,
              connect: (policy) => ScopedNetworkClient(
                network,
                policy,
                NetworkLimits(maxRetries: 0),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      await tester.pumpAndSettle();
      expect(network.requests, 0);
    }

    Future<void> press(
      WidgetTester tester,
      LogicalKeyboardKey key, [
      int times = 1,
    ]) async {
      for (var i = 0; i < times; i++) {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }
    }

    Future<void> back(WidgetTester tester) async {
      if (tv) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      } else {
        await press(tester, LogicalKeyboardKey.escape);
      }
    }

    Future<void> browse(WidgetTester tester, {bool capture = false}) async {
      _focused('Last watched · Episode 10 · Safe haven');
      if (capture) await _capture(tester, '$platform-episodes');
      await press(tester, up);
      _focused('Episode 9 · Voyage 9');
      expect(find.textContaining('Last watched').hitTestable(), findsOneWidget);
      if (capture) await _capture(tester, '$platform-marker');
      await press(tester, LogicalKeyboardKey.arrowRight);
      _focused('Back to seasons');
      await press(tester, select);
      _focused('Season 8');
      if (capture) await _capture(tester, '$platform-seasons');
      await press(tester, up, 7);
      _focused('Season 1');
      await press(tester, select);
      _focused('Episode 1 · Landfall');
    }

    testWidgets(
      '$platform Continue Watching browses without editing, resumes and replays across seasons',
      (tester) async {
        _seed(db);
        await launch(tester);
        final card = cardFor(tester, _last);
        expect(find.text('Safe haven'), findsNothing);
        final opener = tester.widget<GcPosterCard>(card).focusNode!;
        opener.requestFocus();
        await tester.pumpAndSettle();
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        final position = tester.getCenter(card);
        final before = db.unfinishedTitles(6);
        final saved = db.progress.read(_last)!.updated;
        if (tv) {
          await press(tester, select);
        } else {
          await tester.tap(card);
          await tester.pumpAndSettle();
        }
        expect(find.text('Season 8'), findsOneWidget);
        _focused('Last watched · Episode 10 · Safe haven');
        expect(find.byType(ViewingActions), findsNothing);
        expect(player.commands, isEmpty);
        await press(tester, select);
        _focused('Resume from 05:15');
        expect(find.textContaining('The crew shelters'), findsOneWidget);
        await _capture(tester, '$platform-resume');
        final stale = tester
            .widget<ViewingActions>(find.byType(ViewingActions))
            .play;
        await back(tester);
        await browse(tester, capture: true);
        await press(tester, down, 2);
        await press(tester, select);
        _focused('Play episode');
        expect(find.text('Mark watched'), findsOneWidget);
        expect(find.text('Start over'), findsNothing);
        stale(false);
        await tester.pumpAndSettle();
        await back(tester);
        await back(tester);
        await back(tester);
        expect(opener.hasPrimaryFocus, isTrue);
        expect(tester.getCenter(card), position);
        expect(db.unfinishedTitles(6), before);
        expect(db.progress.read(_last)!.updated, saved);
        expect(db.progress.read(_watched)!.watched, isTrue);
        expect(db.progress.read(_new), isNull);
        expect(player.commands, isEmpty);
        await _capture(tester, '$platform-back');

        await press(tester, select);
        await browse(tester);
        await press(tester, select);
        _focused('Play episode');
        expect(find.text('Mark unwatched'), findsOneWidget);
        await _capture(tester, '$platform-replay');
        await press(tester, select);
        expect(player.commands, ['open']);
        expect(player.seeks, isEmpty);
        player.advance(const Duration(seconds: 20));
        await tester.pumpAndSettle();
        await back(tester);
        if (player.commands.last != 'stop') await back(tester);
        _focused('Last watched · Episode 1 · Landfall');
        expect(
          db.progress.read(_watched)!.position,
          const Duration(seconds: 20),
        );

        await press(tester, down);
        await press(tester, select);
        _focused('Resume from 00:47');
        await _capture(tester, '$platform-switch');
        now = now.add(const Duration(minutes: 1));
        await press(tester, select);
        expect(player.seeks, [const Duration(seconds: 47)]);
        player.advance(const Duration(seconds: 74));
        await tester.pumpAndSettle();
        await back(tester);
        if (player.commands.last != 'stop') await back(tester);
        _focused('Last watched · Episode 2 · Harbour');
        expect(player.commands, ['open', 'stop', 'open', 'stop']);
        await close(tester);

        db = openLocalDatabase(path);
        await launch(tester);
        expect(db.unfinishedTitles(1).single.episodeId, _earlier.episodeId);
        expect(db.progress.read(_last)!.updated, saved);
        expect(db.progress.read(_last)!.position, const Duration(seconds: 315));
        expect(
          db.progress.read(_earlier)!.position,
          const Duration(seconds: 74),
        );
        final savedRows = db.unfinishedTitles(ChannelPage.maximum);
        expect(savedRows, hasLength(5));
        expect(
          savedRows
              .where((row) => row.listing == _earlier.listing)
              .map((row) => row.episodeId),
          [_earlier.episodeId],
        );
        final resumed = cardFor(tester, _earlier);
        await tester.tap(resumed);
        await tester.pumpAndSettle();
        _focused('Last watched · Episode 2 · Harbour');
        expect(find.text('Season 1'), findsOneWidget);
        await _capture(tester, '$platform-relaunch');
        await press(tester, select);
        _focused('Resume from 01:14');
        await back(tester);
        await back(tester);
        expect(
          tester.widget<GcPosterCard>(resumed).focusNode!.hasPrimaryFocus,
          isTrue,
        );
        expect(player.commands, isEmpty);

        // Return to the original episode from the most recent season.
        await press(tester, select);
        _focused('Last watched · Episode 2 · Harbour');
        await press(tester, LogicalKeyboardKey.arrowRight);
        _focused('Back to seasons');
        await press(tester, select);
        _focused('Season 1');
        await press(tester, down, 7);
        _focused('Season 8');
        await press(tester, select);
        await press(tester, down, 9);
        _focused('Episode 10 · Safe haven');
        await press(tester, select);
        _focused('Resume from 05:15');
        expect(player.commands, isEmpty);
        await _capture(tester, '$platform-original');
        await press(tester, select);
        expect(player.commands, ['open']);
        expect(player.seeks, [const Duration(seconds: 315)]);
        now = now.add(const Duration(minutes: 1));
        player.advance(
          const Duration(seconds: 390),
          duration: const Duration(seconds: 400),
        );
        await tester.pumpAndSettle();
        await back(tester);
        if (player.commands.last != 'stop') await back(tester);
        _focused('Last watched · Episode 10 · Safe haven');
        expect(db.progress.read(_last)!.watched, isTrue);
        await close(tester);

        db = openLocalDatabase(path);
        await launch(tester);
        final completed = cardFor(tester, _last);
        expect(db.unfinishedTitles(1).single.position, isNull);
        await tester.tap(completed);
        await tester.pumpAndSettle();
        _focused('Last watched · Episode 10 · Safe haven');
        await _capture(tester, '$platform-completed');
        await press(tester, select);
        _focused('Play episode');
        expect(find.textContaining('Resume from'), findsNothing);
        expect(player.commands, isEmpty);
        expect(
          db.progress.read(_earlier)!.position,
          const Duration(seconds: 74),
        );
        await close(tester);
      },
    );

    testWidgets(
      '$platform a manual completion retains the last playback across restart',
      (tester) async {
        _seed(db);
        // Play another episode after the movies without changing the older
        // episode's saved position. The manual edit happens later again.
        final played = now.add(const Duration(minutes: 1));
        db.progress
            .begin(_earlier)
            .save(WatchProgress.resume(const Duration(seconds: 71), played));
        now = played.add(const Duration(minutes: 1));
        await launch(tester);
        await tester.tap(cardFor(tester, _earlier));
        await tester.pumpAndSettle();
        _focused('Last watched · Episode 2 · Harbour');
        await press(tester, select);
        _focused('Resume from 01:11');
        await tester.tap(find.text('Mark watched'));
        await tester.pumpAndSettle();
        expect(find.text('Mark unwatched'), findsOneWidget);
        await back(tester);
        _focused('Last watched · Episode 2 · Harbour');
        await back(tester);
        expect(player.commands, isEmpty);
        await close(tester);

        db = openLocalDatabase(path);
        await launch(tester);
        final first = db.unfinishedTitles(1).single;
        expect(first.episodeId, _earlier.episodeId);
        expect(first.position, isNull);
        expect(db.progress.read(_earlier)!.updated, played);
        expect(db.progress.read(_last)!.position, const Duration(seconds: 315));
        await tester.tap(cardFor(tester, _earlier));
        await tester.pumpAndSettle();
        _focused('Last watched · Episode 2 · Harbour');
        await _capture(tester, '$platform-manual');
        await press(tester, select);
        _focused('Play episode');
        expect(find.textContaining('Resume from'), findsNothing);
        expect(player.commands, isEmpty);
        await close(tester);
      },
    );

    testWidgets(
      '$platform a replaced episode or a relock rejects stale actions',
      (tester) async {
        _seed(db, long: true);
        await launch(tester);
        Future<void> chooseEarlier() async {
          await tester.tap(cardFor(tester, _last));
          await tester.pumpAndSettle();
          await browse(tester);
          await press(tester, down);
          await press(tester, select);
          _focused('Resume from 00:47');
        }

        void Function() action(String title) => tester
            .widget<GcButton>(find.widgetWithText(GcButton, title))
            .onPressed!;

        await chooseEarlier();
        final stale = action('Resume from 00:47'),
            mark = action('Mark watched');
        db.cacheEpisodes('1', _show, _episodes(earlier: 'Replacement'));
        stale();
        mark();
        await tester.pumpAndSettle();
        expect(
          find.text('This episode is no longer available.'),
          findsOneWidget,
        );
        expect(find.text('Episode 2 · Harbour'), findsNothing);
        expect(
          db.progress.read(_earlier)!.position,
          const Duration(seconds: 47),
        );
        await back(tester);

        db.cacheEpisodes('1', _show, _episodes());
        await tester.pumpAndSettle();
        await tester.tap(cardFor(tester, _last));
        await tester.pumpAndSettle();
        _focused('Last watched · Episode 10 · Safe haven');
        db.cacheEpisodes('1', _show, []);
        await tester.pumpAndSettle();
        expect(find.textContaining('Episode 10 · Safe haven'), findsNothing);
        expect(
          find.text('This episode is no longer available.'),
          findsOneWidget,
        );
        await back(tester);
        db.cacheEpisodes('1', _show, _episodes());
        await tester.pumpAndSettle();
        await chooseEarlier();
        final restart = action('Start over');
        final group = LibraryKey(LibraryKind.series, 'g');
        db.setProtected(group, enabled: true);
        restart();
        await tester.pumpAndSettle();
        expect(find.textContaining(_show, skipOffstage: false), findsNothing);
        expect(
          find.bySemanticsLabel(RegExp('Harbour|Safe haven')),
          findsNothing,
        );
        db.unlockGroup(group);
        await tester.pumpAndSettle();
        expect(find.text('Episode 2 · Harbour'), findsNothing);
        expect(
          db.progress.read(_earlier)!.position,
          const Duration(seconds: 47),
        );
        expect(player.commands, isEmpty);
        await close(tester);
      },
    );
  }
}
