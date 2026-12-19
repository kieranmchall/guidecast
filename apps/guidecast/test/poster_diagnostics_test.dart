import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:catalogue_presentation/catalogue_presentation.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusNode, Size, ValueKey;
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
              'Refresh|Try again|Check your connection|Reopen|Sign in|Allow access|Unlock',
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

    testWidgets('$platform poster storage failures offer specific recovery', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      const cases = [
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
        await tester.ensureVisible(message);
        await tester.pumpAndSettle();
        await capture(tester, code);
      }
    });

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
          '/t/p/original/Large.png' => reply(200, Uint8List(512 * 1024 + 1)),
          '/t/p/w500/Denied.png' => reply(403, marker),
          '/t/p/w500/Broken.png' => reply(200, marker),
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
          find.textContaining(RegExp('Refresh the library|Try again later')),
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
