import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Offset, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:navigation_presentation/navigation_presentation.dart';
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
    testWidgets(
      '$platform no search binding retains the unavailable fallback',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GuidecastNavigation(
              movies: (back) => GcButton(
                focusNode: back,
                label: 'Local movies',
                onPressed: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(GcNavigationItem, 'Search'));
        await tester.pumpAndSettle();
        if (tv) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        }
        await tester.pumpAndSettle();
        await tester.tap(find.text('Movies').first);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Search'));
        await tester.pumpAndSettle();
        expect(find.text('Search isn’t available yet.'), findsOneWidget);
        final back = find.widgetWithText(GcButton, 'Back to Home');
        expect(tester.widget<GcButton>(back).focusNode!.hasFocus, isTrue);
        if (Platform.isLinux) {
          await expectLater(
            find.byType(GcApp),
            matchesGoldenFile('goldens/search_$platform.png'),
          );
        }
      },
    );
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
                ListingRow(
                  '1',
                  'Visible ${shelf.name}',
                  groups: ['1'],
                  guideId: 'a',
                  summary: 'Saved ${shelf.name}',
                ),
                if (state == _Library.offline && shelf == LibraryKind.movies)
                  for (var i = 2; i <= 8; i++)
                    ListingRow(
                      '$i',
                      'Visible movie $i',
                      groups: ['1'],
                      summary: 'Saved title $i',
                    ),
                if (state == _Library.restricted)
                  ListingRow('2', 'Hidden fixture', groups: ['2']),
              ])
              ..commit(success: saved);
            if (state == _Library.restricted)
              db.setProtected(LibraryKey(shelf, '2'), enabled: true);
          }
          // The hidden non-favourite is absent from ordinary Live TV. Search
          // still reaches its explicit preview when no membership is locked.
          if (state == _Library.offline) {
            db.changeGroup(LibraryKey(LibraryKind.live, '1'), GroupChange.hide);
            expect(
              db.containsListing(LibraryKey(LibraryKind.live, '1')),
              isFalse,
            );
          }
          void publish() {
            db.beginGuide(GuideSource.provider)
              ..stage([
                GuideStation('a'),
                GuideInterval(
                  'a',
                  now,
                  now.add(const Duration(hours: 1)),
                  'Current fixture',
                ),
                // The local window can stop before the desired row. Exercise
                // many short slots and duplicate overlaps on different hosts.
                if (state == _Library.offline)
                  for (var i = 0; i < 105; i++)
                    GuideInterval(
                      'a',
                      now.add(Duration(minutes: 220, seconds: tv ? 0 : i)),
                      now.add(
                        Duration(
                          minutes: tv ? 310 : 220,
                          seconds: tv ? 0 : i + 1,
                        ),
                      ),
                      'Earlier fixture',
                    ),
                GuideInterval(
                  'a',
                  now.add(const Duration(hours: 4)),
                  now.add(const Duration(hours: 5)),
                  'Visible future',
                ),
              ])
              ..commit(now);
          }

          publish();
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
          final player = ScriptedPlayer();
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
                  createPlayer: (_) => player,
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
          // Before a series is selected, only an initial stale or unfinished
          // import may contact the fake.
          var requests = network.requests;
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

          final searchMenu = find.widgetWithText(GcNavigationItem, 'Search');
          for (final fromHome in [true, false]) {
            final before = player.commands.length;
            await choose(fromHome ? searchMenu : find.byTooltip('Search'));
            final field = find.byType(GcTextField);
            expect(
              tester.widget<GcTextField>(field).focusNode!.hasFocus,
              isTrue,
            );
            expect(find.textContaining('Type a title'), findsOneWidget);
            expect(find.textContaining('library is empty'), findsNothing);
            expect(find.textContaining('Hidden fixture'), findsNothing);
            expect(find.text('Refresh library'), findsNothing);
            await tester.enterText(field, 'ViSiBle');
            await tester.pumpAndSettle();
            expect(find.text('Visible live'), findsOneWidget);
            if (state == _Library.offline) {
              Future<void> goBack(String label) async {
                if (tv) {
                  await tester.binding.handlePopRoute();
                } else {
                  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
                }
                await tester.pumpAndSettle();
                expect(find.text('ViSiBle'), findsOneWidget);
                final focus = FocusManager.instance.primaryFocus!.context!;
                expect(
                  find.descendant(
                    of: find.byWidget(focus.widget),
                    matching: find.text(label),
                  ),
                  findsOneWidget,
                  reason: label,
                );
              }

              if (fromHome) {
                await choose(find.text('Visible future'));
                final group = LibraryKey(LibraryKind.live, '1');
                db.setProtected(group, enabled: true);
                await tester.pumpAndSettle();
                expect(find.byType(GcTimeline), findsNothing);
                expect(find.text('Visible future'), findsNothing);
                expect(find.text('Visible live'), findsNothing);
                await choose(find.widgetWithText(GcButton, 'Back to Search'));
                expect(
                  tester.widget<GcTextField>(field).focusNode!.hasFocus,
                  isTrue,
                );
                db.setProtected(group, enabled: false);
                await tester.pumpAndSettle();
              }
              for (final name in ['Visible future', 'Visible live']) {
                await choose(find.text(name));
                final grid = tester.widget<GcTimeline>(find.byType(GcTimeline));
                expect(grid.rows.single.label, 'Visible live');
                expect(
                  grid.description,
                  contains(
                    name == 'Visible live'
                        ? 'Current fixture'
                        : 'Visible future',
                  ),
                );
                expect(grid.focusNode.hasPrimaryFocus, isTrue);
                expect(player.commands.length, before);
                if (name == 'Visible live') {
                  await tester.sendKeyEvent(
                    tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
                  );
                  await tester.pumpAndSettle();
                  expect(player.commands.skip(before), ['open']);
                  expect(find.text('Synthetic'), findsOneWidget);
                }
                await goBack(name);
                expect(find.byType(GcTimeline), findsNothing);
              }
              for (final type in ['movies', 'series']) {
                await choose(find.text('Visible $type'));
                expect(find.text('Saved $type'), findsOneWidget);
                if (type == 'series') {
                  requests++;
                  expect(find.text('Couldn’t load episodes.'), findsOneWidget);
                  expect(find.text('Retry episodes'), findsOneWidget);
                }
                expect(network.requests, requests);
                await goBack('Visible $type');
              }
              expect(find.text('More results'), findsNothing);
              final row = find.widgetWithText(GcResultRow, 'Visible movies');
              await tester.ensureVisible(row);
              await tester.pumpAndSettle();
              await tester.drag(row, const Offset(-650, 0));
              await tester.pumpAndSettle();
              await choose(find.text('Visible movie 8'));
              expect(find.text('Saved title 8'), findsOneWidget);
              publish();
              await tester.pumpAndSettle();
              await goBack('Visible movie 8');
              expect(find.text('Previous results'), findsNothing);
              expect(player.commands.skip(before), ['open', 'stop']);
              expect(network.requests, requests);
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
                tester
                    .widget<GcNavigationItem>(
                      find.widgetWithText(GcNavigationItem, 'Home'),
                    )
                    .focusNode!
                    .hasPrimaryFocus,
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
