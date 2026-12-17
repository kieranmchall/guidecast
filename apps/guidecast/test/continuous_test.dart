import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size, Offset;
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
    testWidgets(
      '$platform continuous browsing keeps group and listing controls together',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final saved = DateTime.now().toUtc().subtract(
          const Duration(minutes: 10),
        );
        final now = saved;
        final db = MemoryDatabase();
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
            ..stage([
              for (var i = 1; i <= 60; i++)
                GroupRow('g$i', i == 1 ? 'Documentaries' : 'Group $i'),
              for (var i = 1; i <= 200; i++)
                ListingRow(
                  '$i',
                  '${kind == LibraryKind.live
                      ? "Channel"
                      : kind == LibraryKind.movies
                      ? "Movie"
                      : "Show"} $i',
                  groups: [i.isEven ? 'g1' : 'g2'],
                  guideId: i == 2 ? 'a' : null,
                ),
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
        final player = ScriptedPlayer();
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        Future<void> capture(String name) async {
          if (Platform.environment.containsKey("GUIDECAST_PREVIEW"))
            await expectLater(
              find.byType(GcApp),
              matchesGoldenFile('preview/${platform}_$name.png'),
            );
        }

        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: SignedInLibrary(
              continuous: true,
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

        for (final label in ['Live TV', 'Movies', 'Series']) {
          await tester.tap(find.byTooltip(label));
          await tester.pumpAndSettle();
          final name = label == 'Live TV'
              ? 'Channel'
              : label == 'Movies'
              ? 'Movie'
              : 'Show';
          expect(find.text('Documentaries'), findsOneWidget);
          expect(find.text('$name 1'), findsWidgets);
          expect(find.text('More groups'), findsNothing);
          await tester.tap(find.text('Documentaries'));
          await tester.pumpAndSettle();
          expect(find.text('$name 1'), findsNothing);
          expect(find.text('$name 2'), findsWidgets);
          await capture(name);
          if (label == 'Live TV') {
            expect(find.text('Evening news'), findsWidgets);
            await tester.tap(find.text('Channel 4').last);
            await tester.pumpAndSettle();
            expect(find.text('Synthetic picture'), findsOneWidget);
            expect(find.text('Documentaries'), findsOneWidget);
            await tester.tap(find.text('Channel 4').last);
            await tester.pumpAndSettle();
            expect(player.commands.where((c) => c == 'open'), hasLength(1));
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pumpAndSettle();
          }
          for (var n = 0; n < 3; n++) {
            await tester.dragFrom(
              const Offset(820, 550),
              const Offset(0, -450),
            );
            await tester.pumpAndSettle();
          }
          expect(
            find.textContaining(
              RegExp(
                '^$name (2[5-9]|[3-9][0-9]|[1-2][0-9][0-9])'
                r'$',
              ),
            ),
            findsWidgets,
          );
          await tester.drag(find.text('Group 5'), const Offset(0, -610));
          await tester.pumpAndSettle();
          expect(find.text('Group 14'), findsOneWidget);
        }
      },
    );
  }
}
