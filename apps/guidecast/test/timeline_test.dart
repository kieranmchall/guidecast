import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent, Offset;
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size, ValueKey, Scrollable;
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
            GuideInterval('local', at(-150), at(0), 'Coastal journeys'),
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

        final selections = <String>[];
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: SignedInLibrary(
              now: () => now,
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
        Future<void> wheel(String label, double dy) async {
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: tester.getCenter(find.text(label).first),
              scrollDelta: Offset(0, dy),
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
        expect(find.text('Station 0'), findsOneWidget);
        // Repeated selection must keep the same group, even across windows.
        await key(choose);
        expect(find.text('Station 0'), findsOneWidget);
        expect(find.text('Station 4'), findsNothing);
        for (var i = 0; i < 14; i++) {
          await wheel('No listings', 40);
        }
        expect(find.text('Station 14'), findsOneWidget);
        expect(find.text('Station 0'), findsNothing);
        expect(find.text('Region 10'), findsOneWidget);
        expect(selections, isEmpty);
        await capture('timeline_scroll');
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
        await capture('timeline');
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
        await capture('timeline_gap');
        if (tv) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        } else {
          await key(LogicalKeyboardKey.escape);
        }
        expect(
          tester
              .widget<GcButton>(find.byKey(const ValueKey('now')))
              .focusNode!
              .hasFocus,
          isTrue,
        );
        await key(choose);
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
        await tap('Today / Now');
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
          await tap('Today / Now');
          await tap('Later');
          expect(find.text('Programme details'), findsOneWidget);
          now = at(15);
          if (pointer) {
            await tap('Programme details');
          } else {
            await key(choose);
          }
          expect(selections, ['3']);
          expect(find.text('Close'), findsOneWidget);
          await key(choose);
        }
        now = saved;
        await tap('Today / Now');
        now = at(16);
        await key(choose);
        expect(find.text('Programme details'), findsWidgets);
        expect(find.text('Close'), findsOneWidget);
        expect(selections, ['3']);
        await key(choose);
        await tap('Today / Now');
        await tap('Watch channel');
        expect(selections, ['3', '2']);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        if (tester
            .widget<GcButton>(find.byKey(const ValueKey('now')))
            .focusNode!
            .hasFocus) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        expect(
          tester.widget<GcGroupsPane>(find.byType(GcGroupsPane)).back.hasFocus,
          isTrue,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Explore'), findsOneWidget);
        now = at(305);
        await tap('Live TV');
        final reopened = tester.widget<GcTimeline>(find.byType(GcTimeline));
        expect(reopened.start.isBefore(now), isTrue);
        expect(reopened.end.isAfter(now), isTrue);
        expect(find.textContaining('World News · No listings'), findsOneWidget);
        await tap('Today / Now');
        await key(choose);
        expect(selections, ['3', '2', '2']);
        await tap('No listings');
        expect(selections, ['3', '2', '2', '2']);
        now = at(5);
        await tap('Today / Now');
        final stale = tester
            .widget<GcTimeline>(find.byType(GcTimeline))
            .activate;
        await tap('Later');
        await tap('Programme details');
        expect(find.text('Close'), findsOneWidget);
        expect(
          find.textContaining('World News · Across Europe'),
          findsOneWidget,
        );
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
        await tap('All visible');
        await tap('Today / Now');
        expect(find.text('Separate'), findsOneWidget);
        final oldAction = tester
            .widget<GcTimeline>(find.byType(GcTimeline))
            .activate;
        final held = await tester.startGesture(
          tester.getCenter(
            tv ? find.text('Watch channel') : find.text('No listings').first,
          ),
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
        expect(network.requests, 0);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      },
    );
  }
}
