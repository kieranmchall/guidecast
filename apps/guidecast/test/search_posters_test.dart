import 'dart:async';
import 'dart:io';

import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show FocusManager, FocusNode, Offset, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/local_poster.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/search.dart';
import 'package:library_presentation/search.dart';

import 'poster_fixture.dart';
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

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform paging Series does not scroll the page back to a focused movie',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(920, 480);
        addTearDown(tester.view.reset);
        final db = MemoryDatabase();
        addTearDown(db.close);
        for (final family in [LibraryKind.movies, LibraryKind.series]) {
          db.beginSection(family)
            ..stage([
              for (var i = 0; i < 90; i++)
                ListingRow('$i', 'Cloud ${family.name} $i'),
            ])
            ..commit();
        }
        final field = FocusNode();
        addTearDown(field.dispose);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Search',
              body: LibrarySearch(
                source: StoredSearch(db),
                field: field,
                back: () {},
                loadPoster: (_) => LocalPoster(null, (_) async => null),
                open: (context, _) async => GcDetails.open(
                  context,
                  const GcStatus(message: 'Selected'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(GcTextField), 'Cloud');
        await tester.pumpAndSettle();
        final opener = find.widgetWithText(GcPosterCard, 'Cloud movies 0');
        await tester.ensureVisible(opener);
        await tester.pumpAndSettle();
        await tester.tap(opener);
        await tester.pumpAndSettle();
        expect(find.text('Selected'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(tester.widget<GcPosterCard>(opener).focusNode?.hasFocus, isTrue);
        final third = find.text('Cloud movies 3');
        final x = tester.getTopLeft(third).dx;
        for (final delta in [325.0, -325.0]) {
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: tester.getCenter(third),
              scrollDelta: Offset(delta, 0),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.getTopLeft(third).dx, delta > 0 ? x - delta : x);
        }
        final series = find.widgetWithText(GcResultRow, 'Series');
        await tester.ensureVisible(series);
        await tester.pumpAndSettle();
        expect(opener.hitTestable(), findsNothing);
        final y = tester.getTopLeft(series).dy;
        // Cover 48 poster slots on both layouts, independent of card width.
        final cards = find.descendant(
          of: series,
          matching: find.byType(GcPosterCard),
        );
        final stride =
            tester.getTopLeft(cards.at(1)).dx -
            tester.getTopLeft(cards.first).dx;
        for (var step = 0; step < 10; step++) {
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: tester.getCenter(series),
              scrollDelta: Offset(stride * 4.8, 0),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.getTopLeft(series).dy,
            y,
            reason: 'Series scroll step $step',
          );
        }
        expect(find.text('Cloud series 49'), findsOneWidget);
        expect(opener.hitTestable(), findsNothing);
      },
    );
    testWidgets(
      '$platform reaches every poster both ways and restores each row under details',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final field = FocusNode();
        addTearDown(field.dispose);
        final db = MemoryDatabase();
        addTearDown(db.close);
        const count = 56;
        final now = DateTime.utc(2026);
        for (final family in LibraryKind.values) {
          db.beginSection(family)
            ..stage([
              GroupRow('g', 'Shared'),
              for (var i = 0; i < count; i++)
                ListingRow(
                  '$i',
                  'Orbit ${family.name} $i',
                  groups: ['g'],
                  guideId: 's$i',
                ),
            ])
            ..commit();
        }
        db.beginGuide(GuideSource.provider)
          ..stage([
            for (var i = 0; i < count; i++) ...[
              GuideStation('s$i'),
              GuideInterval(
                's$i',
                now,
                now.add(const Duration(hours: 1)),
                'Orbit guide $i',
              ),
            ],
          ])
          ..commit(now);
        final gate = Completer<void>();
        var released = 0, started = 0;
        final chosen = <String>[];
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Search',
              body: LibrarySearch(
                field: field,
                source: StoredSearch(db),
                back: () {},
                open: (context, hit) async {
                  chosen.add(hit.title);
                  await GcDetails.open(
                    context,
                    const GcStatus(message: 'Selection'),
                  );
                },
                loadPoster: (hit) => LocalPoster('2026', (done) async {
                  started++;
                  unawaited(
                    done.then((_) {
                      released++;
                    }),
                  );
                  if (hit.id == '0') await gate.future;
                  if (hit.id == '3') return null;
                  return PosterResult.loaded(
                    PosterStage.original,
                    (hit.kind == SearchKind.movie) == int.parse(hit.id).isEven
                        ? coral
                        : blue,
                  );
                }),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> query(String term) async {
          await tester.enterText(find.byType(GcTextField), term);
          await tester.pumpAndSettle();
        }

        Future<void> key(LogicalKeyboardKey code) async {
          await tester.sendKeyEvent(code, platform: tv ? 'android' : 'macos');
          await tester.pumpAndSettle();
        }

        Finder row(String name) => find.widgetWithText(GcResultRow, name);
        Finder poster(String label) => find.widgetWithText(GcPosterCard, label);
        String? focused() => FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<GcPosterCard>()
            ?.label;
        Future<void> wheel(String group, double dx) async {
          await tester.ensureVisible(row(group));
          await tester.pumpAndSettle();
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: tester.getCenter(row(group)),
              scrollDelta: Offset(dx, 0),
            ),
          );
          await tester.pumpAndSettle();
        }

        Future<void> checkArt(
          String label,
          List<int> expected,
          String name,
        ) async {
          final card = poster(label);
          await tester.ensureVisible(card);
          await tester.pumpAndSettle();
          final point = tester.getCenter(
            find.descendant(of: card, matching: find.text(label)),
          );
          final offset =
              ((point.dy.round() - 60) *
                      tester.view.physicalSize.width.toInt() +
                  point.dx.round()) *
              4;
          for (var i = 0; i < 24; i++) {
            await tester.pumpAndSettle();
            final shot = captureImage(tester.element(find.byType(GcApp)));
            final rgb = await tester.runAsync(() async {
              final image = await shot;
              final bytes = (await image.toByteData())!.buffer.asUint8List();
              image.dispose();
              final dir = Platform.environment['GUIDECAST_EVIDENCE'];
              if (dir != null)
                await File('$dir/$platform-$name.rgba').writeAsBytes(bytes);
              return bytes.sublist(offset, offset + 3);
            });
            if (rgb?.join(',') == expected.join(',')) return;
            if (i == 23) expect(rgb, expected);
          }
        }

        await query('Orbit');
        expect(find.byType(GcResultRow), findsNWidgets(4));
        expect(started, lessThan(count));
        expect(find.text('More results'), findsNothing);
        await query('Orbit series 1');
        gate.complete();
        await tester.pumpAndSettle();
        expect(released, greaterThan(0));
        expect(find.text('Orbit movies 0'), findsNothing);
        await checkArt('Orbit series 1', [218, 87, 57], 'edited');
        await query('OrbIt');
        await wheel('Movies', 1120);
        expect(poster('Orbit movies 0'), findsNothing);
        final before = tester.getTopLeft(poster('Orbit movies 8')).dx;
        await wheel('Series', 780);
        expect(tester.getTopLeft(poster('Orbit movies 8')).dx, before);
        await wheel('Series', -780);
        await wheel('Movies', -1120);
        await checkArt('Orbit movies 0', [218, 87, 57], 'movies');
        await checkArt('Orbit series 0', [43, 96, 194], 'series');
        for (final family in ['movies', 'series']) {
          String label(int i) => 'Orbit $family $i';
          final first = poster(label(0));
          await tester.ensureVisible(first);
          await tester.pumpAndSettle();
          await tester.tap(first);
          await tester.pumpAndSettle();
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(focused(), label(0));
          for (var i = 1; i < count; i++) {
            await key(LogicalKeyboardKey.arrowRight);
            expect(focused(), label(i));
            expect(poster(label(i)).hitTestable(), findsOneWidget);
          }
          expect(find.byType(GcPosterCard).evaluate().length, lessThan(count));
          final point = tester.getTopLeft(poster(label(count - 1)));
          await key(tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter);
          expect(chosen.last, label(count - 1));
          expect(find.text('Selection'), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(focused(), label(count - 1));
          expect(tester.getTopLeft(poster(label(count - 1))), point);
          await checkArt(
            label(count - 1),
            family == 'movies' ? [43, 96, 194] : [218, 87, 57],
            '$family-focus',
          );
          for (var i = count - 2; i >= 0; i--) {
            await key(LogicalKeyboardKey.arrowLeft);
            expect(focused(), label(i));
          }
          expect(find.text('OrbIt'), findsOneWidget);
          expect(find.text('Previous results'), findsNothing);
        }
        db.setProtected(LibraryKey(LibraryKind.series, 'g'), enabled: true);
        await tester.pumpAndSettle();
        expect(find.textContaining('Orbit series'), findsNothing);
        expect(find.text('Orbit movies 0'), findsOneWidget);
        expect(find.text('Orbit guide 0'), findsOneWidget);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );
  }
}
