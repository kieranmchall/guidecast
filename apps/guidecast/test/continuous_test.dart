import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show Size, Offset, ValueKey, Scrollable, FocusManager, AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';

import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

Future<ByteData> font(String name) async {
  final file = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
  );
  return ByteData.sublistView(await file.readAsBytes());
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform continuous browsing keeps group and listing controls together',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final saved = DateTime.utc(2026, 12, 17, 12);
        var now = saved;
        final db = MemoryDatabase();
        void publishGuide() {
          db.beginGuide(GuideSource.provider)
            ..stage([
              GuideStation('a', 'News East'),
              GuideStation('b', 'News West'),
              GuideInterval(
                'b',
                saved,
                saved.add(const Duration(hours: 1)),
                'Deep window news',
              ),
              GuideInterval(
                'a',
                saved,
                saved.add(const Duration(hours: 1)),
                'Evening news',
              ),
            ])
            ..commit(saved);
        }

        publishGuide();
        for (final kind in LibraryKind.values) {
          final tx = db.beginSection(kind);
          tx.stage([
            for (var i = 1; i <= 100; i++)
              GroupRow(
                'g$i',
                i == 1
                    ? 'Documentaries'
                    : i == 3
                    ? 'A very long group name that should wrap and stay inside the column'
                    : 'Group $i',
              ),
          ]);
          for (var batch = 0; batch < 4; batch++) {
            tx.stage([
              for (var i = batch * 130 + 1; i <= (batch + 1) * 130; i++)
                ListingRow(
                  '$i',
                  '${kind == LibraryKind.live
                      ? "Channel"
                      : kind == LibraryKind.movies
                      ? "Movie"
                      : "Show"} $i',
                  groups: [i.isEven ? 'g1' : 'g2'],
                  format: kind == LibraryKind.movies
                      ? (i == 438 ? 'mkv' : 'mp4')
                      : null,
                  guideId: i == 2
                      ? 'a'
                      : i == 440
                      ? 'b'
                      : null,
                ),
            ]);
          }
          tx.commit(success: saved);
        }
        final account = VaultAccount.generate();
        final vault = FakeVaultStore();
        final handle = vault.open(account);
        await handle.replace(
          ProviderCredentials(
            'https://provider.invalid',
            'test-user',
            'test-password',
          ),
        );
        handle.close();
        final player = ScriptedPlayer();
        var seriesRequests = 0;
        final pending = Completer<void>();
        var retryMovie = false;
        final network = FakeNetworkTransport((request, attempt) async {
          if (request.uri.queryParameters['action'] == 'get_series_info' &&
              request.uri.queryParameters['series_id'] == '440') {
            seriesRequests++;
            if (seriesRequests != 2) throw NetworkFailure.offline;
            await pending.future;
            return NetworkResponse(
              200,
              NetworkHeaders({}),
              Stream.value(
                utf8.encode(
                  jsonEncode({
                    'info': {
                      'plot': 'Travels along the coast.',
                      'year': 2026,
                      'rating': 8,
                    },
                    'episodes': {
                      '10': [
                        {'id': 900, 'title': 'Finale', 'episode_num': 1},
                      ],
                      '2': [
                        for (var i = 12; i > 0; i--)
                          {
                            'id': 100 + i,
                            'episode_num': i,
                            'title': 'Journey',
                            'info': {
                              'plot': i == 10
                                  ? 'A day beside the sea.'
                                  : 'Journey $i',
                            },
                            'container_extension': 'mkv',
                          },
                      ],
                      '0': [
                        {'id': 901, 'title': 'Behind the scenes'},
                      ],
                      '1': [
                        {'id': 902, 'title': 'Pilot', 'episode_num': 1},
                      ],
                    },
                  }),
                ),
              ),
            );
          }
          if (request.uri.queryParameters['action'] != 'get_vod_info')
            fail('Unexpected request');
          if (request.uri.queryParameters['vod_id'] == '438') {
            if (!retryMovie) throw NetworkFailure.offline;
          } else if (attempt != 1 ||
              request.uri.queryParameters['vod_id'] != '440') {
            throw NetworkFailure.offline;
          }
          return NetworkResponse(
            200,
            NetworkHeaders({}),
            Stream.value(
              utf8.encode(
                '{"info":{"plot":"An expedition follows the changing seasons.","duration":"1 h 38 min","year":"2026","rating":"8.2"}}',
              ),
            ),
          );
        });
        bool focused(String label) {
          final c = FocusManager.instance.primaryFocus?.context;
          return c != null &&
              find
                  .descendant(
                    of: find.byWidget(c.widget),
                    matching: find.text(label),
                  )
                  .evaluate()
                  .isNotEmpty;
        }

        void checkDetails() {
          expect(find.text('Close'), findsNothing);
          expect(find.text('Refresh details'), findsNothing);
          expect(find.text('Refresh episodes'), findsNothing);
        }

        Future<void> capture(String name) async {
          if (Platform.isLinux)
            await expectLater(
              find.byType(GcApp),
              matchesGoldenFile('goldens/shell_${platform}_$name.png'),
            );
        }

        Future<void> captureControls(String name) async {
          // Advance fake time past focus and ink transitions. Require the
          // same pixels again while controls are still inside the idle window.
          final step = GcVideoSlot.inactivity ~/ 4;
          for (var frame = 0; frame < 2; frame++) {
            await tester.pump(step);
            await tester.pumpAndSettle();
            expect(find.text('Pause'), findsOneWidget);
            expect(focused('Pause'), isTrue);
            expect(player.commands, ['open']);
            await capture(name);
          }
        }

        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: SignedInLibrary(
              video: (_) => const GcStatus(message: 'Synthetic picture'),
              now: () => now,
              openSession: () => GuidecastSession(
                OriginPolicy(),
                account: account,
                createPlayer: (_) => player,
                databasePath: 'unused',
                openDatabase: (_) => db,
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

        for (final label in ['Live TV', 'Movies', 'Series']) {
          await tester.tap(
            label == 'Live TV' ? find.text(label).first : find.byTooltip(label),
          );
          await tester.pumpAndSettle();
          final name = label == 'Live TV'
              ? 'Channel'
              : label == 'Movies'
              ? 'Movie'
              : 'Show';
          expect(find.text('Documentaries'), findsOneWidget);
          expect(find.text('$name 1'), findsWidgets);
          expect(find.text('More groups'), findsNothing);
          await tester.tap(find.text('Documentaries'));
          await tester.pumpAndSettle();
          expect(find.text('$name 1'), findsNothing);
          expect(find.text('$name 2'), findsWidgets);
          await capture(name);
          if (label == 'Live TV')
            expect(find.textContaining('Evening news'), findsWidgets);
          if (label == 'Live TV') {
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pumpAndSettle();
            expect(
              tester
                  .widget<GcTimeline>(find.byType(GcTimeline))
                  .focusNode
                  .hasFocus,
              isTrue,
            );
            Future<void> choose(String label) async {
              final button = find.text(label);
              await tester.ensureVisible(button);
              await tester.pumpAndSettle();
              await tester.tap(button);
              await tester.pumpAndSettle();
            }

            await tester.sendKeyEvent(LogicalKeyboardKey.info);
            await tester.pumpAndSettle();
            await choose('Correct guide');
            await tester.enterText(find.byType(GcTextField).first, 'News');
            await choose('Search both guides');
            expect(find.textContaining('Evening news'), findsWidgets);
            expect(find.textContaining('Deep window news'), findsWidgets);
            expect(
              tester
                  .widget<GcButton>(
                    find.widgetWithText(
                      GcButton,
                      'Use News East · Provider · a',
                    ),
                  )
                  .focusNode!
                  .hasFocus,
              isTrue,
            );
            await tester.ensureVisible(
              find.text('Use News East · Provider · a'),
            );
            await tester.pumpAndSettle();
            await capture('correction_search');
            // Replacing a station under a held pointer must not activate
            // the new first result when the original pointer is released.
            final held = await tester.startGesture(
              tester.getCenter(find.text('Use News East · Provider · a')),
            );
            await tester.pump();
            db.beginGuide(GuideSource.provider)
              ..stage([
                GuideStation('b', 'News West'),
                GuideInterval(
                  'b',
                  saved,
                  saved.add(const Duration(hours: 1)),
                  'Deep window news',
                ),
              ])
              ..commit(saved);
            await tester.pumpAndSettle();
            expect(find.text('Use News East · Provider · a'), findsNothing);
            expect(find.text('Use News West · Provider · b'), findsOneWidget);
            await held.up();
            await tester.pumpAndSettle();
            expect(db.guideSettings('2')!.manual, isNull);
            await choose('Use News West · Provider · b');
            await tester.enterText(find.byType(GcTextField).at(1), '+60');
            await tester.enterText(find.byType(GcTextField).last, '-15');
            await choose('Apply offsets');
            expect(find.textContaining('Combined +45 min'), findsOneWidget);
            await capture('correction_saved');
            await choose('Done');
            expect(
              tester
                  .widget<GcTimeline>(find.byType(GcTimeline))
                  .focusNode
                  .hasFocus,
              isTrue,
            );
            expect(find.text('Deep window news'), findsOneWidget);
            expect(find.textContaining('Evening news'), findsNothing);
            await tester.sendKeyEvent(LogicalKeyboardKey.info);
            await tester.pumpAndSettle();
            await choose('Correct guide');
            publishGuide();
            await tester.pumpAndSettle();
            await choose('Reset both sources and this channel');
            await choose('Use automatic match');
            await choose('Done');
            expect(
              tester
                  .widget<GcTimeline>(find.byType(GcTimeline))
                  .focusNode
                  .hasFocus,
              isTrue,
            );
            await tester.sendKeyEvent(LogicalKeyboardKey.home);
            await tester.pumpAndSettle();
            for (var i = 1; i < 220; i++) {
              await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
              await tester.pump();
            }
            await tester.pumpAndSettle();
          } else {
            await tester.scrollUntilVisible(
              find.text('$name 440'),
              420,
              maxScrolls: 60,
              scrollable: find
                  .descendant(
                    of: find.byType(GcCollection),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            await tester.pumpAndSettle();
          }
          final poster = find.text('$name 440');
          // The initial tap can reveal a partially visible card. Reopening
          // from that focused poster must preserve its exact position.
          Offset? posterPosition;
          if (label == 'Live TV') {
            expect(find.text('Deep window news'), findsOneWidget);
            expect(
              find.textContaining('Channel 440 · Deep window news'),
              findsOneWidget,
            );
            await tester.sendKeyEvent(
              tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
            );
          } else {
            await tester.tap(find.text('$name 440'));
          }
          await tester.pumpAndSettle();
          if (label == 'Movies') {
            checkDetails();
            expect(focused('Play'), isTrue);
            expect(find.text('Play'), findsOneWidget);
            expect(find.textContaining('An expedition'), findsOneWidget);
            expect(find.textContaining('1 h 38 min'), findsOneWidget);
            expect(find.text('Retry details'), findsNothing);
            await capture('movie_details');
            await tester.tap(find.text('Mark watched'));
            await tester.pumpAndSettle();
            expect(db.progress.read(ProgressKey.movie('440'))!.watched, isTrue);
            await tester.tap(find.text('Mark unwatched'));
            await tester.pumpAndSettle();
            expect(db.progress.read(ProgressKey.movie('440')), isNull);
            if (tv) {
              await tester.binding.handlePopRoute();
            } else {
              await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            }
            await tester.pumpAndSettle();
            expect(focused('Movie 440'), isTrue);
            posterPosition = tester.getCenter(poster);
            await tester.sendKeyEvent(
              tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
            );
            await tester.pumpAndSettle();
            expect(focused('Play'), isTrue);
          } else if (label == 'Series') {
            Future<void> press(LogicalKeyboardKey key) async {
              await tester.sendKeyEvent(key);
              await tester.pumpAndSettle();
            }

            final choose = tv
                ? LogicalKeyboardKey.select
                : LogicalKeyboardKey.enter;
            final back = LogicalKeyboardKey.escape;
            checkDetails();
            expect(focused('Retry episodes'), isTrue);
            await tester.sendKeyEvent(choose);
            await tester.pump();
            await tester.pump();
            expect(find.text('Loading episodes…'), findsOneWidget);
            expect(find.text('Retry episodes'), findsNothing);
            expect(find.text('Season 1'), findsNothing);
            pending.complete();
            await tester.pumpAndSettle();
            checkDetails();
            expect(focused('Specials'), isTrue);
            expect(find.text('Specials'), findsOneWidget);
            expect(find.text('Play'), findsNothing);
            expect(find.textContaining('2026 · Rating 8'), findsOneWidget);
            expect(
              find.textContaining('Travels along the coast.'),
              findsOneWidget,
            );
            await capture('seasons');
            await press(LogicalKeyboardKey.arrowDown);
            await press(LogicalKeyboardKey.arrowDown);
            await press(choose);
            expect(find.text('Episode 1 · Journey'), findsOneWidget);
            for (var i = 1; i < 10; i++)
              await press(LogicalKeyboardKey.arrowDown);
            final selected = find.text('Episode 10 · Journey');
            final prior = tester.getCenter(selected);
            checkDetails();
            await capture('episodes');
            await press(choose);
            expect(find.text('Episode 10 · Journey'), findsOneWidget);
            expect(find.text('A day beside the sea.'), findsOneWidget);
            expect(find.text('Play episode'), findsOneWidget);
            checkDetails();
            expect(focused('Play episode'), isTrue);
            await capture('episode_details');
            await press(choose);
            expect(player.commands, ['open']);
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
            await tester.pump();
            player.advance(
              Duration.zero,
              duration: const Duration(minutes: 48),
            );
            await captureControls('episode_controls');
            await press(choose);
            expect(find.text('Resume'), findsOneWidget);
            await tester.tap(find.text('Forward 10 seconds'));
            await tester.pumpAndSettle();
            await press(back);
            expect(find.text('Resume'), findsNothing);
            expect(player.commands, ['open']);
            await press(back);
            expect(player.commands, ['open', 'stop']);
            player.commands.clear();
            expect(tester.getCenter(selected), prior);
            await press(choose);
            expect(find.text('A day beside the sea.'), findsOneWidget);
            expect(focused('Resume from 00:10'), isTrue);
            expect(find.text('Start over'), findsOneWidget);
            await press(choose);
            expect(player.seeks.last, const Duration(seconds: 10));
            await press(back);
            await press(back);
            expect(focused('Episode 10 · Journey'), isTrue);
            await press(choose);
            await tester.tap(find.text('Start over'));
            await tester.pumpAndSettle();
            expect(player.seeks, hasLength(2));
            expect(player.commands.last, 'open');
            await press(back);
            await press(back);
            player.commands.clear();
            await press(choose);
            expect(focused('Play episode'), isTrue);
            await press(back);
            await press(back);
            await press(choose);
            expect(find.text('Back to seasons'), findsOneWidget);
            await press(back);
            await press(back);
            expect(focused('Show 440'), isTrue);
            posterPosition = tester.getCenter(poster);
            await press(choose);
            expect(find.text('Specials'), findsOneWidget);
            expect(seriesRequests, 2);
            expect(
              find.textContaining('Travels along the coast.'),
              findsOneWidget,
            );
            expect(focused('Specials'), isTrue);
            await tester.tap(find.text('Season 1'));
            await tester.pumpAndSettle();
            expect(focused('Episode 1 · Pilot'), isTrue);
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
            expect(focused('Season 1'), isTrue);
            await press(choose);
            expect(focused('Episode 1 · Pilot'), isTrue);
            await press(choose);
            expect(focused('Back to episodes'), isTrue);
            await press(back);
            expect(focused('Episode 1 · Pilot'), isTrue);
          } else {
            expect(find.text('Synthetic picture'), findsOneWidget);
            expect(player.commands, ['open']);
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
            expect(focused('Documentaries'), isTrue);
            expect(player.commands, ['open']);
            expect(find.text('Synthetic picture'), findsOneWidget);
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
            expect(player.commands, ['open', 'stop']);
            expect(focused('Documentaries'), isTrue);
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pumpAndSettle();
            expect(
              tester
                  .widget<GcTimeline>(find.byType(GcTimeline))
                  .focusNode
                  .hasFocus,
              isTrue,
            );
            player.commands.clear();
          }
          if (label != 'Live TV') {
            // A pointer dismissal closes the entire detail view, including
            // nested episode lists. Back instead unwinds one choice at a time.
            await tester.tapAt(const Offset(8, 8));
            await tester.pumpAndSettle();
            expect(focused('$name 440'), isTrue);
            expect(tester.getCenter(poster), posterPosition);
            expect(find.text('Documentaries'), findsOneWidget);
          }
          expect(find.text('$name 440'), findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('Group 72'),
            350,
            maxScrolls: 40,
            scrollable: find
                .descendant(
                  of: find.byType(GcGroupsPane),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await tester.pumpAndSettle();
          expect(find.text('Documentaries'), findsNothing);
          expect(find.text('All visible').hitTestable(), findsNothing);
          expect(find.text('Favourites').hitTestable(), findsNothing);
          expect(find.text('$name 440'), findsOneWidget);
          await capture('${name}_scroll');
          if (label == 'Live TV') {
            Future<void> open(String label) async {
              await tester.ensureVisible(find.text(label));
              await tester.pumpAndSettle();
              await tester.tap(find.text(label));
              await tester.pumpAndSettle();
            }

            await open(
              tester.widget<GcTimeline>(find.byType(GcTimeline)).description,
            );
            await open('Correct guide');
            await open('Search both guides');
            final stale = tester
                .widget<GcButton>(
                  find.widgetWithText(GcButton, 'Use News East · Provider · a'),
                )
                .onPressed!;
            final key = LibraryKey(LibraryKind.live, 'g1');
            db.setProtected(key, enabled: true);
            stale();
            await tester.pumpAndSettle();
            expect(find.textContaining('News East'), findsNothing);
            expect(find.textContaining('Deep window news'), findsNothing);
            db.setProtected(key, enabled: false);
            await tester.pumpAndSettle();
            expect(db.guideSettings('440')!.manual, isNull);
          }
          if (label == 'Series') {
            await tester.tap(find.text('Show 440'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Season 1'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Episode 1 · Pilot'));
            await tester.pumpAndSettle();
            expect(find.text('Back to episodes'), findsOneWidget);
            db.setProtected(
              LibraryKey(LibraryKind.series, 'g1'),
              enabled: true,
            );
            await tester.pumpAndSettle();
            expect(
              find.text('This series is no longer available.'),
              findsOneWidget,
            );
            expect(find.text('Episode 1 · Pilot'), findsNothing);
            expect(find.text('Show 440'), findsNothing);
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
          }
        }
        await tester.tap(find.byTooltip('Movies'));
        await tester.pumpAndSettle();
        expect(find.text('Group 72'), findsOneWidget);
        expect(find.text('Movie 440'), findsOneWidget);
        expect(focused('Movie 440'), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(focused('Movie 438'), isTrue);
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pumpAndSettle();
        checkDetails();
        expect(focused('Play'), isTrue);
        expect(find.textContaining('Couldn’t update details'), findsOneWidget);
        retryMovie = true;
        await tester.tap(find.text('Retry details'));
        await tester.pumpAndSettle();
        expect(find.textContaining('An expedition'), findsOneWidget);
        expect(find.text('Retry details'), findsNothing);
        expect(focused('Play'), isTrue);
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pumpAndSettle();
        expect(find.text('Play'), findsNothing);
        expect(find.byType(GcVideoSlot), findsOneWidget);
        expect(find.text('Playback stopped.'), findsNothing);
        expect(player.commands, ['open']);
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        player.advance(
          const Duration(minutes: 37, seconds: 18),
          duration: const Duration(hours: 2),
        );
        await captureControls('movie_controls');
        expect(find.text('Resume'), findsNothing);
        await tester.sendKeyEvent(choose);
        await tester.pumpAndSettle();
        expect(find.text('Resume'), findsOneWidget);
        final track = tester.getRect(find.byKey(const ValueKey('seek-track')));
        await tester.tapAt(track.centerLeft + Offset(track.width * .75, 0));
        await tester.pumpAndSettle();
        const scene = Duration(hours: 1, minutes: 30);
        expect(player.seeks.last, scene);
        expect(player.commands, ['open']);
        player.advance(scene, duration: const Duration(hours: 2));
        await tester.pumpAndSettle();
        expect(find.text('1:30:00'), findsOneWidget);
        await tester.tap(find.text('Resume'));
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('Pause'), findsNothing);
        expect(player.commands, ['open']);
        player.stall();
        await tester.pump();
        await tester.pump();
        await tester.sendKeyEvent(choose);
        await tester.pump();
        player.setPaused(false);
        await tester.pumpAndSettle();
        expect(find.text('Pause'), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(focused('Pause'), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(GcVideoSlot));
        await tester.pumpAndSettle();
        expect(find.text('Pause'), findsOneWidget);
        final beforeRetry = player.seeks.length;
        player.interrupt(PlayerFailure.decode);
        await tester.pumpAndSettle();
        expect(focused('Retry'), isTrue);
        await tester.sendKeyEvent(choose);
        await tester.pumpAndSettle();
        expect(player.commands, ['open', 'stop', 'open']);
        expect(player.seeks, hasLength(beforeRetry + 1));
        expect(player.seeks.last, scene);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(focused('Pause'), isTrue);
        player.finish();
        await tester.pumpAndSettle();
        expect(focused('Replay'), isTrue);
        await tester.sendKeyEvent(choose);
        await tester.pumpAndSettle();
        expect(player.commands, ['open', 'stop', 'open', 'stop', 'open']);
        if (tv) {
          player.advance(const Duration(seconds: 12));
          await tester.pumpAndSettle();
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          await tester.pump();
          expect(player.commands.last, 'stop');
          expect(
            db.progress.read(ProgressKey.movie('438'))!.position,
            const Duration(seconds: 12),
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pumpAndSettle();
          expect(find.text('Playback stopped.'), findsOneWidget);
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(focused('Movie 438'), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(focused('All visible'), isTrue);
        final groupList = find
            .descendant(
              of: find.byType(GcGroupsPane),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('Group 72'),
          350,
          maxScrolls: 40,
          scrollable: groupList,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Group 72'));
        await tester.pumpAndSettle();
        expect(focused('Group 72'), isTrue);
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pumpAndSettle();
        expect(focused('Group 72'), isTrue);
        expect(find.text('No visible Movies listings.'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('All visible'),
          -350,
          maxScrolls: 40,
          scrollable: groupList,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('All visible'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('Movie 440'),
          // A wider grid has taller posters. Page by the visible area.
          tester.getSize(find.byType(GcCollection)).height * .75,
          maxScrolls: 90,
          scrollable: find
              .descendant(
                of: find.byType(GcCollection),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Movie 440'));
        await tester.pumpAndSettle();
        checkDetails();
        expect(focused('Play'), isTrue);
        expect(find.textContaining('An expedition'), findsOneWidget);
        tester.view.physicalSize = const Size(360, 640);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (tv) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          now = now.add(const Duration(minutes: 5));
          db.failRelock = true;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pumpAndSettle();
          expect(find.text('Library locked'), findsOneWidget);
          db.failRelock = false;
        } else {
          db.setProtected(LibraryKey(LibraryKind.movies, 'g1'), enabled: true);
        }
        await tester.pumpAndSettle();
        expect(find.text('Movie 440'), findsNothing);
        expect(player.commands, [
          'open',
          'stop',
          'open',
          'stop',
          'open',
          'stop',
        ]);
        expect(find.text('This movie is no longer available.'), findsOneWidget);
        expect(find.textContaining('An expedition'), findsNothing);
        expect(seriesRequests, 2);
        expect(network.requests, 5);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      },
    );
  }
}
