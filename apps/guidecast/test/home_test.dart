import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/home.dart';
import 'package:guidecast/library.dart';
import 'package:library_domain/home.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final _now = DateTime.utc(2027, 2, 5, 18);
final _movie = ProgressKey.movie('1');
final _pilot = ProgressKey.episode('1', '3');

void _publish(LocalDatabase db) {
  db.beginSection(LibraryKind.movies)
    ..stage([
      GroupRow('g', 'Group'),
      GroupRow('second', 'Shared'),
      ListingRow(
        '1',
        'The crossing',
        groups: ['g', 'second'],
        format: 'mp4',
        summary: 'A long voyage.',
        added: '2027-01-01',
      ),
      ListingRow('2', 'Round trip', format: 'mkv', added: '2027-01-10'),
    ])
    ..commit(success: _now);
  db.beginSection(LibraryKind.series)
    ..stage([ListingRow('1', 'Lighthouse', summary: 'Life on the coast.')])
    ..commit(success: _now);
  db.beginSection(LibraryKind.live)
    ..stage([
      GroupRow('g', 'Group'),
      ListingRow('1', 'Coast TV', groups: ['g'], guideId: 'a'),
    ])
    ..commit(success: _now);
  db.cacheEpisodes('1', 'Lighthouse', [
    EpisodeRow('2', 'Arrival', format: 'mkv', season: 1, number: 1),
    EpisodeRow('3', 'The beacon', format: 'mp4', season: 2, number: 1),
  ]);
  for (final kind in LibraryKind.values) {
    db.save(LibraryKey(kind, '1'), enabled: true);
  }
  db.changeGroup(LibraryKey(LibraryKind.live, 'g'), GroupChange.hide);
  db.progress
      .begin(_movie)
      .save(
        WatchProgress.resume(
          const Duration(seconds: 46),
          _now.subtract(const Duration(minutes: 2)),
        ),
      );
  db.progress
      .begin(_pilot)
      .save(
        WatchProgress.resume(
          const Duration(minutes: 3),
          _now.subtract(const Duration(minutes: 1)),
        ),
      );
}

