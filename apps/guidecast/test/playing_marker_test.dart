import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:playback_presentation/playback_presentation.dart';
import 'package:player_core/player_core.dart';

import 'home_fixture.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadHomeFonts();
  });

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform playing channel follows the tune across guide views',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final db = MemoryDatabase();
        db.beginSection(LibraryKind.live)
          ..stage([
            GroupRow('g', 'Local'),
            GroupRow('h', 'Other'),
            ListingRow('1', 'River TV', groups: ['g']),
            ListingRow('2', 'Bay TV', groups: ['g'], guideId: 'a'),
            for (var i = 3; i < 20; i++)
              ListingRow('$i', 'Channel $i', groups: ['g']),
            // The same name under another ID must not inherit the marker.
            ListingRow('20', 'River TV', groups: ['h']),
          ])
          ..commit(success: homeDate);
        db.save(LibraryKey(LibraryKind.live, '1'), enabled: true);
        for (final kind in [LibraryKind.movies, LibraryKind.series]) {
          db.beginSection(kind).commit(success: homeDate);
        }
        final player = await mountHome(
          tester,
          tv,
          db,
          FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
        );
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Future<void> tap(String label) async {
          await tester.tap(find.text(label).first);
          await tester.pumpAndSettle();
        }

        Future<void> capture(String stage) async {
          final directory = Platform.environment['GUIDECAST_EVIDENCE'];
          if (directory == null) return;
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = await image.toByteData();
            image.dispose();
            await File('$directory/$platform-$stage.rgba')
                .writeAsBytes(bytes!.buffer.asUint8List());
          });
        }

        GcTimeline guide() =>
            tester.widget<GcTimeline>(find.byType(GcTimeline));
        void marker(String? channel) {
          expect(
            guide().rows.where((row) => row.playing).map((row) => row.label),
            [if (channel != null) channel],
          );
          expect(
            find.bySemanticsLabel(RegExp('Now playing')),
            channel == null ? findsNothing : findsOneWidget,
          );
        }

        await tap('Live TV');
        await tap('Local');
        await key(LogicalKeyboardKey.arrowRight);
        final grid = guide().focusNode;
        expect(grid.hasPrimaryFocus, isTrue);
        final stops = grid.traversalDescendants.length;
        final capacity = guide().rows.length;
        final label = tester.getRect(find.text('River TV'));
        final next = tester.getRect(find.text('Bay TV'));
        marker(null);
        await key(choose);
        marker('River TV');
        expect(guide().description, contains('River TV · No listings'));
        expect(grid.traversalDescendants.length, stops);
        expect(tester.getRect(find.text('River TV')), label);
        expect(tester.getRect(find.text('Bay TV')), next);
        await capture('playing-focused');

        await key(choose);
        expect(find.byType(PlaybackOverlay), findsOneWidget);
        Future<void> back() async {
          if (tv) {
            await tester.binding.handlePopRoute();
          } else {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          }
          await tester.pumpAndSettle();
        }

        await back(); // Dismiss programme information first.
        expect(find.byType(PlaybackOverlay), findsOneWidget);
        await back();
        expect(find.byType(PlaybackOverlay), findsNothing);
        expect(grid.hasPrimaryFocus, isTrue);
        await key(LogicalKeyboardKey.arrowDown);
        expect(guide().description, contains('Bay TV · Coastal news'));
        marker('River TV');
        await capture('playing-browsing');
        await key(LogicalKeyboardKey.arrowRight);
        expect(guide().description, contains('Bay TV · No listings'));
        marker('River TV');
        await key(LogicalKeyboardKey.home);

        for (var i = 1; i < capacity; i++) {
          await key(LogicalKeyboardKey.arrowDown);
        }
        expect(find.text('River TV'), findsNothing);
        marker(null);
        for (var i = 0; i < capacity; i++) {
          await key(LogicalKeyboardKey.arrowUp);
        }
        marker('River TV');

        await tap('Other');
        expect(find.text('River TV'), findsOneWidget);
        marker(null);
        for (final group in ['Favourites', 'All visible', 'Local']) {
          await tap(group);
          marker('River TV');
        }
        expect(player.commands, ['open']);
        await key(LogicalKeyboardKey.arrowRight);
        await key(LogicalKeyboardKey.arrowDown);
        await key(choose);
        marker('Bay TV');
        expect(player.commands, ['open', 'stop', 'open']);
        player.stall();
        await tester.pumpAndSettle();
        marker(null);
        player.setPaused(false);
        await tester.pumpAndSettle();
        marker('Bay TV');
        final session = tester
            .widget<LiveBrowser>(find.byType(LiveBrowser))
            .session;
        session.stop();
        await tester.pumpAndSettle();
        marker(null);
        await key(choose);
        marker('Bay TV');
        player.interrupt(PlayerFailure.refused);
        await tester.pumpAndSettle();
        expect(find.byType(PlaybackOverlay), findsOneWidget);
        final behind = tester.widget<GcTimeline>(
          find.byType(GcTimeline, skipOffstage: false),
        );
        expect(behind.rows.any((row) => row.playing), isFalse);
        await tap('Exit playback');
        marker(null);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      },
    );
  }
}
