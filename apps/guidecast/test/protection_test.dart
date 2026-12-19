import 'dart:io';
import 'dart:typed_data';

import 'package:account_application/account_application.dart';
import 'package:account_data/account_data.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/main.dart' show GuidecastRoot;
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
      '$platform locked groups, focus, expiry and destructive recovery',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        var now = DateTime.utc(2026, 12, 5, 19, 30);
        final db = MemoryDatabase();
        for (final kind in LibraryKind.values) {
          db.beginSection(kind)
            ..stage([
              GroupRow('a', 'Drama'),
              GroupRow('b', 'Travel'),
              ListingRow(
                '1',
                kind == LibraryKind.movies
                    ? 'Private programme'
                    : 'Other listing',
                groups: ['a'],
              ),
              ListingRow('2', 'Public programme', groups: ['b']),
            ])
            ..commit(success: now);
        }
        const movies = LibraryKind.movies;
        final group = LibraryKey(movies, 'a');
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
        await handle.replace(GuideAddress('https://guide.invalid/synthetic'));
        final accounts = XtreamAccounts(
          handle,
          (_) => throw NetworkFailure.offline,
          now: () => now,
        );
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GuidecastRoot(
              signIn: SignIn(accounts),
              now: () => now,
              onClose: handle.close,
              openSession: () => GuidecastSession(
                OriginPolicy(),
                account: account,
                databasePath: 'unused',
                openDatabase: (_) => db,
                openVault: vault.open,
                connect: (policy) => ScopedNetworkClient(
                  FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
                  policy,
                  NetworkLimits(maxRetries: 0),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String label) async {
          final f = find.byTooltip(label).evaluate().isNotEmpty
              ? find.byTooltip(label)
              : find.text(label).last;
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          await tester.tap(f);
          await tester.pumpAndSettle();
        }

        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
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

        Future<void> capture(String name) async {
          if (Platform.isLinux)
            await expectLater(
              find.byType(GcApp),
              matchesGoldenFile('goldens/${platform}_pin_$name.png'),
            );
        }

        Future<void> fill(String value, {bool second = false}) async {
          final fields = find.byType(GcPasswordField);
          await tester.enterText(second ? fields.last : fields.first, value);
          await tester.pump();
        }

        Future<void> submit(String label) async {
          await tap(label);
          for (
            var i = 0;
            i < 300 &&
                find.text('Checking secure storage…').evaluate().isNotEmpty;
            i++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 100)),
            );
            await tester.pumpAndSettle();
          }
          expect(find.text('Checking secure storage…'), findsNothing);
        }

        await tap('Settings');
        await tap('Manage groups');
        await tap('Movies');
        await tap('Drama');
        await tap('Protect group');
        expect(find.text('New PIN'), findsOneWidget);
        await fill('0444');
        await fill('0445', second: true);
        await tap('Set PIN');
        expect(find.text('The new PINs do not match.'), findsOneWidget);
        expect(db.groupAccess(group), GroupAccess.normal);
        await fill('0444');
        await fill('0444', second: true);
        await submit('Set PIN');
        await fill('0444');
        await submit('Protect group');
        expect(db.groupAccess(group), GroupAccess.locked);
        expect(find.text('Remove protection'), findsOneWidget);
        await tap('Done');
        expect(focused('Movies'), isTrue);
        await key(LogicalKeyboardKey.escape);
        expect(focused('Manage groups'), isTrue);
        await tap('Movies');
        expect(find.text('Private programme'), findsNothing);
        expect(find.text('Public programme'), findsOneWidget);
        await key(LogicalKeyboardKey.arrowDown);
        expect(focused('Drama'), isTrue);
        await capture('locked');
        await key(tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter);
        expect(find.text('Current PIN'), findsOneWidget);
        await capture('challenge');
        await fill('0555');
        await submit('Unlock group');
        expect(find.textContaining('Incorrect PIN'), findsOneWidget);
        expect(db.groupAccess(group), GroupAccess.locked);
        await fill('0444');
        await submit('Unlock group');
        expect(find.text('Private programme'), findsOneWidget);
        expect(find.text('Public programme'), findsNothing);
        expect(focused('All visible'), isTrue);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        now = now.add(const Duration(minutes: 5));
        if (tv) await tester.pump(const Duration(minutes: 5));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(find.text('Private programme'), findsNothing);
        await tester.pumpAndSettle();
        expect(db.groupAccess(group), GroupAccess.locked);

        // Simulate a write failure with a grant still in memory. Never
        // expose the unlocked library while waiting for the user to retry.
        db.unlockGroup(group);
        db.failRelock = true;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        now = now.add(const Duration(minutes: 5));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(db.groupAccess(group), GroupAccess.unlocked);
        expect(find.text('Library locked'), findsOneWidget);
        expect(
          find.textContaining('Check free space and access to local storage'),
          findsOneWidget,
        );
        expect(find.textContaining('(AC2615)'), findsOneWidget);
        expect(find.text('Private programme'), findsNothing);
        expect(focused('Retry locking groups'), isTrue);
        const folder = String.fromEnvironment('GUIDECAST_EVIDENCE');
        if (folder.isNotEmpty) {
          final pending = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await pending;
            final data = await image.toByteData();
            image.dispose();
            await File('$folder/$platform-relock.rgba')
                .writeAsBytes(data!.buffer.asUint8List());
          });
        }
        db.failRelock = false;
        await key(tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter);
        expect(db.groupAccess(group), GroupAccess.locked);
        expect(find.text('Library locked'), findsNothing);
        expect(find.text('Private programme'), findsNothing);
        await tap('Movies');
        expect(find.text('Private programme'), findsNothing);
        await tap('Travel');
        expect(find.text('Public programme'), findsOneWidget);
        await tap('Settings');
        await tap('Forgot PIN');
        expect(
          find.textContaining(
            'permanently deletes your login, subtitle session',
          ),
          findsOneWidget,
        );
        await capture('reset');
        await key(tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter);
        expect(db.count(movies), 2);
        expect(await accounts.restore(), isTrue);
        expect(db.hasProtection, isTrue);
        await tap('Forgot PIN');
        vault.failure = VaultFailure.denied;
        await tap('Erase all data');
        expect(db.resetPending, isTrue);
        expect(db.count(movies), isNull);
        expect(find.text('Retry reset'), findsOneWidget);
        vault.failure = null;
        await tap('Retry reset');
        expect(find.text('Sign in to Guidecast'), findsOneWidget);
        expect(await accounts.restore(), isFalse);
        await expectLater(
          handle.read(VaultKey.guide),
          throwsA(VaultFailure.missing),
        );
        await expectLater(
          handle.read(VaultKey.verifier),
          throwsA(VaultFailure.missing),
        );
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}
