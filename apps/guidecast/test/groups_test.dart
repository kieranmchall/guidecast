import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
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
            GroupRow('Regional', 'Regional'),
            ListingRow('41', 'Harbour TV', groups: ['Regional'], guideId: 'a'),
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
            now: () => now,
            surface: (_) => const GcStatus(message: 'Synthetic picture'),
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
      Future<void> tap(String label) async {
        final item = find.text(label).first;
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

      await tap('Movies');
      await tap('Travel');
      expect(find.text('Travel film'), findsOneWidget);
      expect(find.text('Drama film'), findsNothing);
      await tap('Manage groups');
      await key(LogicalKeyboardKey.arrowUp);
      expect(focused('Travel'), isTrue);
      await key(choose);
      expect(focused('Hide group'), isTrue);
      await key(LogicalKeyboardKey.arrowRight);
      expect(focused('Move up'), isTrue);
      await key(choose);
      expect(db.groups(LibraryPage(movie)).first.id, 'Travel');
      expect(focused('Hide group'), isTrue);
      await key(choose);
      expect(focused('Restore group'), isTrue);
      await capture('groups_editor');
      await tap('Done');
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
      await tap('Manage groups');
      await tap('Travel · Hidden');
      await tap('Restore group');
      await tap('Reset provider order');
      await tap('Cancel');
      expect(db.groups(LibraryPage(movie)).first.id, 'Travel');
      await tap('Reset provider order');
      await tap('Reset groups');
      expect(db.groups(LibraryPage(movie)).first.id, 'Nature');
      await tap('Done');
      await tap('All visible');
      expect(find.text('Travel film'), findsOneWidget);
      publish(['A', 'B', 'C', 'D', 'E', 'F', 'G']);
      await tester.pumpAndSettle();
      await tap('More groups');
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
      await tap('Home');
      expect(find.textContaining('Movies · 6 saved'), findsOneWidget);
      await tap('Live TV');
      expect(find.text('Regional'), findsOneWidget);
      expect(focused('Back to Home'), isTrue);
      await key(LogicalKeyboardKey.arrowDown);
      if (focused('All visible')) await key(LogicalKeyboardKey.arrowRight);
      if (focused('Drama')) await key(LogicalKeyboardKey.arrowRight);
      expect(focused('Regional'), isTrue);
      await key(choose);
      expect(find.text('Other'), findsNothing);
      expect(find.textContaining('Evening news'), findsOneWidget);
      await key(LogicalKeyboardKey.arrowDown);
      expect(focused('Manage groups'), isTrue);
      await key(LogicalKeyboardKey.arrowDown);
      expect(focused('Harbour TV'), isTrue);
      expect(player.commands, isEmpty);
      await capture('live_group');
      await key(choose);
      expect(find.text('Playing live'), findsOneWidget);
      expect(find.text('Synthetic picture'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(player.commands.last, 'stop');
      expect(focused('Back to Home'), isTrue);
      expect(find.text('Harbour TV'), findsOneWidget);
      expect(find.text('Other'), findsNothing);
      expect(network.requests, 0);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
    });
  }
}
