import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusNode, Size, Offset;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/local_poster.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/search.dart';
import 'package:library_presentation/search.dart';
import 'package:navigation_presentation/navigation_presentation.dart';

import 'search_availability_test.dart' show font;

final class _Recheck implements SearchSource {
  Object? failure;
  int reads = 0;
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  Stream<SearchPage> read(SearchQuery query) {
    reads++;
    return Stream.value(
      SearchPage(
        true,
        hits: [
          if (query.text.isNotEmpty)
            (
              kind: SearchKind.movie,
              id: 'fixture-id',
              title: 'Synthetic title',
              channel: null,
              start: null,
              slot: null,
            ),
        ],
      ),
    );
  }

  @override
  bool allows(SearchHit hit) {
    if (failure case final error?) throw error;
    return true;
  }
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
  testWidgets(
    'shrinking rows recover and source replacement forgets the prior library',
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
                loadPoster: (_) => LocalPoster(null, (_) async => null),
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
      expect(find.text('More results'), findsNothing);
      await tester.drag(find.byType(GcResultRow), const Offset(-560, 0));
      await tester.pumpAndSettle();
      expect(find.text('Orchid 6'), findsOneWidget);
      replace(7);
      await tester.pumpAndSettle();
      expect(find.text('Orchid 6'), findsOneWidget);
      replace(1);
      await tester.pumpAndSettle();
      expect(find.text('Orchid 6'), findsNothing);
      expect(find.text('Previous results'), findsNothing);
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
      '$platform search validation, selection and route failures recover without leaking diagnostics',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final field = FocusNode();
        addTearDown(field.dispose);
        final source = _Recheck()..failure = SearchFailure.storage;
        var attempts = 0;
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Search',
              body: LibrarySearch(
                loadPoster: (_) => LocalPoster(null, (_) async => null),
                source: source,
                field: field,
                back: () {},
                open: (_, _) async {
                  attempts++;
                  if (attempts == 1) throw SearchFailure.busy;
                  if (attempts == 2) throw StateError('synthetic-marker');
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(GcTextField), 'Synthetic');
        await tester.pumpAndSettle();
        expect(source.reads, 2);
        final tile = find.byType(GcPosterCard);
        Future<void> recover(String code) async {
          expect(find.textContaining(code), findsOneWidget);
          expect(find.textContaining('synthetic-marker'), findsNothing);
          expect(tile, findsNothing);
          source.failure = null;
          await tester.tap(find.text('Try again'));
          await tester.pumpAndSettle();
          expect(find.text('Synthetic'), findsOneWidget);
          expect(find.text('Synthetic title'), findsOneWidget);
          final key = tester.widget<GcPosterCard>(tile).key.toString();
          expect(key, isNot(contains('Synthetic title')));
          expect(key, isNot(contains('fixture-id')));
        }

        await recover('S103');
        source.failure = SearchFailure.closed;
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(attempts, 0);
        await recover('S102');
        for (final code in ['S101', 'S100']) {
          await tester.tap(tile);
          await tester.pumpAndSettle();
          await recover(code);
        }
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(attempts, 3);
        expect(tester.widget<GcPosterCard>(tile).focusNode?.hasFocus, isTrue);
      },
    );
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
              search: (field, back, _) => LibrarySearch(
                loadPoster: (_) => LocalPoster(null, (_) async => null),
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

        final searchMenu = find.widgetWithText(GcNavigationItem, 'Search');
        await choose(searchMenu);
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
          expect(find.byType(GcTile), findsOneWidget);
          expect(find.byType(GcChannelCard), findsOneWidget);
          expect(find.byType(GcPosterCard), findsNWidgets(2));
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
