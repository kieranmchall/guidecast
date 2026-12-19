import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart' show Offset, PointerScrollEvent;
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
      testWidgets('$platform ${kind.name} holds both vertical edges', (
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
              for (var i = 1; i <= 40; i++) GroupRow('g$i', 'Group $i'),
              // More than one local read window and a partial last row.
              for (var i = 1; i <= 22; i++)
                ListingRow('$i', 'Item $i', groups: ['g12']),
              ListingRow('23', 'Only item', groups: ['g13']),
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
                  FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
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
        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: device);
          await tester.pumpAndSettle();
        }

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

        const down = LogicalKeyboardKey.arrowDown;
        for (final single in [false, true]) {
          final group = single ? 13 : 12;
          final label = find.text('Group $group');
          await tester.scrollUntilVisible(label, 200, scrollable: groupList);
          await tester.pumpAndSettle();
          await tester.tap(label);
          await tester.pumpAndSettle();
          final first = single ? 'Only item' : 'Item 1';
          final last = single ? 'Only item' : 'Item 22';
          await key(LogicalKeyboardKey.arrowRight);
          if (live) {
            if (!single)
              await key(
                tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
              );
          } else {
            expect(focusedLabel(first), isTrue);
          }
          final groupOffset = tester.getTopLeft(label);
          final commands = [...player.commands];
          Future<void> checkBoundary(
            LogicalKeyboardKey direction,
            String expected,
          ) async {
            final item = find.text(expected).last;
            final focused = FocusManager.instance.primaryFocus!;
            final offset = tester.getTopLeft(item);
            void check() {
              expect(FocusManager.instance.primaryFocus, same(focused));
              expect(tester.widget<GcGroupsPane>(groups).selected, 'g$group');
              expect(tester.getTopLeft(label), groupOffset);
              expect(tester.getTopLeft(item), offset);
              expect(player.commands, commands);
              if (live) {
                expect(timeline().description, contains(expected));
                if (!single)
                  expect(find.text('Synthetic preview'), findsOneWidget);
              }
            }

            await key(direction);
            check();
            await tester.sendKeyDownEvent(direction, platform: device);
            for (var i = 0; i < 4; i++) {
              await tester.sendKeyRepeatEvent(direction, platform: device);
              await tester.pump();
            }
            await tester.sendKeyUpEvent(direction, platform: device);
            await tester.pumpAndSettle();
            check();
            final point = tester.getCenter(item);
            for (final delta in [160.0, 90.0, 48.0, 12.0]) {
              await tester.sendEventToBinding(
                PointerScrollEvent(
                  position: point,
                  scrollDelta: Offset(0, direction == down ? delta : -delta),
                ),
              );
              await tester.pump();
              check();
            }
            await tester.trackpadFlingFrom(
              point,
              Offset(0, direction == down ? -220 : 220),
              1800,
            );
            await tester.pump(const Duration(milliseconds: 16));
            check();
            await tester.pumpAndSettle();
            check();
          }

          await checkBoundary(LogicalKeyboardKey.arrowUp, first);
          // In both layouts the partial final row contains items 21 and 22.
          final leading = single ? first : 'Item 21';
          bool atEnd() =>
              live ? timeline().down == null : focusedLabel(leading);
          for (var i = 0; i < 22 && !atEnd(); i++) {
            await key(down);
          }
          expect(atEnd(), isTrue);
          if (live) {
            expect(timeline().description, contains(last));
            expect(timeline().focusNode.hasPrimaryFocus, isTrue);
          } else {
            if (!single) {
              // Down on the first card or its star must not jump sideways.
              await key(down);
              expect(focusedLabel(leading), isTrue);
              await key(LogicalKeyboardKey.arrowRight);
              final star = FocusManager.instance.primaryFocus;
              await key(down);
              expect(FocusManager.instance.primaryFocus, same(star));
              await key(LogicalKeyboardKey.arrowRight);
            }
            expect(focusedLabel(last), isTrue);
          }
          final focused = FocusManager.instance.primaryFocus!;
          await checkBoundary(down, last);
          if (!single) {
            final directory = Platform.environment['GUIDECAST_EVIDENCE'];
            if (directory != null) {
              final shot = captureImage(tester.element(find.byType(GcApp)));
              await tester.runAsync(() async {
                final image = await shot;
                final bytes = await image.toByteData();
                image.dispose();
                await File('$directory/$platform-${kind.name}.rgba')
                    .writeAsBytes(bytes!.buffer.asUint8List());
              });
            }
            await key(LogicalKeyboardKey.arrowUp);
            if (live) {
              expect(timeline().description, contains('Item 21'));
              expect(player.commands, ['open']);
            } else {
              expect(focused.hasPrimaryFocus, isFalse);
              final moved = FocusManager.instance.primaryFocus!.context!;
              expect(
                moved.findAncestorWidgetOfExactType<GcCollection>(),
                isNotNull,
              );
            }
            expect(tester.getTopLeft(label), groupOffset);
          }
          await key(LogicalKeyboardKey.escape);
          if (live) {
            expect(focusedLabel('Group $group'), isTrue);
          } else {
            expect(
              tester.widget<GcGroupsPane>(groups).back.hasPrimaryFocus,
              isTrue,
            );
          }
          // Returning from a poster now scrolls the shared list to All visible.
          final neighbour = find.text('Group ${live ? group + 2 : 2}');
          final beforeScroll = tester.getTopLeft(neighbour);
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: tester.getCenter(neighbour),
              scrollDelta: const Offset(0, 64),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.getTopLeft(neighbour).dy, lessThan(beforeScroll.dy));
        }
      });
    }
  }
}
