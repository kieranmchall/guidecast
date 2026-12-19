import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show FocusManager, Size, Scrollable, ValueKey;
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
      '$platform live guide restores focus and handles relock and rejection',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final now = DateTime.utc(2026, 12, 5, 19, 30);
        final db = MemoryDatabase();
        final player = ScriptedPlayer();
        final key = LibraryKey(LibraryKind.live, 'news');
        db.beginGuide(GuideSource.provider)
          ..stage([
            GuideStation('coast'),
            GuideInterval(
              'coast',
              now,
              now.add(const Duration(hours: 1)),
              'Coastal news',
            ),
          ])
          ..commit(now);
        db.beginSection(LibraryKind.live)
          ..stage([
            GroupRow('news', 'Local news'),
            GroupRow('other', 'Other'),
            ListingRow('1', 'Coast', groups: ['news'], guideId: 'coast'),
            ListingRow('2', 'Harbour', groups: ['news']),
            ListingRow('3', 'Elsewhere', groups: ['other']),
          ])
          ..commit(success: now);
        for (final kind in [LibraryKind.movies, LibraryKind.series]) {
          db.beginSection(kind).commit(success: now);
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
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: SignedInLibrary(
              now: () => now,
              video: (_) => const GcStatus(message: 'Synthetic live frame'),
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
        Future<void> tap(String text) async {
          await tester.tap(find.text(text).first);
          await tester.pumpAndSettle();
        }

        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        final select = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        await tap('Live TV');
        await tap('Local news');
        expect(find.text('Elsewhere'), findsNothing);
        await press(LogicalKeyboardKey.arrowRight);
        await press(LogicalKeyboardKey.arrowDown);
        final timeline = find.byType(GcTimeline);
        final before = tester.widget<GcTimeline>(timeline);
        expect(before.description, contains('Harbour'));
        expect(before.focusNode.hasFocus, isTrue);
        expect(player.commands, isEmpty);
        await press(select);
        expect(player.commands, ['open']);
        expect(find.text('Synthetic live frame'), findsOneWidget);
        expect(find.byType(GcVideoSlot), findsNothing);
        await press(select);
        expect(find.byType(GcVideoSlot), findsOneWidget);
        expect(find.textContaining('1280 × 720'), findsOneWidget);
        expect(player.commands, ['open']);
        await press(select);
        expect(find.text('Exit playback'), findsOneWidget);
        await press(LogicalKeyboardKey.escape);
        expect(player.commands, ['open']);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(GcVideoSlot), findsNothing);
        expect(find.text('Synthetic live frame'), findsOneWidget);
        expect(player.commands, ['open']);
        final restored = tester.widget<GcTimeline>(timeline);
        expect(restored.description, before.description);
        expect(restored.focusNode, same(before.focusNode));
        expect(restored.focusNode.hasFocus, isTrue);
        // While the single session is in preview, returning to the selected
        // group and re-entering the guide must keep that session intact.
        for (final native in [false, true]) {
          if (native) {
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
          } else {
            await press(LogicalKeyboardKey.escape);
          }
          expect(restored.focusNode.hasFocus, isFalse);
          expect(find.text('Synthetic live frame'), findsOneWidget);
          expect(player.commands, ['open']);
          await press(LogicalKeyboardKey.arrowRight);
          expect(restored.focusNode.hasPrimaryFocus, isTrue);
          expect(
            tester.widget<GcTimeline>(timeline).description,
            before.description,
          );
          expect(player.commands, ['open']);
        }
        await press(LogicalKeyboardKey.arrowUp);
        expect(player.commands, ['open']);
        await tap('Coastal news');
        expect(player.commands, ['open', 'stop', 'open']);
        expect(find.byType(GcVideoSlot), findsNothing);
        await tap('Coastal news');
        expect(find.byType(GcVideoSlot), findsOneWidget);
        expect(player.commands, ['open', 'stop', 'open']);
        db.setProtected(key, enabled: true);
        await tester.pumpAndSettle();
        expect(player.commands, ['open', 'stop', 'open', 'stop']);
        expect(find.textContaining('Stream refused'), findsOneWidget);
        expect(find.textContaining('Harbour'), findsNothing);
        expect(find.textContaining('Coast'), findsNothing);
        await press(LogicalKeyboardKey.escape);
        db.setProtected(key, enabled: false);
        await tester.pumpAndSettle();
        await tap('Local news');
        await press(LogicalKeyboardKey.arrowRight);
        await press(select);
        player.interrupt(PlayerFailure.authentication);
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsNothing);
        await tap('Account settings');
        expect(find.text('Provider account'), findsOneWidget);
        expect(find.text('Synthetic live frame'), findsNothing);
        expect(player.commands.where((s) => s == 'open'), hasLength(3));
        expect(network.requests, 0);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      },
    );
    testWidgets('$platform reorder, hide, refresh, restore and reset groups', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final saved = DateTime.utc(2026, 12, 5, 19, 30);
      final now = saved;
      final db = MemoryDatabase();
      final player = ScriptedPlayer();
      db.beginGuide(GuideSource.provider)
        ..stage([
          GuideStation('a'),
          GuideInterval(
            'a',
            saved,
            saved.add(const Duration(hours: 1)),
            'Evening news',
          ),
        ])
        ..commit(saved);
      const movie = LibraryKind.movies;
      void publish(List<String> ids) {
        db.beginSection(movie)
          ..stage([
            for (final id in ids) GroupRow(id, id),
            for (final id in ids)
              ListingRow('item$id', '$id film', groups: [id]),
          ])
          ..commit(success: saved);
      }

      publish(['Drama', 'Travel', 'Wildlife']);
      for (final kind in [LibraryKind.live, LibraryKind.series]) {
        db.beginSection(kind)
          ..stage([
            GroupRow('Drama', 'Drama'),
            ListingRow('item', 'Other', groups: ['Drama']),
            if (kind == LibraryKind.live) ...[
              GroupRow('Regional', 'Regional'),
              ListingRow(
                '41',
                'Harbour TV',
                groups: ['Regional'],
                guideId: 'a',
              ),
            ],
          ])
          ..commit(success: saved);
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
      final choose = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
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

      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: SignedInLibrary(
            video: (_) => const GcStatus(message: 'Synthetic picture'),
            now: () => now,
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
      Future<void> tap(String label) async {
        final item = find.byTooltip(label).evaluate().isNotEmpty
            ? find.byTooltip(label).first
            : find.text(label).first;
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      bool focused(String label) {
        final focus = FocusManager.instance.primaryFocus?.context;
        return focus != null &&
            find
                .descendant(
                  of: find.byWidget(focus.widget),
                  matching: find.text(label),
                )
                .evaluate()
                .isNotEmpty;
      }

      Future<void> manage() async {
        expect(find.text('Manage groups'), findsNothing);
        await tap('Settings');
        expect(focused('Manage groups'), isTrue);
        await tap('Manage groups');
        expect(focused('Live TV'), isTrue);
        await tap('Movies');
        expect(find.text('Manage Movies'), findsOneWidget);
      }

      Future<void> done() async {
        await tap('Done');
        expect(focused('Movies'), isTrue);
        await key(LogicalKeyboardKey.escape);
        expect(focused('Manage groups'), isTrue);
        await tap('Movies');
      }

      await tap('Movies');
      await tap('Travel');
      expect(find.text('Travel film'), findsOneWidget);
      expect(find.text('Drama film'), findsNothing);
      await manage();
      await key(LogicalKeyboardKey.arrowRight);
      expect(focused('Hide group'), isTrue);
      await key(LogicalKeyboardKey.arrowDown);
      expect(focused('Move up'), isTrue);
      await key(choose);
      expect(db.groups(LibraryPage(movie)).first.id, 'Travel');
      expect(focused('Hide group'), isTrue);
      await key(choose);
      expect(focused('Restore group'), isTrue);
      await capture('groups_editor');
      await done();
      expect(find.text('Travel'), findsNothing);
      expect(find.text('Travel film'), findsNothing);
      expect(find.text('Drama film'), findsOneWidget);
      publish(['Nature', 'Wildlife', 'Drama', 'Travel']);
      await tester.pumpAndSettle();
      expect(db.groups(LibraryPage(movie)).map((g) => g.id), [
        'Drama',
        'Wildlife',
        'Nature',
      ]);
      await key(LogicalKeyboardKey.arrowUp);
      expect(focused('Favourites'), isTrue);
      await key(LogicalKeyboardKey.arrowUp);
      await capture('groups_browse');
      expect(focused('Nature'), isTrue);
      await key(choose);
      expect(find.text('Nature film'), findsOneWidget);
      publish(['Wildlife', 'Travel', 'Drama']);
      await tester.pumpAndSettle();
      expect(focused('Wildlife'), isTrue);
      expect(find.text('Wildlife film'), findsOneWidget);
      publish(['Nature', 'Wildlife', 'Drama', 'Travel']);
      await tester.pumpAndSettle();
      await manage();
      expect(find.text('Hidden'), findsOneWidget);
      await tap('Travel');
      await tap('Restore group');
      await tap('Reset provider order');
      await tap('Cancel');
      expect(db.groups(LibraryPage(movie)).first.id, 'Travel');
      await tap('Reset provider order');
      await tap('Reset groups');
      expect(db.groups(LibraryPage(movie)).first.id, 'Nature');
      await done();
      await tap('All visible');
      expect(find.text('Travel film'), findsOneWidget);
      publish(['A', 'B', 'C', 'D', 'E', 'F', 'G']);
      await tester.pumpAndSettle();
      expect(find.text('More groups'), findsNothing);
      for (var step = 0; step < 20 && !focused('G'); step++) {
        await key(LogicalKeyboardKey.tab);
      }
      expect(focused('G'), isTrue);
      await key(choose);
      expect(find.text('G film'), findsOneWidget);
      publish(['A', 'B', 'C', 'D', 'E', 'F']);
      await tester.pumpAndSettle();
      expect(find.text('F film'), findsOneWidget);
      expect(focused('F'), isTrue);
      await tap('Settings');
      expect(find.textContaining('Movies · 6 saved'), findsOneWidget);
      await tap('Movies');
      publish([for (int i = 1; i <= 75; i++) 'Station$i']);
      await tester.pumpAndSettle();
      await manage();
      await tester.scrollUntilVisible(
        find.text('Station75'),
        350,
        maxScrolls: 35,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('editable-groups')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tap('Station75');
      await key(LogicalKeyboardKey.arrowRight);
      await key(choose);
      expect(find.text('Hidden'), findsOneWidget);
      await tap('Move up');
      await key(LogicalKeyboardKey.arrowLeft);
      await capture('groups_long');
      await done();
      await manage();
      expect(find.text('Station75').hitTestable(), findsOneWidget);
      expect(find.text('Hidden').hitTestable(), findsOneWidget);
      expect(find.text('Restore group'), findsOneWidget);
      await tap('Restore group');
      expect(db.groups(LibraryPage(movie, offset: 73)).first.id, 'Station75');
      await done();
      await tap('Settings');
      expect(find.textContaining('Movies · 75 saved'), findsOneWidget);
      await tap('Live TV');
      await tap('Regional');
      expect(find.text('Other'), findsNothing);
      expect(find.textContaining('Evening news'), findsWidgets);
      await key(LogicalKeyboardKey.arrowRight);
      expect(
        tester.widget<GcTimeline>(find.byType(GcTimeline)).focusNode.hasFocus,
        isTrue,
      );
      expect(player.commands, isEmpty);
      await capture('live_group');
      await key(choose);
      expect(find.text('Synthetic picture'), findsOneWidget);
      expect(player.commands, ['open']);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(focused('Regional'), isTrue);
      expect(player.commands, ['open']);
      expect(find.text('Synthetic picture'), findsOneWidget);
      // A second Back from the group list still stops its preview.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(player.commands, ['open', 'stop']);
      expect(focused('Regional'), isTrue);
      await key(LogicalKeyboardKey.arrowRight);
      expect(
        tester.widget<GcTimeline>(find.byType(GcTimeline)).focusNode.hasFocus,
        isTrue,
      );
      expect(find.text('Harbour TV'), findsOneWidget);
      expect(find.text('Other'), findsNothing);
      await key(choose);
      expect(find.text('Synthetic picture'), findsOneWidget);
      await tap('Home');
      expect(find.text('Explore'), findsOneWidget);
      expect(player.commands, ['open', 'stop', 'open', 'stop']);
      expect(network.requests, 0);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
    });
  }
}
