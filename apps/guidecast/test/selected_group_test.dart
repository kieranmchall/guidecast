import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Scrollable, Size;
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
    for (final kind in LibraryKind.values) {
      testWidgets('$platform ${kind.name} Left returns to the selected group', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final now = DateTime.utc(2026, 12, 17, 12);
        final live = kind == LibraryKind.live;
        final db = MemoryDatabase();
        for (final shelf in LibraryKind.values) {
          final tx = db.beginSection(shelf);
          if (shelf == kind) {
            tx.stage([
              for (var i = 1; i <= 80; i++) GroupRow('g$i', 'Group $i'),
              for (var i = 1; i <= 60; i++)
                ListingRow('$i', 'Item $i', groups: ['g17', 'g18']),
            ]);
          }
          tx.commit(success: now);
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
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: SignedInLibrary(
              now: () => now,
              video: (_) => const GcStatus(message: 'Synthetic preview'),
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
        await tester.tap(
          find.text(switch (kind) {
            LibraryKind.live => 'Live TV',
            LibraryKind.movies => 'Movies',
            LibraryKind.series => 'Series',
          }).first,
        );
        await tester.pumpAndSettle();

        final groups = find.byType(GcGroupsPane);
        final groupList = find
            .descendant(of: groups, matching: find.byType(Scrollable))
            .first;
        GcTimeline timeline() =>
            tester.widget<GcTimeline>(find.byType(GcTimeline));
        final device = tv ? 'android' : 'macos';
        bool focusedLabel(String value) {
          final context = FocusManager.instance.primaryFocus?.context;
          return context != null &&
              find
                  .descendant(
                    of: find.byWidget(context.widget),
                    matching: find.text(value),
                  )
                  .evaluate()
                  .isNotEmpty;
        }

        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: device);
          await tester.pumpAndSettle();
        }

        const down = LogicalKeyboardKey.arrowDown;
        const up = LogicalKeyboardKey.arrowUp;
        const left = LogicalKeyboardKey.arrowLeft;
        const right = LogicalKeyboardKey.arrowRight;
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        final first = find.text('Group 17');
        await tester.scrollUntilVisible(first, 200, scrollable: groupList);
        await tester.pumpAndSettle();
        // Put the active row well away from either viewport edge.
        final dy = tester.getCenter(groupList).dy - tester.getCenter(first).dy;
        await tester.drag(groupList, Offset(0, dy));
        await tester.pumpAndSettle();
        await tester.tap(first);
        await tester.pumpAndSettle();

        for (final group in [17, 18]) {
          final label = 'Group $group';
          final row = find.text(label);
          expect(focusedLabel(label), isTrue);
          expect(tester.widget<GcGroupsPane>(groups).selected, 'g$group');
          await key(right);
          if (live) {
            expect(timeline().focusNode.hasPrimaryFocus, isTrue);
            if (group == 17) await key(choose);
          }
          for (var i = 0; i < 4; i++) {
            await key(down);
          }
          String? poster;
          if (!live) {
            final card = FocusManager.instance.primaryFocus!;
            String? star() => FocusManager.instance.primaryFocus!.context!
                .findAncestorWidgetOfExactType<GcFavourite>()
                ?.title;
            await key(right);
            poster = star();
            expect(poster, isNotNull);
            await key(right);
            expect(FocusManager.instance.primaryFocus, isNot(same(card)));
            expect(star(), isNull);
            await key(left);
            // Flutter may first retrace the star in its traversal history.
            if (star() != null) {
              expect(star(), poster);
              await key(left);
            }
            expect(FocusManager.instance.primaryFocus, same(card));
          }
          final place = live ? timeline().description : null;
          final point = live ? null : tester.getTopLeft(find.text(poster!));
          final commands = [...player.commands];
          final requests = network.requests;
          if (group == 18) {
            await tester.drag(groupList, const Offset(0, -1500));
            await tester.pumpAndSettle();
            expect(row.hitTestable(), findsNothing);
          }
          final before = group == 17 ? tester.getTopLeft(row) : null;
          await key(left);
          expect(focusedLabel(label), isTrue);
          expect(row.hitTestable(), findsOneWidget);
          if (before != null) expect(tester.getTopLeft(row), before);
          if (live) {
            expect(timeline().description, place);
            expect(find.text('Synthetic preview'), findsOneWidget);
          } else {
            expect(tester.getTopLeft(find.text(poster!)), point);
          }
          expect(player.commands, commands);
          expect(network.requests, requests);
          expect(tester.widget<GcGroupsPane>(groups).selected, 'g$group');
          final directory = Platform.environment['GUIDECAST_EVIDENCE'];
          if (directory != null) {
            final shot = captureImage(tester.element(find.byType(GcApp)));
            await tester.runAsync(() async {
              final image = await shot;
              final bytes = await image.toByteData();
              image.dispose();
              await File('$directory/$platform-${kind.name}-$group.rgba')
                  .writeAsBytes(bytes!.buffer.asUint8List());
            });
          }
          await key(up);
          expect(focusedLabel('Group ${group - 1}'), isTrue);
          await key(down);
          expect(focusedLabel(label), isTrue);
          await key(down);
          expect(focusedLabel('Group ${group + 1}'), isTrue);
          expect(tester.widget<GcGroupsPane>(groups).selected, 'g$group');
          expect(player.commands, commands);
          expect(network.requests, requests);
          if (group == 17) await key(choose);
        }
      });
    }
  }
}
