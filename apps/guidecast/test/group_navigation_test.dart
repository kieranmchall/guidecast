import 'dart:io';
import 'dart:typed_data';

import 'package:account_application/account_application.dart';
import 'package:account_data/account_data.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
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

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform Settings edits unvisited libraries and groups alone wrap',
      (tester) async {
        final size = tv ? const Size(1280, 720) : const Size(1024, 768);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final now = DateTime.utc(2026, 12, 17, 12);
        final db = MemoryDatabase();
        db.beginGuide(GuideSource.provider)
          ..stage([
            GuideStation('s'),
            GuideInterval(
              's',
              now,
              now.add(const Duration(hours: 1)),
              'Sample programme',
            ),
          ])
          ..commit(now);
        const libraries = {
          LibraryKind.live: 'Live TV',
          LibraryKind.movies: 'Movies',
          LibraryKind.series: 'Series',
        };
        void publish(LibraryKind kind, int count) {
          db.beginSection(kind)
            ..stage([
              for (var i = 0; i <= count; i++)
                GroupRow('g$i', '${kind.name} $i'),
              ListingRow('item', 'Sample', groups: ['g1']),
            ])
            ..commit(success: now);
        }

        for (final kind in libraries.keys) {
          publish(kind, 96);
        }
        final player = ScriptedPlayer();
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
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
              editor: EditAccount(accounts),
              now: () => now,
              onClose: handle.close,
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
        final device = tv ? 'android' : 'macos';
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        const down = LogicalKeyboardKey.arrowDown;
        const up = LogicalKeyboardKey.arrowUp;
        const left = LogicalKeyboardKey.arrowLeft;
        const right = LogicalKeyboardKey.arrowRight;
        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: device);
          await tester.pumpAndSettle();
        }

        Future<void> back() async {
          if (tv) {
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
          } else {
            await key(LogicalKeyboardKey.escape);
          }
        }

        void focused(String label) {
          final focus = FocusManager.instance.primaryFocus!;
          expect(
            find.descendant(
              of: find.byWidget(focus.context!.widget),
              matching: find.text(label),
            ),
            findsOneWidget,
            reason: 'Expected focus on $label',
          );
          expect(find.text(label).hitTestable(), findsOneWidget);
        }

        Future<void> returnToSettingsTabAndReenter() async {
          await tester.sendKeyDownEvent(up, platform: device);
          await tester.pumpAndSettle();
          // Hold through the longest (stacked) layout and past the first row.
          for (var i = 0; i < 13; i++) {
            await tester.sendKeyRepeatEvent(up, platform: device);
            await tester.pumpAndSettle();
          }
          focused('Manage groups');
          await tester.sendKeyUpEvent(up, platform: device);
          await tester.pumpAndSettle();
          focused('Manage groups');

          await key(up);
          final tab = find.widgetWithText(GcNavigationItem, 'Settings');
          expect(
            tester.widget<GcNavigationItem>(tab).focusNode!.hasPrimaryFocus,
            isTrue,
          );
          expect(tab.hitTestable(), findsOneWidget);
          await key(down);
          focused('Manage groups');
        }

        Future<void> capture(String name) async {
          final dir = Platform.environment['GUIDECAST_EVIDENCE'];
          if (dir == null) return;
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = await image.toByteData();
            image.dispose();
            await File('$dir/$platform-$name.rgba.gz')
                .writeAsBytes(gzip.encode(bytes!.buffer.asUint8List()));
          });
        }

        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        focused('Manage groups');
        final controls = find.text('Library and navigation');
        final login = find.text('Provider login');
        expect(tester.getTopLeft(login).dy, tester.getTopLeft(controls).dy);
        expect(
          tester.getTopLeft(login).dx,
          greaterThan(tester.getTopRight(controls).dx),
        );
        await capture('settings');
        await key(right);
        focused('Edit login');
        await key(down);
        focused('Sign out');
        await key(down);
        focused('OpenSubtitles account');
        await capture('settings-subtitles');
        await key(down);
        expect(
          tester
              .widget<GcPasswordField>(find.byType(GcPasswordField))
              .focusNode!
              .hasPrimaryFocus,
          isTrue,
        );
        await key(down);
        focused('Add guide');
        await key(down);
        focused('Back to Home');
        await key(down);
        focused('Back to Home');
        await key(left);
        await returnToSettingsTabAndReenter();
        await key(choose);
        focused('Live TV');
        await capture('chooser');
        for (final entry in libraries.entries) {
          final kind = entry.key;
          final title = entry.value;
          if (kind != LibraryKind.live) await key(right);
          focused(title);
          await key(choose);
          expect(find.text('Manage $title'), findsOneWidget);
          expect(find.text('Editing ${kind.name} 0'), findsOneWidget);
          expect(find.text('Favourites'), findsNothing);
          await key(up);
          expect(find.text('Editing ${kind.name} 0'), findsOneWidget);
          await key(right);
          focused('Hide group');
          await key(choose);
          focused('Restore group');
          expect(db.groups(LibraryPage(kind)).first.id, 'g1');
          await capture('editor-${kind.name}');
          await back();
          focused(title);
        }
        await back();
        focused('Manage groups');
        tester.view.physicalSize = const Size(430, 600);
        tester.platformDispatcher.textScaleFactorTestValue = 1.4;
        await tester.pumpAndSettle();
        focused('Manage groups');
        expect(
          tester.getTopLeft(login).dy,
          greaterThan(tester.getBottomLeft(controls).dy),
        );
        await capture('settings-narrow');
        for (final label in [
          'Refresh library',
          'Control hints off',
          'Check full screen',
          'Reset navigation',
          'Set or change PIN',
          'Lock all groups',
          'Forgot PIN',
          'Edit login',
          'Sign out',
          'OpenSubtitles account',
        ]) {
          await key(down);
          focused(label);
        }
        await key(down);
        await key(down);
        focused('Add guide');
        await key(down);
        focused('Back to Home');
        await returnToSettingsTabAndReenter();
        await key(choose);
        await key(down);
        focused('Movies');
        await key(choose);
        await key(right);
        focused('Restore group');
        await capture('editor-narrow');
        await back();
        focused('Movies');
        await back();
        focused('Manage groups');
        tester.view.physicalSize = size;
        tester.platformDispatcher.textScaleFactorTestValue = 1;
        await tester.pumpAndSettle();
        for (final entry in libraries.entries) {
          final kind = entry.key;
          final title = entry.value;
          await tester.tap(
            kind == LibraryKind.live ? find.text(title) : find.byTooltip(title),
          );
          await tester.pumpAndSettle();
          final pane = find.byType(GcGroupsPane);
          void check(String label) {
            focused(label);
            expect(tester.widget<GcGroupsPane>(pane).selected, isNull);
            expect(player.commands, isEmpty);
            expect(network.requests, 0);
          }

          expect(find.text('Manage groups'), findsNothing);
          expect(find.text('${kind.name} 0'), findsNothing);
          check('All visible');
          await key(down);
          check('${kind.name} 1');
          await key(up);
          await key(up);
          check('Favourites');
          await key(up);
          check('${kind.name} 96');
          expect(find.text('All visible').hitTestable(), findsNothing);
          expect(find.text('${kind.name} 95').hitTestable(), findsOneWidget);
          await capture('wrap-${kind.name}');
          await key(down);
          check('Favourites');
          await tester.sendKeyDownEvent(up, platform: device);
          for (var i = 0; i < 3; i++) {
            await tester.sendKeyRepeatEvent(up, platform: device);
            await tester.pump();
          }
          await tester.sendKeyUpEvent(up, platform: device);
          await tester.pumpAndSettle();
          check('${kind.name} 93');
          for (var i = 94; i <= 96; i++) {
            await key(down);
            check('${kind.name} $i');
          }
          publish(kind, 97);
          await tester.pumpAndSettle();
          await key(down);
          check('${kind.name} 97');
          publish(kind, 2);
          await tester.pumpAndSettle();
          check('All visible');
          await key(up);
          await key(up);
          check('${kind.name} 2');
          await tester.sendKeyDownEvent(down, platform: device);
          await tester.sendKeyRepeatEvent(down, platform: device);
          await tester.sendKeyUpEvent(down, platform: device);
          await tester.pumpAndSettle();
          check('All visible');
          // A locked edge can be focused. Only activation may ask for a PIN.
          db.setProtected(LibraryKey(kind, 'g2'), enabled: true);
          await tester.pumpAndSettle();
          await key(up);
          await key(up);
          check('${kind.name} 2');
          expect(find.text('Current PIN'), findsNothing);
          await key(choose);
          expect(find.text('Current PIN'), findsOneWidget);
          await back();
          focused('All visible');
          expect(db.groupAccess(LibraryKey(kind, 'g2')), GroupAccess.locked);
        }
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Exit')));
      },
    );
  }
}
