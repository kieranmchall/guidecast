import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent, Offset;
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size, Scrollable, FocusManager;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

Future<ByteData> font(String name) async {
  final file = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
  );
  return ByteData.sublistView(await file.readAsBytes());
}

/// A local, deterministic 16:9 video card. Moving focus must not replace
/// the subscription or require a new surface to show another frame.
final class _Preview implements GcVideoFeed {
  int subscriptions = 0;
  final stream =
      StreamController<
        ({Uint8List? rgba, int? textureId, int columns, int rows})?
      >.broadcast(sync: true);
  @override
  Stream<({Uint8List? rgba, int? textureId, int columns, int rows})?>
  get frames {
    subscriptions++;
    return stream.stream;
  }

  void send(int phase) {
    final rgba = Uint8List(320 * 180 * 4);
    for (var y = 0; y < 180; y++) {
      for (var x = 0; x < 320; x++) {
        final i = (y * 320 + x) * 4;
        rgba[i] = (x + phase) % 256;
        rgba[i + 1] = y;
        rgba[i + 2] = 185;
        rgba[i + 3] = 255;
      }
    }
    stream.add((textureId: null, columns: 320, rows: 180, rgba: rgba));
  }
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
      '$platform timeline follows focus across midnight and missing listings',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final saved = DateTime(2026, 12, 31, 23, 40).toUtc();
        var now = saved;
        final db = MemoryDatabase();
        final midnight = DateTime(2027).toUtc();
        DateTime at(int m) => midnight.add(Duration(minutes: m));
        db.beginGuide(GuideSource.provider)
          ..stage([
            for (final id in ['local', 'world', 'sport']) GuideStation(id),
            GuideInterval(
              'local',
              at(-150),
              at(0),
              'Coastal journeys',
              description: 'A small boat leaves the harbour before sunrise. The crew follows the coastline past a lighthouse and a colony of seals, then heads for the islands to meet families who still travel by water. The route ends at a village reached only at high tide.',
            ),
            GuideInterval('local', at(-240), at(-210), 'Earlier broadcast'),
            GuideInterval('local', at(0), at(45), 'Midnight stories'),
            GuideInterval('local', at(45), at(90), 'The night sky'),
            GuideInterval('world', at(-60), at(-30), 'World report'),
            GuideInterval('world', at(-30), at(15), 'The late edition'),
            GuideInterval('world', at(15), at(60), 'Across Europe'),
            GuideInterval('sport', at(-45), at(60), 'Winter games'),
            GuideInterval('sport', at(-15), at(0), 'Highlights'),
          ])
          ..commit(saved);
        db.beginSection(LibraryKind.live)
          ..stage([
            GroupRow('g', 'Freeview'),
            GroupRow('h', 'Other'),
            for (var i = 0; i < 35; i++) GroupRow('cat$i', 'Region $i'),
            ListingRow('1', 'Channel One', groups: ['g'], guideId: 'local'),
            ListingRow('2', 'World News', groups: ['g'], guideId: 'world'),
            ListingRow('3', 'Local Radio', groups: ['g']),
            ListingRow('4', 'Sport', groups: ['g'], guideId: 'sport'),
            ListingRow('5', 'Culture', groups: ['g']),
            ListingRow('6', 'Separate', groups: ['h']),
            for (var i = 0; i < 60; i++)
              ListingRow('station$i', 'Station $i', groups: ['cat10']),
          ])
          ..commit(success: saved);
        for (final kind in [LibraryKind.movies, LibraryKind.series]) {
          db.beginSection(kind).commit(success: saved);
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
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Future<void> capture(String name) async {
          if (Platform.isLinux)
            await expectLater(
              find.byType(GcApp),
              matchesGoldenFile('goldens/${platform}_$name.png'),
            );
        }

        bool groupFocused(String label) {
          final target = FocusManager.instance.primaryFocus?.context;
          return target != null &&
              find
                  .descendant(
                    of: find.byWidget(target.widget),
                    matching: find.text(label),
                  )
                  .hitTestable()
                  .evaluate()
                  .isNotEmpty;
        }

        Future<void> evidence(String name) async {
          final directory = Platform.environment['GUIDECAST_EVIDENCE'];
          if (directory == null) return;
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = await image.toByteData();
            image.dispose();
            await File('$directory/$platform-$name.rgba')
                .writeAsBytes(bytes!.buffer.asUint8List());
          });
        }

        final selections = <String>[];
        final preview = _Preview();
        addTearDown(preview.stream.close);
        Future<void> paint(int phase) async {
          await tester.runAsync(() async {
            preview.send(phase);
            // Let the platform decoder deliver the synthetic image outside
            // the widget test's fake clock. The golden checks the pixels.
            await Future<void>.delayed(const Duration(milliseconds: 120));
          });
          await tester.pumpAndSettle();
        }

        Future<void> focusNow() async {
          final grid = tester
              .widget<GcTimeline>(find.byType(GcTimeline))
              .focusNode;
          if (!grid.hasFocus) await key(LogicalKeyboardKey.arrowRight);
          expect(grid.hasFocus, isTrue);
          await key(LogicalKeyboardKey.home);
        }

        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: SignedInLibrary(
              now: () => now,
              livePreview: (_) => GcVideoPicture(feed: preview),
              onTune: (id, _) => selections.add(id),
              openSession: () => GuidecastSession(
                OriginPolicy(),
                account: account,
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
        Future<void> tap(String label) async {
          final item = find.text(label).first;
          await tester.ensureVisible(item);
          await tester.pumpAndSettle();
          await tester.tap(item);
          await tester.pumpAndSettle();
        }

        await tap('Live TV');
        for (final label in [
          'Earlier',
          'Today / Now',
          'Later',
          'Watch channel',
          'Programme details',
          'Refresh guide',
          'Guide updated',
        ]) {
          expect(find.textContaining(label), findsNothing);
        }
        await paint(0);
        final bound = preview.subscriptions;
        Future<void> wheel(String label, Offset delta) async {
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: tester.getCenter(find.text(label).first),
              scrollDelta: delta,
            ),
          );
          await tester.pumpAndSettle();
        }

        expect(find.text('More groups'), findsNothing);
        expect(find.text('Next page'), findsNothing);
        for (var i = 0; i < 13; i++) {
          await key(LogicalKeyboardKey.arrowDown);
        }
        await key(choose);
        int reportViewport({bool compact = false}) {
          final video = tester.getRect(find.byType(GcVideoPicture));
          final rows = tester.widget<GcTimeline>(find.byType(GcTimeline)).rows;
          final guide = tester.getRect(find.byType(GcTimeline));
          expect(video.width, greaterThan(184));
          expect(
            video.width,
            closeTo(
              compact
                  ? (tv ? 199.68 : 218.91)
                  : tv
                  ? 346.5
                  : 265.96,
              0.1,
            ),
          );
          final pane = tester.getRect(find.byType(GcGroupsPane));
          expect(pane.top, 0);
          expect(
            pane.bottomRight,
            (Offset.zero & tester.view.physicalSize).bottomRight,
          );
          expect(guide.top, greaterThanOrEqualTo(pane.top));
          expect(guide.right, closeTo(pane.right, .01));
          expect(
            guide.bottom,
            lessThanOrEqualTo(tester.view.physicalSize.height + 0.01),
          );
          expect(video.width / video.height, closeTo(16 / 9, 0.001));
          if (!compact) expect(rows.length, greaterThan(4));
          for (final row in rows) {
            final box = tester.getRect(find.text(row.label));
            expect(box.top, greaterThanOrEqualTo(guide.top));
            expect(
              box.bottom,
              lessThanOrEqualTo(tester.view.physicalSize.height),
            );
          }
          expect(preview.subscriptions, bound);
          return rows.length;
        }

        final capacity = reportViewport();
        expect(capacity, tv ? 6 : 10);
        expect(find.text('Station 0'), findsOneWidget);
        // Repeated selection must keep the same group, even across windows.
        await key(choose);
        expect(find.text('Station 0'), findsOneWidget);
        expect(find.text('Station 4'), findsOneWidget);
        for (var i = 0; i < 14; i++) {
          await wheel('No listings', const Offset(0, 40));
        }
        expect(find.text('Station 14'), findsOneWidget);
        expect(find.text('Station 0'), findsNothing);
        expect(find.text('Region 10'), findsOneWidget);
        expect(selections, isEmpty);
        // Scrolling another pane must leave the group actionable. Enter
        // the grid deliberately before inspecting its selected programme.
        expect(groupFocused('Region 10'), isTrue);
        await key(LogicalKeyboardKey.arrowRight);
        expect(
          tester
              .widget<GcTimeline>(find.byType(GcTimeline))
              .focusNode
              .hasPrimaryFocus,
          isTrue,
        );
        await paint(37);
        expect(reportViewport(), capacity);
        await capture('timeline_scroll');
        final size = tester.view.physicalSize;
        tester.view.physicalSize = Size(size.width, size.height + 240);
        await tester.pumpAndSettle();
        expect(reportViewport(), greaterThan(capacity));
        tester.view.physicalSize = const Size(860, 360);
        await tester.pumpAndSettle();
        expect(reportViewport(compact: true), 3);
        expect(
          tester
              .widget<GcTimeline>(find.byType(GcTimeline))
              .focusNode
              .hasPrimaryFocus,
          isTrue,
        );
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(reportViewport(), capacity);
        expect(find.textContaining('Station 14 ·'), findsOneWidget);
        // Scroll the selected group out of the lazy viewport, leaving the
        // grid on a channel without any listings.
        GcTimeline timeline() =>
            tester.widget<GcTimeline>(find.byType(GcTimeline));
        final place = timeline();
        expect(place.focusNode.hasPrimaryFocus, isTrue);
        await tester.drag(find.text('Region 10'), const Offset(0, -1350));
        await tester.pumpAndSettle();
        expect(find.text('Region 10').hitTestable(), findsNothing);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump(const Duration(milliseconds: 450));
        expect(timeline().start, place.start);
        expect(place.focusNode.hasPrimaryFocus, isTrue);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(groupFocused('Region 10'), isTrue);
        expect(timeline().description, place.description);
        expect(timeline().start, place.start);
        await evidence('groups');
        await key(LogicalKeyboardKey.arrowRight);
        expect(place.focusNode.hasPrimaryFocus, isTrue);
        expect(timeline().description, place.description);
        expect(timeline().start, place.start);
        await evidence('grid');
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        final earlier = timeline().start;
        expect(earlier, place.start);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump();
        final heldStart = timeline().start;
        expect(heldStart, place.start);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump(const Duration(seconds: 1));
        expect(place.focusNode.hasPrimaryFocus, isTrue);
        expect(timeline().start, heldStart);
        // A pointer can still scroll either way on this same empty row.
        await wheel('No listings', const Offset(40, 0));
        final future = timeline().start;
        expect(future.isAfter(place.now), isTrue);
        await wheel('No listings', const Offset(-40, 0));
        expect(timeline().start.isBefore(future), isTrue);
        expect(timeline().start.isBefore(place.now), isTrue);
        expect(timeline().end.isAfter(place.now), isTrue);
        expect(timeline().description, contains('Station 14'));
        expect(place.focusNode.hasPrimaryFocus, isTrue);
        expect(preview.subscriptions, bound);
        expect(selections, isEmpty);
        await key(LogicalKeyboardKey.home);
        await tester.scrollUntilVisible(
          find.text('Freeview'),
          -240,
          scrollable: find
              .descendant(
                of: find.byType(GcGroupsPane),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Station 14'), findsOneWidget);
        expect(find.text('Freeview'), findsOneWidget);
        await tap('Freeview');
        await tap('Coastal journeys');
        expect(selections, ['1']);
        selections.clear();
        expect(
          tester.widget<GcTimeline>(find.byType(GcTimeline)).focusNode.hasFocus,
          isTrue,
        );
        expect(
          find.textContaining('Channel One · Coastal journeys'),
          findsOneWidget,
        );
        expect(
          find.textContaining('2026-12-31 21:30 – 2027-01-01 00:00'),
          findsOneWidget,
        );
        expect(find.textContaining('A small boat'), findsOneWidget);
        await capture('timeline');
        // Reach the earliest programme through an empty interval, then
        // remain there while held and after release.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
        // Several repeats can run before Flutter paints another frame.
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(timeline().description, contains('Earlier broadcast'));
        final limit = timeline().start;
        await tester.pump(const Duration(seconds: 2));
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(timeline().start, limit);
        expect(timeline().focusNode.hasPrimaryFocus, isTrue);
        expect(selections, isEmpty);
        await key(LogicalKeyboardKey.home);
        await key(LogicalKeyboardKey.keyI);
        expect(preview.subscriptions, bound);
        expect(find.byType(GcVideoPicture), findsOneWidget);
        expect(
          tester
              .widget<GcTimeline>(find.byType(GcTimeline))
              .focusNode
              .canRequestFocus,
          isFalse,
        );
        await key(LogicalKeyboardKey.arrowRight);
        expect(selections, isEmpty);
        expect(find.textContaining('A small boat'), findsOneWidget);
        expect(find.text('Close'), findsOneWidget);
        await key(LogicalKeyboardKey.escape);
        expect(find.text('Close'), findsNothing);
        expect(selections, isEmpty);
        // No frame between the directional input and confirmation.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await key(choose);
        expect(selections, isEmpty);
        expect(
          find.textContaining('Midnight stories · 2027-01-01'),
          findsWidgets,
        );
        expect(find.text('Close'), findsOneWidget);
        expect(find.textContaining('Playback requires'), findsNothing);
        await key(choose);
        await key(LogicalKeyboardKey.arrowDown);
        expect(
          find.textContaining('World News · The late edition'),
          findsOneWidget,
        );
        expect(
          find.textContaining('2026-12-31 23:30 – 2027-01-01 00:15'),
          findsOneWidget,
        );
        await key(LogicalKeyboardKey.arrowDown);
        expect(
          find.textContaining('Local Radio · No listings'),
          findsOneWidget,
        );
        expect(preview.subscriptions, bound);
        await capture('timeline_gap');
        if (tv) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        } else {
          await key(LogicalKeyboardKey.escape);
        }
        expect(groupFocused('Freeview'), isTrue);
        await focusNow();
        expect(
          find.textContaining('Local Radio · No listings · 2026-12-31'),
          findsOneWidget,
        );
        expect(selections, isEmpty);
        await key(choose);
        expect(selections, ['3']);
        await key(LogicalKeyboardKey.arrowDown);
        await key(LogicalKeyboardKey.arrowDown);
        expect(find.textContaining('Culture · No listings'), findsOneWidget);
        expect(find.text('Separate'), findsNothing);
        await focusNow();
        expect(
          find.textContaining('Culture · No listings · 2026-12-31'),
          findsOneWidget,
        );
        await tap('Across Europe');
        expect(
          find.textContaining('World News · Across Europe'),
          findsOneWidget,
        );
        expect(selections, ['3']);
        // Both pointer and Enter/OK must preserve the displayed intent if
        // the selected future show starts between clock ticks.
        for (final pointer in [true, false]) {
          now = saved;
          await focusNow();
          await key(LogicalKeyboardKey.arrowRight);
          expect(
            find.textContaining('World News · Across Europe'),
            findsOneWidget,
          );
          now = at(15);
          if (pointer) {
            await tap('Across Europe');
          } else {
            await key(choose);
          }
          expect(selections, ['3']);
          expect(find.text('Close'), findsOneWidget);
          await key(choose);
        }
        now = saved;
        await focusNow();
        now = at(16);
        await key(choose);
        expect(find.text('Programme details'), findsWidgets);
        expect(find.text('Close'), findsOneWidget);
        expect(selections, ['3']);
        await key(choose);
        await focusNow();
        await tap('Across Europe');
        expect(selections, ['3', '2']);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(groupFocused('Freeview'), isTrue);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Explore'), findsOneWidget);
        now = at(305);
        await tap('Live TV');
        final reopened = tester.widget<GcTimeline>(find.byType(GcTimeline));
        expect(reopened.start.isBefore(now), isTrue);
        expect(reopened.end.isAfter(now), isTrue);
        expect(find.textContaining('World News · No listings'), findsOneWidget);
        await focusNow();
        await key(choose);
        expect(selections, ['3', '2', '2']);
        await tester.tap(find.text('No listings').at(1));
        await tester.pumpAndSettle();
        expect(selections, ['3', '2', '2', '2']);
        now = at(5);
        await focusNow();
        final stale = tester
            .widget<GcTimeline>(find.byType(GcTimeline))
            .activate;
        await key(LogicalKeyboardKey.arrowRight);
        await tap('Across Europe');
        expect(find.text('Close'), findsOneWidget);
        expect(
          find.textContaining('World News · Across Europe'),
          findsOneWidget,
        );
        await paint(75);
        await capture('timeline_details');
        final keyGroup = LibraryKey(LibraryKind.live, 'g');
        db.setProtected(keyGroup, enabled: true);
        stale();
        await tester.pumpAndSettle();
        expect(find.text('Freeview'), findsOneWidget);
        expect(find.text('Close'), findsNothing);
        expect(find.textContaining('World News'), findsNothing);
        expect(find.textContaining('Across Europe'), findsNothing);
        expect(find.textContaining('Channel One'), findsNothing);
        expect(find.textContaining('Midnight stories'), findsNothing);
        expect(find.byType(GcTimeline), findsNothing);
        expect(selections, ['3', '2', '2', '2']);
        await tester.scrollUntilVisible(
          find.text('All visible'),
          -240,
          scrollable: find
              .descendant(
                of: find.byType(GcGroupsPane),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tap('All visible');
        await focusNow();
        expect(find.text('Separate'), findsOneWidget);
        final oldAction = tester
            .widget<GcTimeline>(find.byType(GcTimeline))
            .activate;
        final held = await tester.startGesture(
          tester.getCenter(find.text('No listings').first),
        );
        await tester.pump();
        db.setProtected(LibraryKey(LibraryKind.live, 'h'), enabled: true);
        await tester.pumpAndSettle();
        expect(find.text('Separate'), findsNothing);
        expect(find.text('Station 0'), findsOneWidget);
        await held.up();
        await tester.pumpAndSettle();
        oldAction();
        await tester.pumpAndSettle();
        expect(selections, ['3', '2', '2', '2']);
        await key(choose);
        expect(selections, ['3', '2', '2', '2', 'station0']);
        await tester.tap(find.byTooltip('Home'));
        await tester.pumpAndSettle();
        expect(find.byType(GcTimeline), findsNothing);
        expect(find.text('Explore'), findsOneWidget);
        // A remount loses the selected row's element. Rebuild around its
        // provider index even when the saved scroll offset is elsewhere.
        db.beginSection(LibraryKind.live)
          ..stage([
            for (var i = 0; i < 80; i++) GroupRow('area$i', 'Area $i'),
            ListingRow('last', 'Distant station', groups: ['area65']),
          ])
          ..commit(success: now);
        await tester.pumpAndSettle();
        await tap('Live TV');
        await tester.scrollUntilVisible(
          find.text('Area 65'),
          350,
          scrollable: find
              .descendant(
                of: find.byType(GcGroupsPane),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tap('Area 65');
        await tester.drag(find.text('Area 65'), const Offset(0, 5000));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Home'));
        await tester.pumpAndSettle();
        await tap('Live TV');
        expect(find.text('Area 65'), findsNothing);
        expect(find.text('Distant station'), findsOneWidget);
        await focusNow();
        await key(LogicalKeyboardKey.arrowLeft);
        expect(groupFocused('Area 65'), isTrue);
        await key(LogicalKeyboardKey.arrowRight);
        expect(timeline().focusNode.hasPrimaryFocus, isTrue);
        expect(find.text('Distant station'), findsOneWidget);
        expect(selections, ['3', '2', '2', '2', 'station0']);
        expect(network.requests, 0);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      },
    );
  }
}
