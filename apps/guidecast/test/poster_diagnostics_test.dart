import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:catalogue_presentation/catalogue_presentation.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show FocusManager, FocusNode, Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/local_poster.dart';
import 'package:library_domain/home.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';

import 'home_fixture.dart';
import 'poster_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHomeFonts);

  test('every poster explanation includes the stage code and recovery', () {
    expect(posterArtwork(null), isNull);
    for (final stage in PosterStage.values) {
      for (final cause in PosterCause.values) {
        final result = PosterResult.failed(stage, cause);
        final message = posterArtwork(result)!.explainFailure!();
        expect(message, contains('(${cause.code(stage)})'));
        expect(
          message,
          contains(
            RegExp(
              'Refresh|Try again|Check your connection|Reopen|Sign in|Allow access|Unlock|Contact your provider|Ask your provider',
            ),
          ),
        );
        expect(
          message,
          isNot(contains(RegExp('://|login|password|username|private-marker'))),
        );
      }
    }
  });

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    Future<void> capture(WidgetTester tester, String code) async {
      final dir = Platform.environment['GUIDECAST_EVIDENCE'];
      if (dir == null) return;
      final shot = captureImage(tester.element(find.byType(GcApp)));
      await tester.runAsync(() async {
        final image = await shot;
        final bytes = (await image.toByteData())!.buffer.asUint8List();
        image.dispose();
        await File('$dir/$platform-poster-$code.rgba.gz')
            .writeAsBytes(gzip.encode(bytes));
      });
    }

    testWidgets(
      '$platform blocked URL requires local action and disappears on relock',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(960, 540)
            : const Size(1024, 640);
        addTearDown(tester.view.reset);
        final db = MemoryDatabase();
        db.beginSection(LibraryKind.live).commit(success: homeDate);
        db.beginSection(LibraryKind.series).commit(success: homeDate);
        final group = LibraryKey(LibraryKind.movies, 'g');
        db.beginSection(LibraryKind.movies)
          ..stage([
            GroupRow('g', 'Highlights'),
            ListingRow(
              '1',
              'Coast',
              groups: ['g'],
              artwork:
                  'https://static.example.org:9443/art/${"images/" * 135}Coast.png',
            ),
          ])
          ..commit(success: homeDate);
        db.setProtected(group, enabled: true);
        db.unlockGroup(group);
        var requests = 0;
        final player = await mountHome(
          tester,
          tv,
          db,
          FakeNetworkTransport((_, _) {
            requests++;
            throw StateError('Unexpected poster request');
          }),
        );
        final card = find.widgetWithText(GcPosterCard, 'Coast');
        final node = tester.widget<GcPosterCard>(card).focusNode!;
        node.requestFocus();
        await tester.pumpAndSettle();
        final title = tester.getRect(find.text('Coast'));
        final shown = find.bySemanticsLabel(
          'Blocked poster URL shown on screen',
        );
        expect(find.textContaining('(AR131)'), findsOneWidget);
        expect(shown, findsNothing);
        await capture(tester, 'local-focus');
        final select = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        await tester.sendKeyDownEvent(select);
        await tester.pump(const Duration(seconds: 1));
        await tester.sendKeyUpEvent(select);
        await tester.pumpAndSettle();
        expect(find.text('Show URL'), findsOneWidget);
        expect(shown, findsNothing);
        await tester.sendKeyEvent(select);
        await tester.pumpAndSettle();
        expect(shown, findsOneWidget);
        expect(find.textContaining('static.example.org'), findsNothing);
        expect(
          find.bySemanticsLabel(RegExp('static.example.org')),
          findsNothing,
        );
        await capture(tester, 'local-shown');
        final initial = tester.getTopLeft(shown);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(shown).dy, lessThan(initial.dy));
        if (tv) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        }
        await tester.pumpAndSettle();
        expect(shown, findsNothing);
        expect(node.hasPrimaryFocus, isTrue);
        expect(tester.getRect(find.text('Coast')), title);
        await tester.tap(find.textContaining('Details · Hold'));
        await tester.pumpAndSettle();
        expect(shown, findsNothing);
        await tester.tap(find.text('Show URL'));
        await tester.pumpAndSettle();
        expect(shown, findsOneWidget);
        db.relockGroups();
        await tester.pumpAndSettle();
        expect(shown, findsNothing);
        expect(find.text('Coast'), findsNothing);
        expect(find.text('Poster details'), findsNothing);
        expect(requests, isZero);
        expect(player.commands, isEmpty);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets('$platform poster failures offer specific recovery', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      const cases = [
        (PosterCause.oversized, 'AR102', 'file is too large', 'smaller file'),
        (
          PosterCause.dimensionLimit,
          'AR141',
          'too wide or tall',
          'smaller image',
        ),
        (PosterCause.pixelLimit, 'AR142', 'too many pixels', 'smaller image'),
        (PosterCause.backoff, 'AR143', 'limiting requests', 'Try again later'),
        (
          PosterCause.invalidLiteral,
          'AR129',
          'uses an invalid IP address',
          'Contact your provider',
        ),
        (
          PosterCause.restrictedLiteral,
          'AR130',
          'uses a non-public IP address',
          'Contact your provider',
        ),
        (
          PosterCause.posterPort,
          'AR131',
          'uses a blocked web port',
          'Contact your provider',
        ),
        (
          PosterCause.providerMismatch,
          'AR132',
          'does not match the approved provider',
          'Contact your provider',
        ),
        (
          PosterCause.redirectInvalidLiteral,
          'AR133',
          'redirect uses an invalid IP address',
          'Ask your provider',
        ),
        (
          PosterCause.redirectRestrictedLiteral,
          'AR134',
          'redirect uses a non-public IP address',
          'Ask your provider',
        ),
        (
          PosterCause.redirectPosterPort,
          'AR135',
          'redirect uses a blocked web port',
          'Ask your provider',
        ),
        (
          PosterCause.redirectProviderMismatch,
          'AR136',
          'redirect conflicts with provider approval',
          'Ask your provider',
        ),
        (
          PosterCause.unsafe,
          'AR104',
          'blocked for safety',
          'Contact your provider',
        ),
        (
          PosterCause.invalidReference,
          'AR119',
          'link is invalid',
          'Refresh the library',
        ),
        (
          PosterCause.privateReference,
          'AR120',
          'private data',
          'Contact your provider',
        ),
        (
          PosterCause.blockedOrigin,
          'AR121',
          'source is not allowed',
          'Contact your provider',
        ),
        (
          PosterCause.redirect,
          'AR122',
          'redirect was blocked',
          'Ask your provider',
        ),
        (PosterCause.redirectLoop, 'AR125', 'in a loop', 'Ask your provider'),
        (
          PosterCause.redirectLimit,
          'AR126',
          'too many times',
          'Ask your provider',
        ),
        (
          PosterCause.redirectDowngrade,
          'AR127',
          'would use HTTP',
          'secure link',
        ),
        (
          PosterCause.redirectAmbiguous,
          'AR128',
          'no clear destination',
          'Ask your provider',
        ),
        (
          PosterCause.nonPublicAddress,
          'AR123',
          'public address check',
          'Contact your provider',
        ),
        (
          PosterCause.noAddress,
          'AR124',
          'could not be found',
          'Try again later',
        ),
        (
          PosterCause.vaultInaccessible,
          'AR112',
          'could not access secure storage',
          'Unlock it',
        ),
        (
          PosterCause.vaultMissing,
          'AR113',
          'No saved account',
          'Sign in again',
        ),
        (
          PosterCause.vaultDenied,
          'AR114',
          'denied',
          'Allow access to secure storage',
        ),
        (
          PosterCause.vaultInvalid,
          'AR115',
          'account data is invalid',
          'Reopen the app for recovery',
        ),
        (
          PosterCause.vaultFailed,
          'AR116',
          'Secure storage failed',
          'Try again later',
        ),
        (
          PosterCause.vaultCleanupRequired,
          'AR117',
          'account cleanup',
          'Reopen the app to finish',
        ),
      ];
      final nodes = [for (final _ in cases) FocusNode()];
      for (final node in nodes) {
        addTearDown(node.dispose);
      }
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: GcPage(
            title: 'Home',
            body: GcShelf(
              title: 'Recent movies',
              fallback: nodes.first,
              children: [
                for (final (i, row) in cases.indexed)
                  GcPosterCard(
                    label: 'Film ${i + 1}',
                    artworkKey: ValueKey(row.$1),
                    focusNode: nodes[i],
                    poster: LocalPoster(
                      null,
                      (_) async =>
                          PosterResult.failed(PosterStage.original, row.$1),
                    ),
                    onPressed: () {},
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final (i, (_, code, reason, recovery)) in cases.indexed) {
        nodes[i].requestFocus();
        await tester.pumpAndSettle();
        final message = find.textContaining('($code)');
        expect(message, findsOneWidget);
        expect(find.textContaining(RegExp(r'AR[123][0-9]{2}')), findsOneWidget);
        expect(find.textContaining(reason), findsOneWidget);
        expect(find.textContaining(recovery), findsOneWidget);
        expect(nodes[i].hasPrimaryFocus, isTrue);
        await tester.ensureVisible(
          find.ancestor(of: message, matching: find.byType(GcPosterCard)),
        );
        await tester.pumpAndSettle();
        await capture(tester, code);
      }
    });

    testWidgets(
      '$platform focused posters follow refresh across Home, groups and Search',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final db = MemoryDatabase();
        db.beginSection(LibraryKind.live).commit(success: homeDate);
        const families = {
          LibraryKind.movies: 'Movies',
          LibraryKind.series: 'Series',
        };
        void publish({required bool refreshed}) {
          for (final entry in families.entries) {
            db.beginSection(entry.key)
              ..stage([
                GroupRow('g', 'Highlights'),
                ListingRow(
                  '1',
                  'Card A ${entry.value}',
                  groups: ['g'],
                  artwork: refreshed
                      ? 'http://static.example.org/replaced.png'
                      : '/blocked.png',
                ),
                ListingRow(
                  '2',
                  'Card B ${entry.value}',
                  groups: ['g'],
                  artwork: '/allowed.png',
                ),
              ])
              ..commit(success: homeDate);
          }
        }

        publish(refreshed: false);
        final paths = <String>{};
        final player = await mountHome(
          tester,
          tv,
          db,
          FakeNetworkTransport((request, _) {
            paths.add(request.uri.path);
            final location = switch (request.uri.path) {
              '/blocked.png' => '/private-marker.png?token=fixture',
              '/replaced.png' => 'http://cdn.example.org/moved.png',
              '/moved.png' => 'https://images.example.org/safe.png',
              _ => null,
            };
            if (location != null) {
              return NetworkResponse(
                302,
                NetworkHeaders({
                  'Location': [location],
                }),
                const Stream.empty(),
              );
            }
            return NetworkResponse(
              200,
              NetworkHeaders({}),
              Stream.value(request.uri.path == '/allowed.png' ? coral : blue),
            );
          }),
        );

        Future<void> navigate(String section) async {
          final target = find.byType(GcBrowseShell).evaluate().isEmpty
              ? find.widgetWithText(GcNavigationItem, section)
              : find.byTooltip(section);
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        Future<void> check(
          String section,
          String family,
          bool refreshed,
        ) async {
          final label = 'Card A $family';
          final title = find.text(label);
          await tester.ensureVisible(title);
          await tester.pumpAndSettle();
          if (section == 'group') {
            await tester.tap(find.text('Highlights'));
            await tester.pumpAndSettle();
            await tester.sendKeyEvent(
              LogicalKeyboardKey.arrowRight,
              platform: tv ? 'android' : 'macos',
            );
          } else {
            FocusManager.instance.rootScope.traversalDescendants
                .firstWhere(
                  (node) =>
                      node.context
                          ?.findAncestorWidgetOfExactType<GcPosterCard>()
                          ?.label ==
                      label,
                )
                .requestFocus();
          }
          await tester.pumpAndSettle();
          expect(
            FocusManager.instance.primaryFocus!.rect.contains(
              tester.getCenter(title),
            ),
            isTrue,
          );
          expect(
            find.textContaining(RegExp(r'AR[123][0-9]{2}')),
            refreshed ? findsNothing : findsOneWidget,
          );
          if (!refreshed) {
            expect(find.textContaining('(AR122)'), findsOneWidget);
            expect(find.textContaining('Ask your provider'), findsOneWidget);
            expect(find.textContaining('Refresh the library'), findsNothing);
          }
          expect(find.textContaining('private-marker'), findsNothing);
          // Sample the rendered neighbour and replacement above each title.
          final width = tester.view.physicalSize.width.toInt();
          int offset(String text) {
            final point = tester.getCenter(find.text(text));
            return ((point.dy.round() - 60) * width + point.dx.round()) * 4;
          }

          for (var attempt = 0; attempt < 24; attempt++) {
            final shot = captureImage(tester.element(find.byType(GcApp)));
            final pixels = (await tester.runAsync(() async {
              final image = await shot;
              final bytes = (await image.toByteData())!.buffer.asUint8List();
              image.dispose();
              return bytes;
            }))!;
            int contrast(String text) {
              final start = offset(text);
              return pixels[start] - pixels[start + 2];
            }

            if (contrast('Card B $family') > 120 &&
                (!refreshed || contrast(label) < -120)) {
              await capture(
                tester,
                '$section-$family-${refreshed ? "after" : "before"}',
              );
              return;
            }
            await tester.pumpAndSettle();
          }
          fail('Expected decoded artwork on $section $family');
        }

        for (final refreshed in [false, true]) {
          if (refreshed) {
            publish(refreshed: true);
            await tester.pumpAndSettle();
            // The active Search must retire the old diagnostic in place.
            await check('updated', 'Series', refreshed);
            await navigate('Home');
          }
          for (final family in families.values) {
            await check('home', family, refreshed);
          }
          for (final family in families.values) {
            await navigate(family);
            await check('group', family, refreshed);
          }
          await navigate('Search');
          await tester.enterText(find.byType(GcTextField), 'Card');
          await tester.pumpAndSettle();
          for (final family in families.values) {
            await check('search', family, refreshed);
          }
          expect(paths, {
            '/allowed.png',
            '/blocked.png',
            if (refreshed) ...['/replaced.png', '/moved.png', '/safe.png'],
          });
        }
        expect(player.commands, isEmpty);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets('$platform poster diagnostics stay on their own failed card', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final db = MemoryDatabase();
      db.beginSection(LibraryKind.live).commit(success: homeDate);
      db.beginSection(LibraryKind.series).commit(success: homeDate);
      const service = 'https://image.tmdb.org/t/p/original';
      const cases = [
        ('One', '$service/Large.png', 'AR302', 'too large'),
        ('Two', '$service/Missing.png', 'AR301', 'is missing'),
        ('Three', '$service/Denied.png', 'AR203', 'image service'),
        ('Four', '$service/Broken.png', 'AR205', 'decoded'),
        ('Five', null, null, null),
        ('Six', '/available.png', null, null),
        ('Empty', '$service/Empty.png', 'AR218', 'sent no image data'),
      ];
      db.beginSection(LibraryKind.movies)
        ..stage([
          for (final (i, row) in cases.indexed)
            ListingRow('${i + 1}', row.$1, artwork: row.$2, format: 'mp4'),
        ])
        ..commit(success: homeDate);
      for (final (i, row) in cases.indexed) {
        // Keep all six Continue Watching cards. The new title has no history.
        if (row.$1 == 'Empty') continue;
        db.progress
            .begin(ProgressKey.movie('${i + 1}'))
            .save(
              WatchProgress.resume(
                const Duration(minutes: 1),
                homeDate.subtract(Duration(minutes: i)),
              ),
            );
      }
      final network = FakeNetworkTransport((request, _) {
        NetworkResponse reply(int status, List<int> bytes) =>
            NetworkResponse(status, NetworkHeaders({}), Stream.value(bytes));
        final marker = utf8.encode('private-marker');
        return switch (request.uri.path) {
          '/t/p/original/Large.png' ||
          '/t/p/w500/Broken.png' => NetworkResponse(
            307,
            NetworkHeaders({
              'location': ['/moved/' + request.uri.pathSegments.last],
            }),
            const Stream.empty(),
          ),
          '/moved/Large.png' => reply(200, Uint8List(512 * 1024 + 1)),
          '/t/p/w500/Denied.png' => reply(403, marker),
          '/moved/Broken.png' => reply(200, marker),
          '/t/p/w500/Empty.png' => reply(200, []),
          '/available.png' => reply(200, coral),
          _ => reply(404, marker),
        };
      });
      final player = await mountHome(tester, tv, db, network);
      final codeText = find.textContaining(RegExp(r'AR[123][0-9]{2}'));
      expect(codeText, findsNothing);

      // Real stream cancellation and native image decoding can finish after
      // the widget clock has settled. Wait for the actual focused message.
      Future<void> expectCode(String code) async {
        final expected = find.textContaining('($code)');
        for (var step = 0; step < 20 && expected.evaluate().isEmpty; step++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(expected, findsOneWidget);
        expect(codeText, findsOneWidget);
      }

      for (final (name, _, code, cause) in cases) {
        final card = find.descendant(
          of: find.byKey(
            ValueKey(
              name == 'Empty' ? HomeShelf.newMovies : HomeShelf.unfinished,
            ),
          ),
          matching: find.widgetWithText(GcPosterCard, name),
        );
        await tester.ensureVisible(card);
        final target = tester.widget<GcPosterCard>(card);
        target.focusNode!.requestFocus();
        await tester.pumpAndSettle();
        if (code == null) {
          expect(codeText, findsNothing);
          continue;
        }
        await expectCode(code);
        await capture(tester, code);
        expect(target.focusNode!.hasPrimaryFocus, isTrue);
        expect(
          find.descendant(of: card, matching: find.textContaining('($code)')),
          findsOneWidget,
        );
        expect(find.textContaining(cause!), findsOneWidget);
        expect(
          find.textContaining(
            code == 'AR302'
                ? RegExp('Ask your provider for a smaller file')
                : RegExp('Refresh the library|Try again later'),
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            RegExp(
              'image[.]tmdb|fixture[.]invalid|synthetic|private-marker|[.]png|password|login',
            ),
          ),
          findsNothing,
        );
      }
      final movies = find.widgetWithText(GcNavigationItem, 'Movies');
      await tester.ensureVisible(movies);
      await tester.pumpAndSettle();
      await tester.tap(movies);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await expectCode('AR302');
      expect(player.commands, isEmpty);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      await tester.pumpAndSettle();
    });
  }
}
