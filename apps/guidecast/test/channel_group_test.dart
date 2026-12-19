import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_presentation/playback_presentation.dart';

import 'home_fixture.dart';

const live = LibraryKind.live;
const show = 'Show in channel group';
const back = 'Return to Favourites';

void publish(
  LocalDatabase db, {
  bool multiple = true,
  bool missing = false,
  bool many = false,
  bool unique = false,
}) {
  final tx = db.beginSection(live);
  tx.stage([
    for (var i = 0; i < 55; i++) GroupRow('g$i', 'Group $i'),
    GroupRow('coast', 'Coast'),
    GroupRow('port', 'Port'),
    ListingRow('1', unique ? 'Other' : 'Twin', groups: ['coast']),
    ListingRow('2', 'First favourite', groups: ['g0']),
  ]);
  for (var batch = 0; batch < 12; batch++) {
    tx.stage([
      for (var i = 0; i < 100; i++)
        ListingRow(
          '${1000 + batch * 100 + i}',
          'Distant ${batch * 100 + i}',
          groups: ['coast'],
        ),
    ]);
  }
  tx.stage([
    ListingRow(
      '3',
      'Twin',
      groups: missing
          ? []
          : [
              if (many)
                for (var i = 0; i < 6; i++) 'g$i',
              'coast',
              if (multiple) 'port',
            ],
      guideId: 'a',
    ),
    ListingRow('4', 'Next on Coast', groups: ['coast']),
    ListingRow('5', 'Next in Port', groups: ['port']),
    ListingRow('6', 'Last favourite', groups: ['g0']),
  ]);
  tx.commit(success: homeDate);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHomeFonts);
  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    final select = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
    for (final scenario in [
      'direct',
      'gap',
      'long',
      'chooser',
      'home',
      'refresh',
      'hidden',
      'relock',
      'lockFailure',
      'railFailure',
      'ownerStop',
      'unsave',
      'search',
      'programme',
    ]) {
      testWidgets('$platform channel group $scenario', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(960, 540)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final dir = Directory.systemTemp.createTempSync('channel-group-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final search = scenario == 'search' || scenario == 'programme';
        final memory =
            search || scenario == 'lockFailure' || scenario == 'railFailure'
            ? MemoryDatabase()
            : null;
        final db = memory ?? openLocalDatabase('${dir.path}/db');
        for (final kind in [LibraryKind.movies, LibraryKind.series]) {
          db.beginSection(kind)
            ..stage([GroupRow('g', 'Group')])
            ..commit(success: homeDate);
        }
        publish(
          db,
          multiple: scenario != 'direct',
          many: scenario == 'long',
          unique: search,
        );
        for (final id in ['2', '3', '6']) {
          db.save(LibraryKey(live, id), enabled: true);
        }
        if (scenario == 'hidden') {
          for (final id in ['port', 'coast']) {
            db.changeGroup(LibraryKey(live, id), GroupChange.hide);
          }
        }
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        var now = homeDate;
        final player = await mountHome(tester, tv, db, network, now: () => now);
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Future<void> tap(Finder finder) async {
          await tester.tap(finder.hitTestable().first);
          await tester.pumpAndSettle();
        }

        Future<void> capture(String stage) async {
          const folder = String.fromEnvironment('GUIDECAST_EVIDENCE');
          if (folder.isEmpty) return;
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = await image.toByteData();
            image.dispose();
            await File('$folder/$platform-$stage.rgba')
                .writeAsBytes(bytes!.buffer.asUint8List());
          });
        }

        GcTimeline grid() => tester.widget<GcTimeline>(find.byType(GcTimeline));
        String? selected() =>
            tester.widget<GcGroupsPane>(find.byType(GcGroupsPane)).selected;
        void check(String group) {
          expect(selected(), group);
          expect(grid().focusNode.hasPrimaryFocus, isTrue);
          expect(
            grid().rows
                .expand((row) => row.cells)
                .singleWhere((cell) => cell.selected)
                .title,
            'Coastal news',
          );
          expect(db.isSaved(LibraryKey(live, '3')), isTrue);
        }

        void focused(String expected) {
          final node = FocusManager.instance.primaryFocus!;
          expect(
            find.descendant(
              of: find.byWidget(node.context!.widget),
              matching: find.text(expected),
            ),
            findsOneWidget,
          );
        }

        if (search) {
          await tap(find.widgetWithText(GcNavigationItem, 'Search'));
          final programme = scenario == 'programme';
          await tester.enterText(
            find.byType(GcTextField),
            programme ? 'Coastal news' : 'Twin',
          );
          await tester.pumpAndSettle();
          await tap(
            programme
                ? find.widgetWithText(GcTile, 'Coastal news')
                : find.widgetWithText(GcChannelCard, 'Twin'),
          );
          await tap(find.text('Coastal news'));
          await tap(find.text('Coastal news'));
          await press(select);
          await tap(find.text('Aspect ratio · Auto'));
          await tap(find.text('16:9'));
          expect(find.text('Aspect ratio · 16:9'), findsOneWidget);
          await tap(find.text(show));
          focused('Coast');
          await press(LogicalKeyboardKey.escape);
          expect(find.byType(PlaybackOverlay), findsOneWidget);
          await tap(find.text(show));
          await press(select);
          check('coast');
          expect(find.text('Next on Coast'), findsOneWidget);
          expect(find.byTooltip(back), findsNothing);
          expect(find.text('Synthetic picture'), findsOneWidget);
          expect(player.commands, ['open']);
          await capture('search');
          if (programme) {
            // The old Search hit no longer owns the playing channel.
            db.beginGuide(GuideSource.provider)
              ..stage([
                GuideStation('a'),
                GuideInterval(
                  'a',
                  homeDate,
                  homeDate.add(const Duration(hours: 1)),
                  'New programme',
                ),
              ])
              ..commit(homeDate);
            await tester.pumpAndSettle();
            expect(player.commands, ['open']);
            expect(find.text('New programme'), findsOneWidget);
            db.setProtected(LibraryKey(live, 'coast'), enabled: true);
            await tester.pumpAndSettle();
            expect(find.text('Synthetic picture'), findsNothing);
            expect(player.commands, ['open', 'stop']);
          } else {
            await press(select);
            await press(select);
            expect(find.text('Aspect ratio · 16:9'), findsOneWidget);
            expect(player.commands, ['open']);
            await capture('handoff');
            await press(LogicalKeyboardKey.escape);
            await press(LogicalKeyboardKey.arrowDown);
            await tester.pump(ChannelSwitching.settle);
            await tester.pumpAndSettle();
            expect(find.textContaining('Next on Coast'), findsWidgets);
            await press(select);
            expect(find.text('Aspect ratio · Auto'), findsOneWidget);
            expect(
              player.commands.where((event) => event == 'open'),
              hasLength(2),
            );
          }
        } else if (scenario == 'lockFailure') {
          final key = LibraryKey(live, 'coast');
          db.setProtected(key, enabled: true);
          db.unlockGroup(key);
          await tester.pumpAndSettle();
          await tap(find.text('Live TV'));
          await tap(find.text('Favourites'));
          grid().focusNode.requestFocus();
          await tester.pumpAndSettle();
          await press(LogicalKeyboardKey.arrowDown);
          check(LibraryPage.favourites);
          await tap(find.byTooltip(show));
          focused('Coast');
          memory!.failRelock = true;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          now = now.add(const Duration(minutes: 5));
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pumpAndSettle();
          expect(find.text('Library locked'), findsOneWidget);
          expect(db.groupAccess(key), GroupAccess.unlocked);
          expect(find.text('Choose channel group'), findsNothing);
          expect(find.text('Coast'), findsNothing);
          expect(find.text('Port'), findsNothing);
          focused('Retry locking groups');
          expect(player.commands, isEmpty);
          memory.failRelock = false;
        } else if (scenario == 'railFailure') {
          await tap(find.widgetWithText(GcChannelCard, 'Twin'));
          await press(select);
          await tap(find.text(show));
          focused('Coast');
          memory!.failGroupIndex = true;
          await press(select);
          expect(
            find.text('Library busy. Try again shortly. (CG302)'),
            findsOneWidget,
          );
          await press(select);
          expect(find.byType(PlaybackOverlay), findsOneWidget);
          expect(player.commands, ['open']);
          memory.failGroupIndex = false;
          await press(LogicalKeyboardKey.escape);
          await press(LogicalKeyboardKey.escape);
          check(LibraryPage.favourites);
          expect(find.byTooltip(back), findsNothing);
          expect(player.commands, ['open']);
        } else if (scenario == 'home' ||
            scenario == 'relock' ||
            scenario == 'ownerStop') {
          await tap(find.widgetWithText(GcChannelCard, 'Twin'));
          expect(find.byType(PlaybackOverlay), findsOneWidget);
          expect(player.commands, ['open']);
          await press(select);
          await capture('controls');
          if (tv) {
            await press(LogicalKeyboardKey.arrowDown);
          } else {
            for (var i = 0; i < 4; i++) {
              await press(LogicalKeyboardKey.arrowRight);
            }
          }
          focused(show);
          final opener = FocusManager.instance.primaryFocus;
          await press(select);
          expect(find.text('Choose channel group'), findsOneWidget);
          if (scenario == 'ownerStop') {
            final liveBrowser = tester.widget<LiveBrowser>(
              find.byType(LiveBrowser, skipOffstage: false),
            );
            liveBrowser.session.stop();
            await tester.pumpAndSettle();
            expect(find.text('Choose channel group'), findsNothing);
            expect(find.byType(PlaybackOverlay), findsNothing);
            expect(find.text('Synthetic picture'), findsNothing);
            expect(selected(), LibraryPage.favourites);
            expect(player.commands, ['open', 'stop']);
          } else if (scenario == 'relock') {
            db.setProtected(LibraryKey(live, 'port'), enabled: true);
            await tester.pumpAndSettle();
            expect(find.text('Choose channel group'), findsNothing);
            expect(find.text('Twin'), findsNothing);
            expect(find.text('Synthetic picture'), findsNothing);
            expect(player.commands, ['open', 'stop']);
          } else {
            await tester.pump(GcVideoSlot.inactivity);
            if (tv) {
              await tester.binding.handlePopRoute();
              await tester.pumpAndSettle();
            } else {
              await press(LogicalKeyboardKey.escape);
            }
            expect(find.byType(PlaybackOverlay), findsOneWidget);
            expect(FocusManager.instance.primaryFocus, same(opener));
            focused(show);
            expect(find.text(show).hitTestable(), findsOneWidget);
            await tap(find.text(show));
            focused('Coast');
            await press(LogicalKeyboardKey.arrowDown);
            focused('Port');
            await press(select);
            expect(find.text('Choose channel group'), findsNothing);
            check('port');
            expect(find.text('Next in Port'), findsOneWidget);
            expect(find.text('Synthetic picture'), findsOneWidget);
            expect(player.commands, ['open']);
            await press(select);
            await press(LogicalKeyboardKey.arrowDown);
            await tester.pump(ChannelSwitching.settle);
            await tester.pumpAndSettle();
            expect(
              player.commands.where((event) => event == 'open'),
              hasLength(2),
            );
            expect(find.textContaining('Next in Port'), findsWidgets);
            await press(select);
            await tap(find.text(show));
            expect(selected(), 'port');
            expect(grid().focusNode.hasPrimaryFocus, isTrue);
            expect(grid().description, contains('Next in Port · No listings'));
            await tap(find.byTooltip(back));
            check(LibraryPage.favourites);
            expect(find.text('Synthetic picture'), findsOneWidget);
            expect(
              player.commands.where((event) => event == 'open'),
              hasLength(2),
            );
          }
        } else if (scenario == 'gap') {
          await tap(find.text('Live TV'));
          await tap(find.text('Favourites'));
          grid().focusNode.requestFocus();
          await tester.pumpAndSettle();
          expect(grid().description, contains('First favourite · No listings'));
          await press(tv ? LogicalKeyboardKey.info : LogicalKeyboardKey.keyI);
          for (var i = 0; i < 3; i++) {
            await press(LogicalKeyboardKey.arrowUp);
          }
          await press(select);
          expect(selected(), 'g0');
          expect(grid().focusNode.hasPrimaryFocus, isTrue);
          expect(grid().description, contains('First favourite · No listings'));
          await press(LogicalKeyboardKey.arrowDown);
          expect(grid().description, contains('Last favourite · No listings'));
          expect(player.commands, isEmpty);
          await press(select);
          expect(player.commands, ['open']);
          expect(find.text('Synthetic picture'), findsOneWidget);
          await tap(find.byTooltip(back));
          expect(selected(), LibraryPage.favourites);
          expect(grid().focusNode.hasPrimaryFocus, isTrue);
          expect(grid().description, contains('First favourite · No listings'));
          expect(player.commands, ['open']);
        } else {
          await tap(find.text('Live TV'));
          await tap(find.text('Favourites'));
          await tap(find.text('Coastal news'));
          check(LibraryPage.favourites);
          expect(player.commands, ['open']);
          final opener = FocusManager.instance.primaryFocus;
          if (scenario == 'direct') {
            await press(LogicalKeyboardKey.keyI);
            await capture('details');
            await tap(find.text(show));
          } else {
            await tap(find.byTooltip(show));
          }
          if (scenario == 'chooser') {
            await capture('chooser');
            await tap(find.text('Cancel'));
            check(LibraryPage.favourites);
            expect(FocusManager.instance.primaryFocus, same(opener));
            await tap(find.byTooltip(show));
            focused('Coast');
            db.beginGuide(GuideSource.provider)
              ..stage([
                GuideStation('a'),
                GuideInterval(
                  'a',
                  homeDate,
                  homeDate.add(const Duration(hours: 1)),
                  'Coastal news',
                ),
              ])
              ..commit(homeDate);
            await tester.pumpAndSettle();
            focused('Coast');
            await press(select);
            expect(find.text('Choose channel group'), findsNothing);
          }
          if (scenario == 'long') {
            focused('Group 0');
            for (var i = 0; i < 6; i++) {
              await press(LogicalKeyboardKey.arrowDown);
            }
            focused('More groups');
            await capture('many');
            await press(select);
            focused('Coast');
            await press(select);
          }
          if (scenario == 'refresh') {
            expect(find.text('Choose channel group'), findsOneWidget);
            publish(db, missing: true);
            await tester.pumpAndSettle();
            expect(find.text('Choose channel group'), findsNothing);
            await tap(find.byTooltip(show));
          }
          if (scenario == 'unsave') {
            await press(select);
            check('coast');
            expect(find.byTooltip(back), findsOneWidget);
            await tap(find.byTooltip('Remove from favourites · Twin'));
            expect(db.isSaved(LibraryKey(live, '3')), isFalse);
            expect(find.byTooltip(back), findsNothing);
            expect(selected(), 'coast');
          } else if (scenario == 'refresh' || scenario == 'hidden') {
            expect(selected(), LibraryPage.favourites);
            expect(find.text('Choose channel group'), findsNothing);
          } else {
            check('coast');
            expect(find.text('Next on Coast'), findsOneWidget);
            expect(find.text('Coast').hitTestable(), findsOneWidget);
            await capture('guide');
            await press(LogicalKeyboardKey.arrowDown);
            expect(grid().description, contains('Next on Coast'));
            expect(player.commands, ['open']);
            await tap(find.byTooltip(back));
            check(LibraryPage.favourites);
            expect(find.text('First favourite'), findsOneWidget);
            await capture('return');
          }
          expect(find.text('Synthetic picture'), findsOneWidget);
          expect(player.commands, ['open']);
        }
        expect(network.requests, 0);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Done')));
        await tester.pumpAndSettle();
      });
    }
  }
}
