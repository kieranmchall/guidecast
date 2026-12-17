import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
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

enum _Library { populated, partial, offline, restricted }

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
    for (final state in _Library.values) {
      testWidgets(
        '$platform ${state.name} search from Home and the rail is local',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = tv
              ? const Size(1280, 720)
              : const Size(1024, 768);
          addTearDown(tester.view.reset);
          final now = DateTime.utc(2026, 12, 17, 12);
          final saved = state == _Library.offline
              ? now.subtract(const Duration(days: 2))
              : now;
          final db = MemoryDatabase();
          for (final shelf in LibraryKind.values) {
            if (state == _Library.partial && shelf == LibraryKind.series)
              continue;
            db.beginSection(shelf)
              ..stage([
                GroupRow('1', 'Featured'),
                GroupRow('2', 'Protected'),
                ListingRow('1', 'Visible ${shelf.name}', groups: ['1']),
                if (state == _Library.restricted)
                  ListingRow('2', 'Hidden fixture', groups: ['2']),
              ])
              ..commit(success: saved);
            if (state == _Library.restricted)
              db.setProtected(LibraryKey(shelf, '2'), enabled: true);
          }
          db.beginGuide(GuideSource.provider)
            ..stage([
              GuideStation('a'),
              GuideInterval(
                'a',
                now,
                now.add(const Duration(hours: 1)),
                'Fixture',
              ),
            ])
            ..commit(now);
          final account = VaultAccount.generate();
          final vault = FakeVaultStore();
          final handle = vault.open(account);
          await handle.replace(
            ProviderCredentials(
              'https://provider.invalid',
              'fixture-user',
              'fixture-pass',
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
                video: (_) => const GcStatus(message: 'Synthetic'),
                openSession: () => GuidecastSession(
                  OriginPolicy(),
                  account: account,
                  databasePath: 'unused',
                  openVault: vault.open,
                  createPlayer: (_) => ScriptedPlayer(),
                  openDatabase: (_) => db,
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
          // Only the initial stale or unfinished import may contact the fake.
          final requests = network.requests;
          expect(
            requests,
            state == _Library.partial
                ? 1
                : state == _Library.offline
                ? 3
                : 0,
          );
          Future<void> choose(Finder target) async {
            await tester.ensureVisible(target);
            await tester.pumpAndSettle();
            await tester.tap(target);
            await tester.pumpAndSettle();
          }

          final shortcut = find.widgetWithText(GcTile, 'Find a title');
          for (final fromHome in [true, false]) {
            await choose(fromHome ? shortcut : find.byTooltip('Search'));
            expect(find.text('Search isn’t available yet.'), findsOneWidget);
            expect(find.textContaining('library is empty'), findsNothing);
            expect(find.textContaining('Hidden fixture'), findsNothing);
            expect(find.text('Refresh library'), findsNothing);
            final back = find.widgetWithText(GcButton, 'Back to Home');
            expect(tester.widget<GcButton>(back).focusNode!.hasFocus, isTrue);
            if (!fromHome && state == _Library.populated && Platform.isLinux) {
              await expectLater(
                find.byType(GcApp),
                matchesGoldenFile('goldens/search_$platform.png'),
              );
            }
            if (tv) {
              await tester.binding.handlePopRoute();
            } else {
              await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            }
            await tester.pumpAndSettle();
            expect(find.text('Explore'), findsOneWidget);
            if (fromHome)
              expect(
                tester.widget<GcTile>(shortcut).focusNode!.hasFocus,
                isTrue,
              );
            await choose(find.text('Movies').first);
            expect(find.text('Visible movies'), findsOneWidget);
            expect(find.textContaining('Hidden fixture'), findsNothing);
            expect(network.requests, requests);
          }
          await tester.pumpWidget(
            const GcApp(home: GcStatus(message: 'Closed')),
          );
          await tester.pumpAndSettle();
        },
      );
    }
  }
}
