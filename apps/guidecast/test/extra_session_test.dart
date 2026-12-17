import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  for (final cancel in [true, false]) {
    testWidgets(
      'settings removal drains protected storage before closing, interrupted=$cancel',
      (tester) async {
        final now = DateTime.utc(2026);
        final db = MemoryDatabase();
        final account = VaultAccount.generate();
        final store = FakeVaultStore();
        final handle = store.open(account);
        const address = 'https://guide.invalid/synthetic';
        await handle.replace(GuideAddress(address));
        for (final kind in LibraryKind.values) {
          final tx = db.beginSection(kind);
          if (kind == LibraryKind.live) {
            tx.stage([
              ListingRow('1', 'First', guideId: 'a'),
              ListingRow('2', 'Second', guideId: 'b'),
            ]);
          }
          tx.commit(success: now);
        }
        for (final source in GuideSource.values) {
          final id = source == GuideSource.provider ? 'a' : 'b';
          db.beginGuide(source)
            ..stage([
              GuideStation(id),
              GuideInterval(
                id,
                now,
                now.add(const Duration(hours: 1)),
                source == GuideSource.provider
                    ? 'Local report'
                    : 'Second report',
              ),
            ])
            ..commit(now);
        }
        final network = FakeNetworkTransport(
          (_, _) => throw NetworkFailure.offline,
        );
        await tester.pumpWidget(
          GcApp(
            home: SignedInLibrary(
              now: () => now,
              openSession: () => GuidecastSession(
                OriginPolicy(),
                account: account,
                databasePath: 'unused',
                openDatabase: (_) => db,
                openVault: (_) => handle,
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

        await tap('Live TV');
        expect(find.textContaining('Local report'), findsOneWidget);
        expect(find.textContaining('Second report'), findsOneWidget);
        await tap('Settings');
        expect(find.byType(GcPasswordField), findsOneWidget);
        expect(find.textContaining('synthetic'), findsNothing);
        await tap('Remove extra guide');
        final ack = Completer<void>();
        var dispatched = false;
        store.afterMutation = () {
          store.afterMutation = null;
          dispatched = true;
          return ack.future;
        };
        await tester.tap(find.text('Remove guide'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(dispatched, isTrue);
        Future<void> leave() =>
            tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        if (cancel) await leave();
        expect(db.guideSuccess(GuideSource.extra), now);
        await expectLater(
          handle.read(VaultKey.guide),
          throwsA(VaultFailure.missing),
        );
        ack.complete();
        await tester.pumpAndSettle();
        if (!cancel) {
          expect(find.textContaining('provider matches only'), findsOneWidget);
          expect(db.guideSuccess(GuideSource.extra), isNull);
          await tap('Live TV');
          expect(find.textContaining('Local report'), findsOneWidget);
          expect(find.textContaining('Second report'), findsNothing);
          await leave();
          await tester.pump();
        }
        await expectLater(
          handle.read(VaultKey.guide),
          throwsA(VaultFailure.closed),
        );
        final reopened = store.open(account);
        if (cancel) {
          expect((await reopened.read(VaultKey.guide)).url == address, isTrue);
        } else {
          await expectLater(
            reopened.read(VaultKey.guide),
            throwsA(VaultFailure.missing),
          );
        }
        reopened.close();
        expect(network.requests, 0);
      },
    );
  }
}
