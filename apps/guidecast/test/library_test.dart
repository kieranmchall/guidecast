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
      '$platform restored library, section focus and connection explanation',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final db = MemoryDatabase();
        db.beginSection(LibraryKind.live).commit();
        db.beginSection(LibraryKind.movies)
          ..stage([
            ListingRow('12', 'Tide Pools', year: '2026', rating: '8.2'),
            ListingRow('8', 'Night Train', year: '2024', rating: '7.8'),
            ListingRow('4', 'City Lights', year: '1931'),
            ListingRow('1', 'City Lights'),
          ])
          ..commit();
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
        expect(find.textContaining('Movies · 4 saved'), findsOneWidget);
        expect(find.textContaining('Series · Open to retry'), findsOneWidget);
        await capture('home');
        await press(LogicalKeyboardKey.arrowRight);
        await press(LogicalKeyboardKey.arrowRight);
        await press(choose);
        expect(find.text('City Lights'), findsNWidgets(2));
        await press(LogicalKeyboardKey.arrowDown);
        final opener = FocusManager.instance.primaryFocus!;
        await capture('list');
        await press(choose);
        expect(
          find.textContaining('Playback requires a connection'),
          findsOneWidget,
        );
        await capture('offline');
        await press(choose);
        expect(FocusManager.instance.primaryFocus, same(opener));
        await tester.tap(find.text('Live TV').first);
        await tester.pumpAndSettle();
        expect(find.textContaining('no Live TV listings'), findsOneWidget);
        await tester.tap(find.text('Series').first);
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
