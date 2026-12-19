import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/account.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:guidecast/main.dart' show GuidecastRoot;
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

  testWidgets(
    'offline startup reopens the saved SQLite library before any tune',
    (tester) async {
      final home = Directory.systemTemp.createTempSync('guidecast_reopen_');
      addTearDown(() => home.deleteSync(recursive: true));
      final store = FakeVaultStore();
      final network = FakeNetworkTransport(
        (_, _) => throw NetworkFailure.offline,
      );
      NetworkClient connect(OriginPolicy policy) =>
          ScopedNetworkClient(network, policy, NetworkLimits(maxRetries: 0));
      final seed = AccountHost(home, openVault: store.open, connect: connect);
      final library = VaultAccount.generate();
      final vault = store.open(seed.account);
      await vault.replace(
        ProviderCredentials(
          'https://provider.invalid',
          'synthetic',
          'synthetic',
          library: library,
        ),
      );
      vault.close();
      seed.close();
      final now = DateTime.utc(2026, 12, 5, 19, 30);
      String path(String id) => '${home.path}/$id.sqlite';
      final db = openLocalDatabase(path(library.id));
      for (final kind in LibraryKind.values) {
        db.beginSection(kind)
          ..stage([ListingRow('42', 'Saved channel', guideId: 'saved')])
          ..commit(success: now);
      }
      db.beginGuide(GuideSource.provider)
        ..stage([
          GuideStation('saved'),
          GuideInterval(
            'saved',
            now,
            now.add(const Duration(hours: 1)),
            'Saved programme',
          ),
        ])
        ..commit(now);
      db.close();

      final host = AccountHost(home, openVault: store.open, connect: connect);
      final player = ScriptedPlayer();
      await tester.pumpWidget(
        GcApp(
          home: GuidecastRoot(
            signIn: host.signIn,
            onClose: host.close,
            now: () => now,
            openSession: () => GuidecastSession(
              host.activePolicy,
              account: host.account,
              databasePath: path(host.libraryId),
              createPlayer: (_) => player,
              openVault: store.open,
              connect: connect,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(host.account.id, seed.account.id);
      expect(host.libraryId, library.id);
      expect(find.text('Explore'), findsOneWidget);
      await tester.tap(find.text('Live TV').first);
      await tester.pumpAndSettle();
      expect(find.text('Saved channel'), findsOneWidget);
      expect(find.textContaining('Saved programme'), findsWidgets);
      expect(player.commands, isEmpty);
      expect(network.requests, 0);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      final reopened = openLocalDatabase(path(library.id));
      addTearDown(reopened.close);
      expect(
        reopened.containsListing(LibraryKey(LibraryKind.live, '42')),
        isTrue,
      );
      expect(reopened.resetPending, isFalse);
    },
  );

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform manual and resumed refresh keep saved listings usable',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final saved = DateTime.utc(2026, 12, 5, 19, 30);
        var now = saved;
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
        for (final kind in LibraryKind.values) {
          db.beginSection(kind)
            ..stage([ListingRow('9', 'Saved programme', guideId: 'a')])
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
        expect(network.requests, 0);
        expect(find.text('Refresh library'), findsNothing);
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Updated 2026-12-05 19:30 UTC'),
          findsOneWidget,
        );
        await key(LogicalKeyboardKey.arrowDown);
        await capture('refresh');
        await key(choose);
        expect(network.requests, 3);
        expect(find.textContaining('Provider unreachable'), findsOneWidget);
        for (final section in ['Live TV', 'Movies', 'Series']) {
          expect(find.text('Retry $section'), findsOneWidget);
        }
        await tester.ensureVisible(find.text('Refresh library'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Refresh library'));
        await tester.pumpAndSettle();
        expect(network.requests, 6);
        await key(LogicalKeyboardKey.escape);
        await tester.tap(find.text('Live TV').first);
        await tester.pumpAndSettle();
        expect(find.text('Saved programme'), findsOneWidget);
        expect(find.textContaining('Showing saved listings'), findsOneWidget);
        expect(find.text('Evening news'), findsOneWidget);
        Future<void> tap(String label) async {
          final item = find.text(label);
          await tester.ensureVisible(item);
          await tester.pumpAndSettle();
          await tester.tap(item);
          await tester.pumpAndSettle();
        }

        await tester.ensureVisible(find.text('Retry Live TV'));
        await tester.pumpAndSettle();
        await capture('warning');
        await tap('Retry Live TV');
        expect(network.requests, 7);
        tester
            .widget<GcTimeline>(find.byType(GcTimeline))
            .focusNode
            .requestFocus();
        await tester.pumpAndSettle();
        await key(LogicalKeyboardKey.home);
        await capture('guide');
        final focus = FocusManager.instance.primaryFocus;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        now = now.add(const Duration(days: 1));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(network.requests, 11);
        expect(db.lastSuccess(LibraryKind.live), saved);
        expect(FocusManager.instance.primaryFocus, same(focus));
        tester
            .widget<GcTimeline>(find.byType(GcTimeline))
            .focusNode
            .requestFocus();
        await tester.pumpAndSettle();
        await key(LogicalKeyboardKey.home);
        await key(choose);
        expect(find.text('Synthetic picture'), findsOneWidget);
        expect(player.commands, ['open']);
        final groups = tester.widget<GcGroupsPane>(find.byType(GcGroupsPane));
        await key(LogicalKeyboardKey.escape);
        expect(groups.back.hasPrimaryFocus, isTrue);
        expect(player.commands, ['open']);
        expect(find.text('Synthetic picture'), findsOneWidget);
        await key(LogicalKeyboardKey.escape);
        expect(player.commands, ['open', 'stop']);
        expect(groups.back.hasPrimaryFocus, isTrue);
        await key(LogicalKeyboardKey.arrowRight);
        expect(
          tester.widget<GcTimeline>(find.byType(GcTimeline)).focusNode.hasFocus,
          isTrue,
        );
        expect(find.text('Refresh guide'), findsNothing);
        await tester.ensureVisible(find.textContaining('Guide unavailable'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Guide unavailable'), findsOneWidget);
        await capture('guide_error');
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pump(const Duration(days: 2));
        expect(network.requests, 11);
      },
    );

    testWidgets(
      '$platform restored library, section focus and connection explanation',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final db = MemoryDatabase();
        final saved = DateTime.utc(2026, 12, 5, 19, 30);
        db.beginSection(LibraryKind.live).commit(success: saved);
        db.beginSection(LibraryKind.movies)
          ..stage([
            ListingRow('12', 'Tide Pools', year: '2026', rating: '8.2'),
            ListingRow('8', 'Night Train', year: '2024', rating: '7.8'),
            ListingRow('4', 'City Lights', year: '1931'),
            ListingRow('1', 'City Lights'),
          ])
          ..commit(success: saved);
        final account = VaultAccount.generate();
        final vault = FakeVaultStore();
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Future<void> capture(String frame) async {
          if (Platform.isLinux) {
            await expectLater(
              find.byType(GcApp),
              matchesGoldenFile('goldens/${platform}_$frame.png'),
            );
          }
        }

        var opens = 0;
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: SignedInLibrary(
              now: () => saved,
              openSession: () {
                if (++opens == 1) throw DatabaseFailure.storage;
                return GuidecastSession(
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
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Try again'), findsOneWidget);
        await press(choose);
        expect(find.text('Refresh library'), findsNothing);
        await capture('home');
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Movies · 4 saved'), findsOneWidget);
        expect(
          find.textContaining(
            'Series · Reading your saved login failed. Login missing. Check your account in Settings. (LI301)',
          ),
          findsOneWidget,
        );
        expect(find.text('Retry Series'), findsOneWidget);
        await press(LogicalKeyboardKey.escape);
        await press(LogicalKeyboardKey.arrowRight);
        await press(LogicalKeyboardKey.arrowRight);
        await press(choose);
        expect(find.text('City Lights'), findsNWidgets(2));
        await press(LogicalKeyboardKey.arrowRight);
        final opener = FocusManager.instance.primaryFocus!;
        await capture('list');
        await press(choose);
        expect(find.textContaining('Couldn’t update details'), findsOneWidget);
        expect(find.text('Close'), findsNothing);
        expect(find.text('Refresh details'), findsNothing);
        expect(find.text('Play'), findsNothing);
        expect(
          find.descendant(
            of: find.byWidget(
              FocusManager.instance.primaryFocus!.context!.widget,
            ),
            matching: find.text('Retry details'),
          ),
          findsOneWidget,
        );
        await capture('offline');
        if (tv) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        } else {
          await press(LogicalKeyboardKey.escape);
        }
        expect(find.text('Retry details'), findsNothing);
        expect(FocusManager.instance.primaryFocus, same(opener));
        await tester.tap(find.byTooltip('Live TV'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('No visible Live TV listings'),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip('Series'));
        await tester.pumpAndSettle();
        expect(find.text('Retry Series'), findsOneWidget);
        expect(network.requests, 0);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        expect(network.closed, isTrue);
        expect(
          () => db.count(LibraryKind.live),
          throwsA(DatabaseFailure.closed),
        );
      },
    );
  }
}
