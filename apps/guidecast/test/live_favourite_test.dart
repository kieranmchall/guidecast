import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:playback_application/playback_application.dart';

import 'home_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHomeFonts);
  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    for (final hidden in [false, true]) {
      testWidgets(
        '$platform the final favourite keeps a reachable preview, hidden=$hidden',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = tv
              ? const Size(1280, 720)
              : const Size(1024, 768);
          addTearDown(tester.view.reset);
          final home = Directory.systemTemp.createTempSync('hidden-favourite-');
          addTearDown(() => home.deleteSync(recursive: true));
          final db = openLocalDatabase('${home.path}/library.sqlite');
          const live = LibraryKind.live;
          final group = LibraryKey(live, 'g'), channel = LibraryKey(live, '1');
          for (final kind in LibraryKind.values) {
            db.beginSection(kind)
              ..stage([
                GroupRow('g', 'News'),
                if (kind == live)
                  ListingRow('1', 'Coast TV', groups: ['g'], guideId: 'a'),
              ])
              ..commit(success: homeDate);
          }
          db.save(channel, enabled: true);
          if (hidden) db.changeGroup(group, GroupChange.hide);
          final player = await mountHome(
            tester,
            tv,
            db,
            FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
          );
          Future<void> tap(String label) async {
            await tester.tap(find.text(label).hitTestable().first);
            await tester.pumpAndSettle();
          }

          Future<void> press(LogicalKeyboardKey key) async {
            await tester.sendKeyEvent(key);
            await tester.pumpAndSettle();
          }

          final choose = tv
              ? LogicalKeyboardKey.select
              : LogicalKeyboardKey.enter;
          await tap('Live TV');
          await tap('Favourites');
          await tap('Coastal news');
          await tap('Coastal news');
          await press(choose);
          await tap('Remove from favourites');
          expect(db.containsListing(channel), !hidden);
          expect(player.commands, ['open']);
          expect(find.text('Add to favourites').hitTestable(), findsOneWidget);
          await tap('Add to favourites');
          expect(db.isSaved(channel), isTrue);
          expect(db.containsListing(channel), isTrue);
          await tap('Remove from favourites');
          expect(db.isSaved(channel), isFalse);
          expect(player.commands, ['open']);
          await tap('Channel down');
          await tester.pump(ChannelSwitching.settle);
          await tester.pumpAndSettle();
          expect(player.commands, ['open']);
          await press(LogicalKeyboardKey.escape);
          await press(LogicalKeyboardKey.escape);
          expect(find.text('Synthetic picture'), findsOneWidget);
          expect(find.text('Expand live preview'), findsOneWidget);
          final grid = tester.widget<GcTimeline>(find.byType(GcTimeline));
          expect(grid.focusNode.hasPrimaryFocus, isTrue);
          final evidence = Platform.environment['GUIDECAST_EVIDENCE'];
          if (hidden && evidence != null) {
            final shot = captureImage(tester.element(find.byType(GcApp)));
            await tester.runAsync(() async {
              final image = await shot;
              final bytes = (await image.toByteData())!.buffer.asUint8List();
              image.dispose();
              await File('$evidence/$platform-empty.rgba').writeAsBytes(bytes);
            });
          }
          await press(choose);
          await press(choose);
          await tap('Exit playback');
          expect(find.text('Synthetic picture'), findsOneWidget);
          expect(player.commands, ['open']);
          db.setProtected(group, enabled: true);
          await tester.pumpAndSettle();
          expect(player.commands, ['open', 'stop']);
          expect(find.text('Synthetic picture'), findsNothing);
          expect(find.text('Coast TV'), findsNothing);
          await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Done')));
          await tester.pumpAndSettle();
        },
      );
    }
    testWidgets(
      '$platform Live TV favourites follow the tune, retain focus and persist',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final home = Directory.systemTemp.createTempSync('live-favourite-');
        addTearDown(() => home.deleteSync(recursive: true));
        final path = '${home.path}/library.sqlite';
        final db = openLocalDatabase(path);
        for (final kind in LibraryKind.values) {
          db.beginSection(kind)
            ..stage([
              GroupRow('g', 'News'),
              if (kind == LibraryKind.live) ...[
                ListingRow('1', 'Coast TV', groups: ['g'], guideId: 'a'),
                ListingRow('2', 'Harbour TV', groups: ['g']),
              ],
            ])
            ..commit(success: homeDate);
        }
        final first = LibraryKey(LibraryKind.live, '1'),
            second = LibraryKey(LibraryKind.live, '2');
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        final player = await mountHome(tester, tv, db, network);
        final changes = <DatabaseChange>[];
        final updates = db.changes
            .where((e) => e == DatabaseChange.favourites)
            .listen(changes.add);
        addTearDown(updates.cancel);
        final favourites = LibraryPage(
          LibraryKind.live,
          group: LibraryPage.favourites,
        );
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> tap(String label) async {
          await tester.tap(find.text(label).hitTestable().first);
          await tester.pumpAndSettle();
        }

        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        void focused(String label) {
          final node = FocusManager.instance.primaryFocus!;
          expect(
            find.descendant(
              of: find.byWidget(node.context!.widget),
              matching: find.text(label),
            ),
            findsOneWidget,
          );
        }

        Future<void> capture(String name) async {
          final dir = Platform.environment['GUIDECAST_EVIDENCE'];
          if (dir == null) return;
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = (await image.toByteData())!.buffer.asUint8List();
            image.dispose();
            await File('$dir/$platform-$name.rgba').writeAsBytes(bytes);
          });
        }

        const add = 'Add to favourites', remove = 'Remove from favourites';
        await tap('Live TV');
        await tap('Coastal news');
        await tap('Coastal news');
        await press(choose);
        focused('Channel up');
        for (var i = 0; i < 3; i++) {
          await press(LogicalKeyboardKey.arrowRight);
        }
        focused(add);
        await capture('add');
        final focus = FocusManager.instance.primaryFocus;
        await press(choose);
        focused(remove);
        expect(FocusManager.instance.primaryFocus, same(focus));
        expect(db.listings(favourites).single.id, '1');
        expect(changes, hasLength(1));
        await capture('remove');
        final full = tester.view.physicalSize;
        tester.view.physicalSize = tv
            ? const Size(800, 450)
            : const Size(640, 480);
        await tester.pumpAndSettle();
        focused(remove);
        await press(LogicalKeyboardKey.arrowUp);
        focused('Channel up');
        await press(LogicalKeyboardKey.arrowDown);
        focused(remove);
        await capture('compact');
        await press(choose);
        focused(add);
        expect(changes, hasLength(2));
        expect(db.listings(favourites), isEmpty);
        await tap(add);
        tester.view.physicalSize = full;
        await tester.pumpAndSettle();
        expect(changes, hasLength(3));
        expect(db.isSaved(first), isTrue);
        expect(player.commands, ['open']);
        await tap('Channel down');
        await tester.pump(ChannelSwitching.settle);
        await tester.pumpAndSettle();
        final tuned = List.of(player.commands);
        expect(tuned.where((e) => e == 'open'), hasLength(2));
        // The new tune first announces its information.
        await press(choose);
        expect(find.text(add).hitTestable(), findsOneWidget);
        expect(find.text(remove).hitTestable(), findsNothing);
        await capture('switched');
        await tap(add);
        expect(db.isSaved(second), isTrue);
        await tap(remove);
        expect(db.isSaved(second), isFalse);
        expect(changes, hasLength(5));
        expect(player.commands, tuned);
        await tester.pump(GcVideoSlot.inactivity);
        await tester.pumpAndSettle();
        expect(find.text('Exit playback'), findsNothing);
        await press(choose);
        expect(find.text(add).hitTestable(), findsOneWidget);
        await press(LogicalKeyboardKey.escape);
        expect(find.text('Exit playback'), findsNothing);
        await press(LogicalKeyboardKey.escape);
        expect(find.text('Coastal news').hitTestable(), findsOneWidget);
        expect(player.commands, tuned);
        await tap('Favourites');
        expect(find.text('Coastal news'), findsOneWidget);
        expect(find.text('Harbour TV'), findsNothing);
        // Removing the last row behind the modal must not steal focus or
        // stop the active tune. Restore it before checking persistence.
        await tap('Coastal news');
        await tap('Coastal news');
        await press(choose);
        final previous = find
            .text('Previous channel')
            .hitTestable()
            .evaluate()
            .isNotEmpty;
        for (var i = 0; i < (previous ? 4 : 3); i++) {
          await press(LogicalKeyboardKey.arrowRight);
        }
        focused(remove);
        final fromFavourites = List.of(player.commands);
        await press(choose);
        focused(add);
        expect(db.listings(favourites), isEmpty);
        await press(choose);
        focused(remove);
        expect(player.commands, fromFavourites);
        expect(changes, hasLength(7));
        await tap('Exit playback');
        expect(find.text('Coastal news').hitTestable(), findsOneWidget);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Done')));
        await tester.pumpAndSettle();
        final reopened = openLocalDatabase(path);
        addTearDown(reopened.close);
        expect(reopened.listings(favourites).single.id, '1');
        expect(reopened.isSaved(second), isFalse);
      },
    );
  }
}