Future<ScriptedPlayer> _mount(
  WidgetTester tester,
  bool tv,
  LocalDatabase db,
  FakeNetworkTransport network,
) async {
  db.beginGuide(GuideSource.provider)
    ..stage([
      GuideStation('a'),
      GuideInterval(
        'a',
        _now,
        _now.add(const Duration(hours: 1)),
        'Coastal news',
      ),
    ])
    ..commit(_now);
  final vault = FakeVaultStore(), account = VaultAccount.generate();
  final handle = vault.open(account);
  await handle.replace(
    ProviderCredentials('https://fixture.invalid', 'test', 'synthetic'),
  );
  handle.close();
  final player = ScriptedPlayer();
  await tester.pumpWidget(
    GcApp(
      tv: tv,
      home: SignedInLibrary(
        now: () => _now,
        video: (_) => const GcStatus(message: 'Synthetic picture'),
        openSession: () => GuidecastSession(
          OriginPolicy(),
          account: account,
          databasePath: 'unused',
          openDatabase: (_) => db,
          createPlayer: (_) => player,
          openVault: vault.open,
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

  return player;
}

// Two controlled synthetic images, red for movies and blue for series.
final _red = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAADAAAAAYCAYAAAC8/X7cAAAAQUlEQVR4nO3PIQEAIADAMGoQgv6hCAEhEBdM3H9jrzkeO2Wv8wAAAAAA7QBAPQBQDwDUAwD1AEA9AFAPANQD3wMuBvdZCHoAwlIAAAAASUVORK5CYII=',
);
final _blue = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAABgAAAAwCAYAAAALiLqjAAAAOklEQVR4nO3NMREAMAgAMbxUSf1LQUQrgYGF4zL8+olzM4pep2oOAAAAgDFAawAAAAAAAAAAAADWAB8mXuAIS3ZmPgAAAABJRU5ErkJggg==',
);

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

  test(
    'offline Home reopens all families and rechecks current stream support',
    () {
      final dir = Directory.systemTemp.createTempSync('home_reopen_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/library.sqlite';
      final initial = openLocalDatabase(path);
      _publish(initial);
      initial.close();
      final db = openLocalDatabase(path);
      addTearDown(db.close);
      final feed = homeFeed(db, (_) => true);
      final snapshot = feed.read();
      expect(snapshot.failures, isEmpty);
      expect(snapshot.shelves.keys, HomeShelf.values);
      expect(snapshot.shelves[HomeShelf.unfinished]!.map((c) => c.episode), [
        '3',
        null,
      ]);
      expect(snapshot.shelves[HomeShelf.newMovies]!.map((c) => c.title), [
        'Round trip',
        'The crossing',
      ]);
      db.cacheEpisodes('1', 'Lighthouse', [
        EpisodeRow('3', 'The beacon', format: 'avi'),
      ]);
      expect(feed.read().shelves[HomeShelf.unfinished]!.single.item.id, '1');
      db.beginSection(LibraryKind.movies)
        ..stage([ListingRow('1', 'The crossing')])
        ..commit(success: _now);
      expect(feed.read().shelves.containsKey(HomeShelf.unfinished), isFalse);
      expect(
        feed.read().shelves[HomeShelf.movies]!.single.title,
        'The crossing',
      );
      // Newer checkpoints became unplayable on refresh. Filter them before
      // limiting the shelf so the next supported stream remains reachable.
      db.beginSection(LibraryKind.movies)
        ..stage([
          for (var i = 2; i <= 8; i++)
            ListingRow('$i', 'Film $i', format: i == 2 ? 'mkv' : 'avi'),
        ])
        ..commit(success: _now);
      for (var i = 2; i <= 8; i++) {
        db.progress
            .begin(ProgressKey.movie('$i'))
            .save(
              WatchProgress.resume(
                const Duration(minutes: 2),
                _now.add(Duration(minutes: i)),
              ),
            );
      }
      expect(feed.read().shelves[HomeShelf.unfinished]!.single.title, 'Film 2');
      db.reset();
      expect(feed.read().shelves, isEmpty);
    },
  );

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform fresh Home uses the library posters and restores focus',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final dir = Directory.systemTemp.createTempSync('recent_test_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final db = tv
            ? MemoryDatabase()
            : openLocalDatabase('${dir.path}/library.sqlite');
        db.beginSection(LibraryKind.live).commit(success: _now);
        void publish({bool replaced = false}) {
          db.beginSection(LibraryKind.movies)
            ..stage([
              GroupRow('g', 'Films'),
              ListingRow(
                '1',
                'Saffron',
                groups: ['g'],
                year: '2026',
                artwork: '/film.png',
                added: '2026-10-01',
              ),
              ListingRow('2', 'Nightfall', added: '2026-09-01'),
              ListingRow(
                '3',
                'Signals',
                artwork: '/broken.png',
                added: '2026-08-01',
              ),
              ListingRow(
                '4',
                'Days',
                artwork: replaced ? '/show.png' : '/late.png',
                added: replaced ? '2026-11-01' : '2026-07-01',
              ),
            ])
            ..commit(success: _now);
        }

        publish();
        db.beginSection(LibraryKind.series)
          ..stage([
            ListingRow(
              '1',
              'Pacific',
              year: '2025',
              artwork: '/show.png',
              summary: 'Deep water.',
            ),
          ])
          ..commit(success: _now);
        final delayed = Completer<NetworkResponse>();
        NetworkResponse reply(List<int> bytes) =>
            NetworkResponse(200, NetworkHeaders({}), Stream.value(bytes));
        final requests = <String>[];
        final network = FakeNetworkTransport((request, _) async {
          requests.add(request.uri.path);
          return switch (request.uri.path) {
            '/film.png' => reply(_red),
            '/show.png' => reply(_blue),
            '/late.png' => delayed.future,
            _ => throw NetworkFailure.offline,
          };
        });
        final player = await _mount(tester, tv, db, network);
        expect(requests.toSet(), {
          '/film.png',
          '/show.png',
          '/broken.png',
          '/late.png',
        });
        Finder card(String title) => find.widgetWithText(GcPosterCard, title);
        GcPosterCard poster(String title) =>
            tester.widget<GcPosterCard>(card(title));
        expect(
          tester
              .widgetList<GcPosterCard>(find.byType(GcPosterCard))
              .map((p) => p.label),
          ['Saffron', 'Nightfall', 'Signals', 'Days', 'Pacific'],
        );
        expect(poster('Saffron').poster.detail, '2026');
        expect(poster('Pacific').poster.detail, '2025');
        Future<void> pixels(String title, String colour, String name) async {
          final text = find.text(title);
          final target = find.ancestor(
            of: text,
            matching: find.byType(GcShelf),
          );
          await tester.ensureVisible(target.evaluate().isEmpty ? text : target);
          await tester.pumpAndSettle();
          // Sample inside the art above the title. Native image decoding may
          // finish after a frame has settled.
          final label = tester.getRect(text);
          final stride = tester.view.physicalSize.width.toInt();
          final at =
              ((label.top - 60).round() * stride + label.center.dx.round()) * 4;
          for (var i = 0; i < 20; i++) {
            final pending = captureImage(tester.element(find.byType(GcApp)));
            final pixels = (await tester.runAsync(() async {
              final image = await pending;
              final bytes = (await image.toByteData())!.buffer.asUint8List();
              image.dispose();
              return bytes;
            }))!;
            final contrast = pixels[at] - pixels[at + 2];
            final actual = contrast > 140
                ? 'red'
                : contrast < -140
                ? 'blue'
                : 'fallback';
            if (actual == colour || i == 19) {
              expect(actual, colour, reason: name);
              final folder = Platform.environment['GUIDECAST_EVIDENCE'];
              if (folder != null) {
                await tester.runAsync(
                  () async =>
                      File('$folder/$platform-recent-$name.rgba.gz')
                          .writeAsBytes(gzip.encode(pixels)),
                );
              }
              return;
            }
            await tester.pumpAndSettle();
          }
        }

        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        poster('Saffron').focusNode!.requestFocus();
        await tester.pumpAndSettle();
        await pixels('Saffron', 'red', 'movie');
        await pixels('Days', 'fallback', 'pending');
        await pixels('Signals', 'fallback', 'failed');
        await pixels('Nightfall', 'fallback', 'missing');
        await press(LogicalKeyboardKey.arrowRight);
        expect(poster('Nightfall').focusNode!.hasPrimaryFocus, isTrue);
        await press(LogicalKeyboardKey.arrowLeft);
        expect(poster('Saffron').focusNode!.hasPrimaryFocus, isTrue);
        await press(LogicalKeyboardKey.arrowDown);
        expect(poster('Pacific').focusNode!.hasPrimaryFocus, isTrue);
        await pixels('Pacific', 'blue', 'series');
        for (final title in ['Pacific', 'Saffron']) {
          if (title == 'Saffron') await press(LogicalKeyboardKey.arrowUp);
          expect(poster(title).focusNode!.hasPrimaryFocus, isTrue);
          await press(
            tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
          );
          expect(find.text('Add to favourites'), findsOneWidget);
          if (tv) {
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
          } else {
            await press(LogicalKeyboardKey.escape);
          }
          expect(poster(title).focusNode!.hasPrimaryFocus, isTrue);
        }
        expect(player.commands, isEmpty);
        publish(replaced: true);
        await tester.pumpAndSettle();
        delayed.complete(reply(_red));
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(card('Days')).dx,
          lessThan(tester.getTopLeft(card('Saffron')).dx),
        );
        await pixels('Days', 'blue', 'replaced');
        await pixels('Saffron', 'red', 'reordered');
        final group = LibraryKey(LibraryKind.movies, 'g');
        db.setProtected(group, enabled: true);
        await tester.pumpAndSettle();
        expect(find.text('Saffron', skipOffstage: false), findsNothing);
        expect(find.bySemanticsLabel(RegExp('Saffron')), findsNothing);
        db.unlockGroup(group);
        await tester.pumpAndSettle();
        await pixels('Saffron', 'red', 'unlocked');
        for (final (section, title, colour) in [
          ('Movies', 'Saffron', 'red'),
          ('Series', 'Pacific', 'blue'),
        ]) {
          final destination = find.byType(GcBrowseShell).evaluate().isEmpty
              ? find.widgetWithText(GcNavigationItem, section)
              : find.byTooltip(section);
          await tester.ensureVisible(destination);
          await tester.pumpAndSettle();
          await tester.tap(destination);
          await tester.pumpAndSettle();
          expect(find.widgetWithText(GcCollection, title), findsOneWidget);
          expect(find.byType(GcPosterCard), findsNothing);
          await pixels(title, colour, 'library-$section');
        }
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );
    testWidgets(
      '$platform signed-in Home is local until activation and restores the opener',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final db = MemoryDatabase();
        for (final kind in LibraryKind.values) {
          db.beginSection(kind).commit(success: _now);
        }
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        final player = await _mount(tester, tv, db, network);

        Future<void> capture(String stage) async {
          final folder = Platform.environment['GUIDECAST_EVIDENCE'];
          if (folder == null) return;
          final pending = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await pending;
            final data = await image.toByteData();
            image.dispose();
            await File('$folder/$platform-home-$stage.rgba.gz')
                .writeAsBytes(gzip.encode(data!.buffer.asUint8List()));
          });
        }

        Future<void> tap(Finder target) async {
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        Future<void> back() async {
          if (tv) {
            await tester.binding.handlePopRoute();
          } else {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          }
          await tester.pumpAndSettle();
        }

        Finder shelf(HomeShelf value) => find.byKey(ValueKey(value));
        Finder tile(HomeShelf value, String title) => find.descendant(
          of: shelf(value),
          matching: find.widgetWithText(GcTile, title),
        );
        Future<void> returnTo(Finder opener) async {
          await back();
          expect(switch (tester.widget(opener)) {
            GcTile(:final focusNode) ||
            GcPosterCard(:final focusNode) => focusNode!.hasPrimaryFocus,
            _ => false,
          }, isTrue);
        }

        expect(find.text('Explore'), findsOneWidget);
        for (final label in [
          'Home',
          'Live TV',
          'Movies',
          'Series',
          'Search',
          'Settings',
        ]) {
          expect(
            find.widgetWithText(GcNavigationItem, label).hitTestable(),
            findsOneWidget,
          );
        }
        await capture('empty');
        expect(player.commands, isEmpty);
        expect(network.requests, 0);
        _publish(db);
        await tester.pumpAndSettle();
        for (final value in HomeShelf.values) {
          expect(shelf(value), findsOneWidget);
        }
        await capture('populated');
        expect(player.commands, isEmpty);
        expect(network.requests, 0);
        final show = tile(HomeShelf.series, 'Lighthouse');
        await tap(show);
        expect(find.text('Life on the coast.'), findsOneWidget);
        expect(find.text('Season 2'), findsOneWidget);
        await returnTo(show);
        final recent = find.descendant(
          of: shelf(HomeShelf.newMovies),
          matching: find.widgetWithText(GcPosterCard, 'The crossing'),
        );
        await tap(recent);
        expect(find.text('A long voyage.'), findsOneWidget);
        await tap(find.text('Remove from favourites'));
        await returnTo(recent);
        expect(shelf(HomeShelf.movies), findsNothing);
        await tap(recent);
        await tap(find.text('Add to favourites'));
        await returnTo(recent);
        expect(shelf(HomeShelf.movies), findsOneWidget);
        final episode = tile(HomeShelf.unfinished, 'Lighthouse');
        await tap(episode);
        expect(find.text('Episode 1 · The beacon'), findsOneWidget);
        expect(find.text('Resume from 03:00'), findsOneWidget);
        await capture('episode');
        await returnTo(episode);
        final movie = tile(HomeShelf.unfinished, 'The crossing');
        await tap(movie);
        expect(find.text('Start over'), findsOneWidget);
        await returnTo(movie);
        expect(player.commands, isEmpty);
        expect(network.requests, 0);

        final channel = tile(HomeShelf.channels, 'Coast TV');
        await tap(channel);
        expect(find.byType(GcTimeline), findsOneWidget);
        expect(find.text('Synthetic picture'), findsOneWidget);
        expect(player.commands, ['open']);
        expect(find.byTooltip('Back to Home'), findsOneWidget);
        await capture('preview');
        await returnTo(channel);
        expect(player.commands, ['open', 'stop']);

        await tap(movie);
        await tap(find.widgetWithText(GcButton, 'Resume from 00:46'));
        expect(player.seeks.last, const Duration(seconds: 46));
        player.advance(const Duration(seconds: 68));
        await tester.pumpAndSettle();
        await back();
        if (player.commands.last != 'stop') await back();
        expect(player.commands, ['open', 'stop', 'open', 'stop']);
        expect(tester.widget<GcTile>(movie).focusNode!.hasPrimaryFocus, isTrue);
        expect(tester.widget<GcTile>(movie).detail, 'Resume from 01:08');
        await tap(movie);
        await tap(find.text('Mark watched'));
        await back();
        expect(movie, findsNothing);
        expect(
          tester.widget<GcTile>(episode).focusNode!.hasPrimaryFocus,
          isTrue,
        );
        // Re-enter with only keyboard or remote, start the exact cached
        // episode, then return to the same card with the new checkpoint.
        Future<void> activate() async {
          await tester.sendKeyEvent(
            tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
          );
          await tester.pumpAndSettle();
        }

        await activate();
        expect(find.text('Episode 1 · The beacon'), findsOneWidget);
        await activate();
        expect(player.seeks.last, const Duration(minutes: 3));
        player.advance(const Duration(minutes: 4));
        await tester.pumpAndSettle();
        await back();
        if (player.commands.last != 'stop') await back();
        expect(
          tester.widget<GcTile>(episode).focusNode!.hasPrimaryFocus,
          isTrue,
        );
        expect(
          tester.widget<GcTile>(episode).detail,
          'The beacon · Resume from 04:00',
        );
        expect(player.commands, [
          'open',
          'stop',
          'open',
          'stop',
          'open',
          'stop',
        ]);
        await tap(channel);
        expect(player.commands.last, 'open');
        final live = LibraryKey(LibraryKind.live, 'g');
        db.setProtected(live, enabled: true);
        await tester.pumpAndSettle();
        expect(player.commands.last, 'stop');
        expect(find.text('Synthetic picture'), findsNothing);
        expect(find.textContaining('Coast TV'), findsNothing);
        db.unlockGroup(live);
        await tester.pumpAndSettle();
        expect(player.commands.last, 'stop');
        await returnTo(channel);
        // The provider replaced the episode under the same stream ID
        // while its details were open. Old buttons must not dispatch.
        await tap(episode);
        final stale = tester
            .widget<GcButton>(
              find.widgetWithText(GcButton, 'Resume from 04:00'),
            )
            .onPressed!;
        final before = player.commands.length;
        db.cacheEpisodes('1', 'Lighthouse', [
          EpisodeRow('3', 'Replacement', format: 'mp4', season: 2, number: 1),
        ]);
        stale();
        await tester.pumpAndSettle();
        expect(player.commands, hasLength(before));
        expect(find.textContaining('The beacon'), findsNothing);
        expect(
          find.text('This episode is no longer available.'),
          findsOneWidget,
        );
        await returnTo(episode);
        expect(
          tester.widget<GcTile>(episode).detail,
          'Replacement · Resume from 04:00',
        );
        final group = LibraryKey(LibraryKind.movies, 'g');
        db.setProtected(group, enabled: true);
        await tester.pumpAndSettle();
        expect(find.text('The crossing'), findsNothing);
        db.unlockGroup(group);
        await tester.pumpAndSettle();
        expect(tile(HomeShelf.movies, 'The crossing'), findsOneWidget);
        db.relockGroups();
        await tester.pumpAndSettle();
        expect(find.text('The crossing', skipOffstage: false), findsNothing);
        expect(
          find.bySemanticsLabel(RegExp('The crossing|A long voyage')),
          findsNothing,
        );
        expect(network.requests, 0);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );
  }
}
