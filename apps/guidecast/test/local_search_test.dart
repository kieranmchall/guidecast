import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusNode, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/search.dart';
import 'package:library_presentation/search.dart';
import 'package:navigation_presentation/navigation_presentation.dart';

import 'search_availability_test.dart' show font;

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
  testWidgets(
    'later empty pages can return and source replacement forgets the prior library',
    (tester) async {
      final first = MemoryDatabase(), second = MemoryDatabase();
      addTearDown(first.close);
      addTearDown(second.close);
      final field = FocusNode();
      addTearDown(field.dispose);
      Future<void> mount(MemoryDatabase db) async {
        await tester.pumpWidget(
          GcApp(
            home: GcPage(
              title: 'Search',
              body: LibrarySearch(
                source: StoredSearch(db),
                field: field,
                back: () {},
                open: (_, _) async {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      void replace(int count) {
        first.beginSection(LibraryKind.movies)
          ..stage([
            for (var i = 0; i < count; i++) ListingRow('$i', 'Orchid $i'),
          ])
          ..commit();
      }

      replace(8);
      await mount(first);
      await tester.enterText(find.byType(GcTextField), 'Orchid');
      await tester.pumpAndSettle();
      final more = find.text('More results');
      await tester.ensureVisible(more);
      await tester.pumpAndSettle();
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(find.text('Orchid 6'), findsOneWidget);
      replace(7);
      await tester.pumpAndSettle();
      expect(find.text('Orchid 6'), findsOneWidget);
      replace(1);
      await tester.pumpAndSettle();
      expect(find.textContaining('No more matches'), findsOneWidget);
      await tester.tap(find.text('Previous results'));
      await tester.pumpAndSettle();
      expect(find.text('Orchid 0'), findsOneWidget);
      await mount(second);
      replace(8);
      await tester.pumpAndSettle();
      expect(find.textContaining('Orchid'), findsNothing);
      expect(find.textContaining('No titles are visible'), findsOneWidget);
    },
  );

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform local Search from Home and rail preserves the query and reacts to locks',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final db = MemoryDatabase();
        addTearDown(db.close);
        final search = StoredSearch(db);
        final selected = <SearchKind>[];
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GuidecastNavigation(
              movies: (_) => const GcStatus(message: 'Local movies'),
              search: (field, back) => LibrarySearch(
                source: search,
                field: field,
                back: back,
                open: (context, hit) async {
                  selected.add(hit.kind);
                  await GcDetails.open(
                    context,
                    const GcStatus(message: 'Selected result'),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> choose(Finder target) async {
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        Future<void> back() async {
          if (tv) {
            await tester.binding.handlePopRoute();
          } else {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          }
          await tester.pumpAndSettle();
        }

        final shortcut = find.widgetWithText(GcTile, 'Find a title');
        await choose(shortcut);
        expect(find.textContaining('No titles are visible'), findsOneWidget);
        for (final kind in LibraryKind.values) {
          db.beginSection(kind)
            ..stage([
              GroupRow('1', 'Public'),
              GroupRow('2', 'Locked'),
              ListingRow(
                '1',
                switch (kind) {
                  LibraryKind.movies => 'North by Night',
                  LibraryKind.series => 'Northern Lights',
                  LibraryKind.live => 'North Coast TV',
                },
                groups: ['1'],
                guideId: 'guide',
              ),
              ListingRow('2', 'North protected', groups: ['1', '2']),
            ])
            ..commit();
          db.setProtected(LibraryKey(kind, '2'), enabled: true);
        }
        final now = DateTime.utc(2026, 12, 17, 12);
        db.beginGuide(GuideSource.provider)
          ..stage([
            GuideStation('guide'),
            GuideInterval(
              'guide',
              now,
              now.add(const Duration(hours: 1)),
              'Northern Wildlife',
            ),
          ])
          ..commit(now);
        await tester.pumpAndSettle();
        for (final home in [true, false]) {
          if (!home) {
            await choose(find.text('Movies').first);
            await choose(find.byTooltip('Search'));
          }
          final field = find.byType(GcTextField);
          expect(tester.widget<GcTextField>(field).focusNode!.hasFocus, isTrue);
          expect(find.textContaining('Type a title'), findsOneWidget);
          await tester.enterText(field, 'missing');
          await tester.pumpAndSettle();
          expect(find.textContaining('No matches'), findsOneWidget);
          await tester.enterText(field, 'No');
          await tester.enterText(field, '');
          await tester.enterText(field, 'NoRtH');
          await tester.pumpAndSettle();
          expect(find.text('North protected'), findsNothing);
          expect(find.byType(GcTile), findsNWidgets(4));
          final path = Platform.environment['GUIDECAST_EVIDENCE'];
          if (path != null && home) {
            final image = captureImage(tester.element(find.byType(GcApp)));
            await tester.runAsync(() async {
              final shot = await image;
              final bytes = await shot.toByteData();
              shot.dispose();
              await File('$path/$platform-search.rgba')
                  .writeAsBytes(bytes!.buffer.asUint8List());
            });
          }
          for (final name in [
            'North Coast TV',
            'Northern Wildlife',
            'North by Night',
            'Northern Lights',
          ]) {
            await choose(find.text(name));
            expect(find.text('Selected result'), findsOneWidget);
            await back();
            expect(find.text('NoRtH'), findsOneWidget);
            expect(find.text(name), findsOneWidget);
          }
          expect(selected, SearchKind.values);
          selected.clear();
          db.setProtected(LibraryKey(LibraryKind.live, '1'), enabled: true);
          await tester.pumpAndSettle();
          expect(find.text('North Coast TV'), findsNothing);
          expect(find.text('Northern Wildlife'), findsNothing);
          db.setProtected(LibraryKey(LibraryKind.live, '1'), enabled: false);
          await tester.pumpAndSettle();
          expect(find.text('North Coast TV'), findsOneWidget);
          await back();
          expect(find.text('Explore'), findsOneWidget);
        }
      },
    );
  }
}
