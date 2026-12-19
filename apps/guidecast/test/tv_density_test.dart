import 'dart:io';
import 'dart:math' show Random;

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show FocusManager, FocusNode, Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_domain/home.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';

import 'home_fixture.dart';

MemoryDatabase _library() {
  final db = MemoryDatabase();
  db.beginSection(LibraryKind.live)
    ..stage([
      for (var i = 0; i < 18; i++) GroupRow('g$i', 'Region $i'),
      for (var i = 0; i < 36; i++)
        ListingRow(
          '$i',
          'Station $i',
          groups: ['g${i ~/ 2}'],
          guideId: i == 0 ? 'a' : null,
        ),
    ])
    ..commit(success: homeDate);
  for (var i = 0; i < 8; i++) {
    db.save(LibraryKey(LibraryKind.live, '$i'), enabled: true);
  }
  for (final kind in [LibraryKind.movies, LibraryKind.series]) {
    db.beginSection(kind)
      ..stage([
        GroupRow('g', 'Drama'),
        for (var i = 0; i < 40; i++)
          ListingRow(
            '$i',
            'Coastal journey $i',
            groups: ['g'],
            format: 'mp4',
            rating: '8.1',
          ),
      ])
      ..commit(success: homeDate);
  }
  for (var i = 0; i < 12; i++) {
    db.progress
        .begin(ProgressKey.movie('$i'))
        .save(
          WatchProgress.resume(
            const Duration(minutes: 5),
            homeDate.subtract(Duration(minutes: i)),
          ),
        );
  }
  return db;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHomeFonts);
  // Flutter lays out the active UI canvas. An upscaled 1080p surface on a
  // 4K output has the same input metrics as a native 1080p surface.
  for (final (name, canvas, ratio, scale) in [
    ('1080p', const Size(1920, 1080), 2.0, 1.0),
    ('720p', const Size(1280, 720), 213 / 160, 1.0),
    ('4k', const Size(3840, 2160), 4.0, 1.0),
    ('4k-1080p-ui', const Size(1920, 1080), 2.0, 1.0),
    ('enlarged', const Size(1920, 1080), 2.0, 1.5),
    ('large', const Size(1280, 720), 1.0, 1.0),
    ('desktop', const Size(1024, 768), 1.0, 1.0),
  ]) {
    testWidgets('$name browsing at ${canvas / ratio} logical pixels', (
      tester,
    ) async {
      final tv = name != 'desktop';
      tester.view.devicePixelRatio = ratio;
      tester.view.physicalSize = canvas;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final player = await mountHome(
        tester,
        tv,
        _library(),
        FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
      );
      final app = find.byType(GcApp);
      final viewport = tester.getRect(app);
      expect(viewport.size, canvas / ratio);
      void visible(Finder target) {
        final bounds = tester.getRect(target);
        expect(bounds.isEmpty, isFalse);
        expect(bounds.intersect(viewport), bounds, reason: target.toString());
      }

      Future<void> capture(String stage) async {
        if (Platform.isLinux &&
            name == '1080p' &&
            (stage == 'home' || stage == 'live')) {
          await expectLater(
            app,
            matchesGoldenFile('goldens/tv_density_$stage.png'),
          );
        }
        final folder = Platform.environment['GUIDECAST_EVIDENCE'];
        if (folder == null) return;
        final pending = captureImage(tester.element(app));
        await tester.runAsync(() async {
          final image = await pending;
          final data = await image.toByteData();
          image.dispose();
          await File('$folder/$name-$stage.rgba.gz')
              .writeAsBytes(gzip.encode(data!.buffer.asUint8List()));
        });
      }

      Future<void> key(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      Finder focus() => find.byElementPredicate(
        (e) => e == FocusManager.instance.primaryFocus!.context,
      );
      const right = LogicalKeyboardKey.arrowRight;
      const down = LogicalKeyboardKey.arrowDown;
      const select = LogicalKeyboardKey.select;
      Future<void> open(String label) async {
        final item = find.widgetWithText(GcNavigationItem, label);
        for (var i = 0; i < 6; i++) {
          if (find
              .descendant(of: item, matching: focus())
              .evaluate()
              .isNotEmpty)
            break;
          await key(right);
        }
        expect(find.descendant(of: item, matching: focus()), findsOneWidget);
        visible(item);
        expect(tester.getSize(item).height, greaterThanOrEqualTo(48));
        await key(select);
      }

      final shelf = find.byKey(const ValueKey(HomeShelf.unfinished));
      final cards = find.descendant(
        of: shelf,
        matching: find.byType(GcPosterCard),
      );
      if (scale == 1) {
        visible(shelf);
        visible(cards.first);
        visible(
          find.descendant(of: shelf, matching: find.text('Rating 8.1')).first,
        );
        visible(find.text('Favourite channels'));
        expect(find.text('Favourite channels').hitTestable(), findsOneWidget);
      }
      await capture('home');
      await open('Live TV');
      await key(right);
      GcTimeline guide() => tester.widget<GcTimeline>(find.byType(GcTimeline));
      expect(guide().focusNode.hasPrimaryFocus, isTrue);
      await key(select);
      expect(player.commands, ['open']);
      visible(find.text('Synthetic picture'));
      final rows = guide().rows;
      if (tv) expect(rows, hasLength(scale == 1 ? 6 : 4));
      for (final row in rows) {
        visible(find.byKey(row.key!));
      }
      await capture('live');
      if (['1080p', 'enlarged', 'large', 'desktop'].contains(name)) {
        for (var i = 0; i < 10; i++) {
          await key(down);
        }
        expect(guide().description, contains('Station 10'));
        visible(find.byKey(guide().rows.last.key!));
        await capture('live-scrolled');
        await back();
        expect(guide().focusNode.hasPrimaryFocus, isFalse);
        for (var i = 0; i < 12; i++) {
          await key(down);
        }
        visible(focus());
        expect(
          find.descendant(of: focus(), matching: find.text('Region 11')),
          findsOneWidget,
        );
        await capture('groups');
        await back();
        expect(player.commands, ['open', 'stop']);
        await back();
        expect(find.text('Explore'), findsOneWidget);
        for (final section in ['Movies', 'Series']) {
          await open(section);
          await key(right);
          for (var i = 0; i < 3; i++) {
            await key(down);
          }
          expect(
            find.descendant(of: find.byType(GcCollection), matching: focus()),
            findsOneWidget,
          );
          visible(focus());
          await capture(section);
          await back();
          await back();
          expect(find.text('Explore'), findsOneWidget);
        }
        await open('Search');
        final field = find.byType(GcTextField);
        visible(field);
        await tester.enterText(field, 'Coastal');
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(find.byType(GcPosterCard), findsWidgets);
        await key(down);
        visible(focus());
        expect(
          find.descendant(of: find.byType(GcResultRow), matching: focus()),
          findsOneWidget,
        );
        await capture('search');
        await back();
        await open('Settings');
        visible(find.text('Manage groups'));
        await capture('settings');
        await key(select);
        expect(find.text('Choose a library'), findsOneWidget);
        await back();
        if (scale > 1) {
          final reset = find.widgetWithText(GcButton, 'Reset navigation');
          expect(reset.hitTestable(), findsNothing);
          for (var i = 0; i < 8; i++) {
            if (tester.widget<GcButton>(reset).focusNode!.hasPrimaryFocus) {
              break;
            }
            await key(down);
          }
          expect(
            tester.widget<GcButton>(reset).focusNode!.hasPrimaryFocus,
            isTrue,
          );
          visible(reset);
          await capture('settings-scrolled');
          await key(select);
          expect(find.text('Reset navigation?'), findsOneWidget);
          await back();
          expect(
            tester.widget<GcButton>(reset).focusNode!.hasPrimaryFocus,
            isTrue,
          );
          visible(reset);
        }
        await back();
        expect(find.text('Explore'), findsOneWidget);
        await key(down);
        for (var i = 0; i < 9; i++) {
          await key(right);
        }
        expect(find.descendant(of: shelf, matching: focus()), findsOneWidget);
        visible(focus());
        await capture('home-scrolled');
        if (scale > 1) {
          final opener = tester
              .widgetList<GcPosterCard>(cards)
              .singleWhere((card) => card.focusNode!.hasPrimaryFocus);
          await key(select);
          expect(find.text('Start over'), findsOneWidget);
          await back();
          expect(opener.focusNode!.hasPrimaryFocus, isTrue);
          visible(focus());
        }
        await key(down);
        expect(
          find.descendant(of: find.byType(GcChannelCard), matching: focus()),
          findsOneWidget,
        );
        visible(focus());
        await capture('channels');
      }
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      await tester.pumpAndSettle();
    });
  }

  for (final scale in [1.0, 1.5]) {
    testWidgets('seeded remote browsing at ${(100 * scale).round()}% text', (
      tester,
    ) async {
      const seed = 255;
      final random = Random(seed);
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1920, 1080);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final player = await mountHome(
        tester,
        true,
        _library(),
        FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
      );

      const right = LogicalKeyboardKey.arrowRight;
      const down = LogicalKeyboardKey.arrowDown;
      const select = LogicalKeyboardKey.select;
      const directions = [
        LogicalKeyboardKey.arrowUp,
        down,
        LogicalKeyboardKey.arrowLeft,
        right,
      ];
      final home = find.widgetWithText(GcPage, 'Explore');
      final viewport = tester.getRect(find.byType(GcApp));
      final trace = <String>[];
      var screen = 'Home';
      Finder focused() => find.byElementPredicate(
        (element) => element == FocusManager.instance.primaryFocus?.context,
      );
      bool hasFocus(Finder target) => find
          .descendant(of: target, matching: focused(), matchRoot: true)
          .evaluate()
          .isNotEmpty;
      final grid = find.byType(GcTimeline);
      GcTimeline? focusedGuide() => tester
          .widgetList<GcTimeline>(grid)
          .where((timeline) => timeline.focusNode.hasPrimaryFocus)
          .firstOrNull;
      DateTime? selectedStart(GcTimeline timeline) => timeline.rows
          .expand((row) => row.cells)
          .where((cell) => cell.selected)
          .firstOrNull
          ?.from;
      String reason() {
        final recent = trace.length > 20
            ? trace.skip(trace.length - 20)
            : trace;
        return 'Seed $seed, text $scale, $screen\n${recent.join('\n')}';
      }

      Future<void> press(LogicalKeyboardKey? key) async {
        final step = '${trace.length}: $screen · ${key?.keyLabel ?? 'Back'}';
        trace.add(step);
        if (key == null) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.sendKeyEvent(key);
        }
        await tester.pumpAndSettle();
        final node = FocusManager.instance.primaryFocus;
        final guide = focusedGuide();
        final selection = guide == null
            ? ''
            : ' · ${guide.description} · interval ${selectedStart(guide)}';
        trace[trace.length - 1] =
            '$step · ${node?.debugLabel ?? node?.context?.widget.runtimeType}$selection';
        expect(tester.takeException(), isNull, reason: reason());
        expect(node?.context?.mounted, isTrue, reason: reason());
        expect(node!.rect.overlaps(viewport), isTrue, reason: reason());
        if (hasFocus(find.byType(GcPosterCard)) ||
            hasFocus(find.byType(GcButton)) ||
            hasFocus(find.byType(GcNavigationItem))) {
          expect(viewport.contains(node.rect.center), isTrue, reason: reason());
        }
      }

      Future<void> returnHome(int forwardGuideMoves) async {
        void expectGroupFocus() => expect(
          find.descendant(of: focused(), matching: find.text('All visible')),
          findsOneWidget,
          reason: reason(),
        );

        for (
          var guide = focusedGuide();
          guide != null;
          guide = focusedGuide()
        ) {
          final before = selectedStart(guide);
          await press(null);
          if (focusedGuide() case final remaining?) {
            final after = selectedStart(remaining);
            expect(
              before != null && after != null && after.isBefore(before),
              isTrue,
              reason:
                  'Guide Back must move to an earlier interval. ${reason()}',
            );
            expect(
              forwardGuideMoves--,
              greaterThan(0),
              reason: 'More rewinds than forward guide moves. ${reason()}',
            );
          } else {
            expectGroupFocus();
          }
        }
        if (player.commands.lastOrNull == 'open') {
          await press(null);
          expect(player.commands.last, 'stop', reason: reason());
        }
        final collection = find.byType(GcCollection);
        if (hasFocus(collection)) {
          await press(null);
          expectGroupFocus();
        }
        if (home.evaluate().isEmpty) await press(null);
        expect(home, findsOneWidget, reason: reason());
      }

      for (final (name, symbol) in [
        ('Live TV', GcSymbol.live),
        ('Movies', GcSymbol.movies),
        ('Series', GcSymbol.series),
        ('Search', GcSymbol.search),
        ('Settings', GcSymbol.settings),
        ('Home', GcSymbol.home),
      ]) {
        screen = name;
        if (symbol != GcSymbol.home) {
          final item = find.widgetWithText(GcNavigationItem, name);
          for (var move = 0; move < 6 && !hasFocus(item); move++) {
            await press(right);
          }
          expect(hasFocus(item), isTrue, reason: reason());
          await press(select);
          if (symbol == GcSymbol.search) {
            final field = find.byType(GcTextField);
            await tester.enterText(field, 'Coastal');
            await tester.pump(const Duration(seconds: 1));
            await tester.pumpAndSettle();
            await press(down);
          } else if (symbol == GcSymbol.live ||
              symbol == GcSymbol.movies ||
              symbol == GcSymbol.series) {
            expect(
              tester.widget<GcBrowseShell>(find.byType(GcBrowseShell)).section,
              symbol,
              reason: reason(),
            );
            await press(right);
            if (symbol == GcSymbol.live) await press(select);
          } else if (symbol == GcSymbol.settings) {
            final manage = find.widgetWithText(GcButton, 'Manage groups');
            final startedOnManage = hasFocus(manage);
            await press(LogicalKeyboardKey.arrowUp);
            stdout.writeln(
              'Settings Up (seed $seed, text $scale): '
              'started on Manage groups=$startedOnManage, '
              'reached menu=${hasFocus(find.byType(GcNavigationItem))}, '
              'still on Manage groups=${hasFocus(manage)}.',
            );
          }
        } else {
          await press(down);
        }

        final visited = <(FocusNode, DateTime?, String?)>{};
        var forwardGuideMoves = 0;
        for (var move = 0; move < 28; move++) {
          final poster = hasFocus(find.byType(GcPosterCard));
          final reset = hasFocus(
            find.widgetWithText(GcButton, 'Reset navigation'),
          );
          if (random.nextInt(5) == 0 && (poster || reset)) {
            final opener = FocusManager.instance.primaryFocus;
            await press(select);
            if (reset) {
              expect(
                find.text('Reset navigation?'),
                findsOneWidget,
                reason: reason(),
              );
            }
            expect(
              FocusManager.instance.primaryFocus,
              isNot(same(opener)),
              reason: reason(),
            );
            await press(null);
            expect(
              FocusManager.instance.primaryFocus,
              same(opener),
              reason: reason(),
            );
          } else {
            final direction = directions[random.nextInt(directions.length)];
            if (direction == right && focusedGuide() != null) {
              forwardGuideMoves++;
            }
            await press(direction);
          }
          final timeline = focusedGuide();
          visited.add((
            FocusManager.instance.primaryFocus!,
            timeline == null ? null : selectedStart(timeline),
            timeline?.description,
          ));
        }
        expect(visited.length, greaterThan(1), reason: reason());
        await returnHome(forwardGuideMoves);
      }
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      await tester.pumpAndSettle();
    });
  }
}
