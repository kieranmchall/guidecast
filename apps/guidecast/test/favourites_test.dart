import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent, Offset;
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
    testWidgets('$platform browse, inspect and restore typed favourites', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final saved = DateTime.utc(2026, 12, 5, 19, 30);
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

      void publish(LibraryKind kind, String? title) {
        db.beginSection(kind)
          ..stage([
            GroupRow('g', 'Nature'),
            if (title != null)
              ListingRow(
                '7',
                title,
                groups: ['g'],
                guideId: kind == LibraryKind.live ? 'a' : null,
              ),
            ListingRow('8', 'Other'),
          ])
          ..commit(success: saved);
      }

      publish(LibraryKind.live, 'Shore TV');
      publish(LibraryKind.movies, 'River');
      publish(LibraryKind.series, 'Hill');
      bool savedIn(LibraryKind kind) => db.isSaved(LibraryKey(kind, '7'));
      final account = VaultAccount.generate();
      final vault = FakeVaultStore();
      final network = FakeNetworkTransport(
        (_, _) => throw NetworkFailure.offline,
      );
      final choose = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
      Future<void> key(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      Future<void> capture(String name) async {
        if (Platform.isLinux)
          await expectLater(
            find.byType(GcApp),
            matchesGoldenFile('goldens/${platform}_$name.png'),
          );
      }

      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: SignedInLibrary(
            now: () => now,
            onTune: (_, _) => fail('Unexpected tune'),
            openSession: () => GuidecastSession(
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

      bool focused(String label) {
        final focus = FocusManager.instance.primaryFocus?.context;
        return focus != null &&
            find
                .descendant(
                  of: find.byWidget(focus.widget),
                  matching: find.text(label),
                )
                .evaluate()
                .isNotEmpty;
      }

      await tap('Live TV');
      if (tv) {
        final grid = tester
            .widget<GcTimeline>(find.byType(GcTimeline))
            .focusNode;
        await key(LogicalKeyboardKey.arrowRight);
        expect(grid.hasPrimaryFocus, isTrue);
        await key(LogicalKeyboardKey.arrowUp);
        expect(grid.hasPrimaryFocus, isTrue);
        // The rail exposes the header action without overloading the
        // channel boundary. Use only arrows and Select on the remote.
        await key(LogicalKeyboardKey.arrowLeft);
        await key(LogicalKeyboardKey.arrowLeft);
        for (var i = 0; i < 6; i++) {
          await key(LogicalKeyboardKey.arrowUp);
        }
        await key(LogicalKeyboardKey.arrowRight);
        expect(grid.hasPrimaryFocus, isFalse);
        final star = FocusManager.instance.primaryFocus;
        final point = tester.getCenter(find.text('Shore TV').last);
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: point,
            scrollDelta: const Offset(0, 120),
          ),
        );
        await tester.trackpadFlingFrom(point, const Offset(0, -180), 1200);
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, same(star));
        expect(find.byTooltip('Add to favourites · Shore TV'), findsOneWidget);
        await key(choose);
        expect(savedIn(LibraryKind.live), isTrue);
        await key(LogicalKeyboardKey.arrowDown);
        expect(grid.hasPrimaryFocus, isTrue);
      } else {
        await tap('Add to favourites · Shore TV');
      }
      expect(savedIn(LibraryKind.live), isTrue);
      await tap('Favourites');
      expect(find.text('Other'), findsNothing);
      expect(find.text('Shore TV'), findsWidgets);
      await key(LogicalKeyboardKey.arrowLeft);
      for (var i = 0; i < 6; i++) {
        await key(LogicalKeyboardKey.arrowDown);
      }
      expect(find.text('Manage groups'), findsNothing);
      await key(choose);
      expect(focused('Manage groups'), isTrue);
      await key(choose);
      expect(focused('Live TV'), isTrue);
      await key(choose);
      expect(find.text('Manage Live TV'), findsOneWidget);
      expect(find.text('Favourites'), findsNothing);
      await tap('Done');
      expect(focused('Live TV'), isTrue);
      await key(LogicalKeyboardKey.escape);
      expect(focused('Manage groups'), isTrue);
      await tap('Live TV');
      expect(find.text('Other'), findsNothing);
      expect(focused('Favourites'), isTrue);
      await key(LogicalKeyboardKey.arrowRight);
      await key(LogicalKeyboardKey.keyI);
      await key(LogicalKeyboardKey.arrowUp);
      expect(focused('Remove from favourites'), isTrue);
      await capture('favourites_live');
      await key(choose);
      expect(savedIn(LibraryKind.live), isFalse);
      expect(focused('All visible'), isTrue);
      await key(choose);
      await tap('Add to favourites · Shore TV');
      for (final entry in [
        (LibraryKind.movies, 'Movies', 'River'),
        (LibraryKind.series, 'Series', 'Hill'),
      ]) {
        final (kind, section, title) = entry;
        await tap(section);
        Future<void> openPoster() async {
          if (tv) {
            expect(focused(title), isTrue);
            await key(choose);
          } else {
            await tap(title);
          }
        }

        void expectStatus(String status) {
          expect(find.bySemanticsLabel('$title\n$status'), findsOneWidget);
        }

        if (tv) {
          await key(LogicalKeyboardKey.arrowRight);
          expect(focused(title), isTrue);
          await key(LogicalKeyboardKey.arrowRight);
          expect(focused('Other'), isTrue);
          await key(LogicalKeyboardKey.arrowLeft);
        }
        expectStatus('Not in favourites');
        await openPoster();
        expect(savedIn(kind), isFalse);
        await tap('Add to favourites');
        await key(LogicalKeyboardKey.escape);
        expect(savedIn(kind), isTrue);
        expectStatus('In favourites');
        await openPoster();
        expect(savedIn(kind), isTrue);
        await tap('Remove from favourites');
        await key(LogicalKeyboardKey.escape);
        expect(savedIn(kind), isFalse);
        expectStatus('Not in favourites');
        await openPoster();
        await tap('Add to favourites');
        await key(LogicalKeyboardKey.escape);
        await tap('Favourites');
        expect(find.text('Other'), findsNothing);
        expect(find.text(title), findsOneWidget);
        await key(LogicalKeyboardKey.arrowRight);
        await capture('favourites_${kind.name}');
      }
      expect(LibraryKind.values.where(savedIn), hasLength(3));
      publish(LibraryKind.series, null);
      await tester.pumpAndSettle();
      expect(find.text('Hill'), findsNothing);
      publish(LibraryKind.series, 'Hill restored');
      await tester.pumpAndSettle();
      await tap('Hill restored');
      await tap('Remove from favourites');
      await key(LogicalKeyboardKey.escape);
      expect(focused('All visible'), isTrue);
      expect(find.text('Hill restored'), findsNothing);
      expect(savedIn(LibraryKind.series), isFalse);
      publish(LibraryKind.movies, 'River renamed');
      await tap('Movies');
      expect(find.text('River renamed'), findsOneWidget);
      await tap('River renamed');
      await tap('Remove from favourites');
      await key(LogicalKeyboardKey.escape);
      expect(focused('All visible'), isTrue);
      expect(savedIn(LibraryKind.movies), isFalse);
      expect(savedIn(LibraryKind.live), isTrue);
      await tap('Live TV');
      expect(
        find.byTooltip('Remove from favourites · Shore TV'),
        findsOneWidget,
      );
      await tap('Remove from favourites · Shore TV');
      expect(LibraryKind.values.where(savedIn), isEmpty);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Exit')));
      await tester.pumpAndSettle();
    });
  }
}
