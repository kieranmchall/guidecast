import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Offset, Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/windows_search.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/search.dart';
import 'package:library_presentation/search.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:protection_presentation/protection_presentation.dart'
    show ProtectionGate;

import 'home_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadHomeFonts();
    // Flutter's Windows theme asks for Segoe UI. Supply the pinned SDK
    // typeface in the test process so absent system fonts cannot yield boxes.
    Future<ByteData> font(String name) async {
      final file = File(
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
      );
      return ByteData.sublistView(await file.readAsBytes());
    }

    await (FontLoader('Segoe UI')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
  });
  final windows = TargetPlatformVariant.only(
    TargetPlatformVariant.desktop().values.singleWhere(
      (platform) => platform.name == 'windows',
    ),
  );
  testWidgets('Windows reader shutdown failure keeps reset pending for retry', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.reset);
    final db = MemoryDatabase();
    addTearDown(db.close);
    for (final kind in LibraryKind.values) {
      db.beginSection(kind)
        ..stage([ListingRow('1', 'Coast')])
        ..commit(success: homeDate);
    }
    var releases = 0;
    await mountHome(
      tester,
      false,
      db,
      FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
      openSearch: (store) => StoredSearch(
        store,
        session: (
          index: store.search,
          close: () async {
            releases++;
            throw DatabaseFailure.storage;
          },
        ),
      ),
    );
    tester.widget<ProtectionGate>(find.byType(ProtectionGate)).reset();
    await tester.pumpAndSettle();
    expect(db.resetPending, isTrue);
    expect(db.count(LibraryKind.movies), 1);
    expect(find.textContaining('(AC425)'), findsOneWidget);
    await tester.tap(find.text('Retry reset'));
    await tester.pumpAndSettle();
    expect(releases, 1);
    expect(db.count(LibraryKind.movies), isNull);
    expect(db.resetPending, isFalse);
    await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
  }, variant: windows);

  for (final retained in [false, true]) {
    for (final reset in [false, true]) {
      final action = reset ? 'reset' : 'disposal';
      final mode = retained ? 'session' : 'one-shot';
      testWidgets(
        'Windows $mode library $action drains the active search before close',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(1280, 720);
          addTearDown(tester.view.reset);
          final root = Directory.systemTemp.createTempSync('library_search_');
          addTearDown(() => root.deleteSync(recursive: true));
          final path = '${root.path}/library.sqlite';
          final reads = <SearchSnapshotTiming>[];
          final db = openLocalDatabase(path, onSearchTiming: reads.add);
          addTearDown(db.close);
          for (final kind in LibraryKind.values) {
            db.beginSection(kind)
              ..stage([ListingRow('1', 'Coast')])
              ..commit(success: homeDate);
          }
          final network = FakeNetworkTransport(
            (_, _) => throw NetworkFailure.offline,
          );
          await mountHome(
            tester,
            false,
            db,
            network,
            openSearch: retained ? windowsSearch : StoredSearch.new,
          );
          await tester.tap(find.text('Search').hitTestable().first);
          await tester.pumpAndSettle();
          final search = tester
              .widget<LibrarySearch>(find.byType(LibrarySearch))
              .source;
          final hit = (
            kind: SearchKind.movie,
            id: '1',
            title: 'Coast',
            channel: null,
            start: null,
            slot: null,
          );
          expect(search.allows(hit), isTrue);
          // The first page runs in a real SQLite isolate. Pump only Flutter
          // microtasks until the host has retired its source and unmounted.
          final queued = expectLater(
            search.read(SearchQuery('coast')).single,
            throwsA(SearchFailure.closed),
          );
          if (reset) {
            tester.widget<ProtectionGate>(find.byType(ProtectionGate)).reset();
            expect(search.allows(hit), isFalse);
          }
          await tester.pumpWidget(
            const GcApp(home: GcStatus(message: 'Closed')),
          );
          expect(reads, isEmpty);
          expect(search.allows(hit), isFalse);
          expect(db.resetPending, reset);
          expect(db.count(LibraryKind.movies), 1);
          var closed = false;
          db.changes.listen((_) {}, onDone: () => closed = true);
          for (var i = 0; i < 200 && !closed; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump();
          }
          expect(closed, isTrue);
          expect(reads, hasLength(1));
          await queued;
          expect(() => db.resetPending, throwsA(DatabaseFailure.closed));
          expect(network.requests, 0);
          expect(File('$path-wal').existsSync(), isFalse);
          expect(File('$path-shm').existsSync(), isFalse);
          final renamed = File(path).renameSync('${root.path}/reopened.sqlite');
          final reopened = openLocalDatabase(renamed.path);
          addTearDown(reopened.close);
          expect(reopened.resetPending, isFalse);
          expect(reopened.count(LibraryKind.movies), reset ? isNull : 1);
        },
        variant: windows,
      );
    }
  }
  for (final percent in [100, 150]) {
    for (final kind in LibraryKind.values) {
      testWidgets('Windows ${kind.name} pointer and keyboard at $percent%', (
        tester,
      ) async {
        // The same physical monitor leaves a smaller logical workspace at
        // 150%. Changing the font scale alone would not exercise this.
        const monitor = Size(1920, 1080);
        tester.view.physicalSize = monitor;
        tester.view.devicePixelRatio = percent / 100;
        addTearDown(tester.view.reset);

        final db = MemoryDatabase();
        for (final section in LibraryKind.values) {
          db.beginSection(section)
            ..stage([
              GroupRow('g', 'Documentaries'),
              ListingRow(
                '1',
                'Coast',
                groups: ['g'],
                guideId: section == LibraryKind.live ? 'a' : null,
                format: section == LibraryKind.movies ? 'mp4' : null,
              ),
            ])
            ..commit(success: homeDate);
        }
        db.cacheMovie('1', 'Coast', TitleExtras(summary: 'A voyage.'));
        db.cacheEpisodes('1', 'Coast', [
          EpisodeRow('2', 'Pilot', season: 1, number: 1, format: 'mkv'),
        ]);
        final player = await mountHome(
          tester,
          false,
          db,
          FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
        );
        final app = find.byType(GcApp);
        expect(tester.getSize(app), monitor / (percent / 100));

        Future<void> key(LogicalKeyboardKey value) async {
          await tester.sendKeyEvent(value);
          await tester.pumpAndSettle();
        }

        Finder visible(String text) {
          final label = find.text(text).hitTestable();
          expect(label, findsOneWidget, reason: text);
          final bounds = tester.getRect(label);
          expect(bounds.intersect(tester.getRect(app)), bounds, reason: text);
          return label;
        }

        Future<void> click(String text) async {
          await tester.tap(visible(text));
          await tester.pumpAndSettle();
        }

        void focused(String text) {
          final node = FocusManager.instance.primaryFocus!.context!;
          expect(
            find.descendant(
              of: find.byWidget(node.widget),
              matching: visible(text),
            ),
            findsOneWidget,
            reason: text,
          );
        }

        Future<void> capture(String stage) async {
          final output = Platform.environment['GUIDECAST_EVIDENCE'];
          if (output == null) return;
          final shot = captureImage(tester.element(app));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = await image.toByteData();
            image.dispose();
            await File('$output/windows-$percent-${kind.name}-$stage.rgba.gz')
                .writeAsBytes(gzip.encode(bytes!.buffer.asUint8List()));
          });
        }

        const enter = LogicalKeyboardKey.enter;
        const back = LogicalKeyboardKey.escape;
        if (kind == LibraryKind.live) {
          await click('Live TV');
          await click('Coastal news');
          final timeline = tester.widget<GcTimeline>(find.byType(GcTimeline));
          expect(timeline.focusNode.hasFocus, isTrue);
          expect(player.commands, ['open']);
          // The moving picture is intentionally inside IgnorePointer.
          // Its parent button owns the hit target, including the picture centre.
          final preview = find.byKey(timeline.openPreview!.key).hitTestable();
          void checkPreview() {
            expect(preview, findsOneWidget);
            final picture = find.descendant(
              of: preview,
              matching: find.text('Synthetic picture'),
            );
            expect(picture, findsOneWidget);
            final bounds = tester.getRect(preview);
            expect(bounds.intersect(tester.getRect(app)), bounds);
            expect(bounds.contains(tester.getCenter(picture)), isTrue);
          }

          checkPreview();
          await capture('preview');
          await tester.tap(preview);
          await tester.pumpAndSettle();
          // The theatre retains the guide below the modal without letting it
          // receive keyboard focus or pointer input.
          expect(find.byType(GcTimeline), findsOneWidget);
          expect(find.byType(GcTimeline).hitTestable(), findsNothing);
          expect(timeline.focusNode.hasFocus, isFalse);
          expect(
            tester.widget<GcVideoSlot>(find.byType(GcVideoSlot)).fullScreen,
            isTrue,
          );
          expect(player.commands, ['open']);
          await capture('expanded');
          await tester.pump(GcVideoSlot.inactivity);
          await tester.pumpAndSettle();
          await key(back);
          expect(find.byType(GcTimeline), findsOneWidget);
          expect(timeline.focusNode.hasFocus, isTrue);
          expect(player.commands, ['open']);
          checkPreview();
          await key(enter);
          expect(
            tester.widget<GcVideoSlot>(find.byType(GcVideoSlot)).fullScreen,
            isTrue,
          );
          expect(player.commands, ['open']);
          await tester.pump(GcVideoSlot.inactivity);
          await tester.pumpAndSettle();
          await key(back);
          checkPreview();
          expect(timeline.focusNode.hasFocus, isTrue);
          await key(back);
          await key(back);
        } else {
          final episode = kind == LibraryKind.series;
          await click(episode ? 'Series' : 'Movies');
          await click('Coast');
          if (episode) {
            await click('Season 1');
            focused('Episode 1 · Pilot');
            await key(enter);
          }
          focused(episode ? 'Play episode' : 'Play');
          await key(enter);
          expect(player.commands, ['open']);
          player.advance(
            const Duration(minutes: 1),
            duration: const Duration(minutes: 4),
          );
          await tester.pumpAndSettle();
          await key(LogicalKeyboardKey.space);
          await key(LogicalKeyboardKey.arrowDown);
          focused('Resume');
          await key(LogicalKeyboardKey.arrowUp);
          expect(
            tester
                .widget<GcSeekBar>(find.byType(GcSeekBar))
                .controller
                .focus
                .hasFocus,
            isTrue,
          );
          await key(LogicalKeyboardKey.arrowRight);
          expect(player.seeks, [const Duration(seconds: 70)]);
          // The scripted engine publishes position alone upon seek. Supply
          // its next complete media sample, as a native player would.
          Future<void> reportPosition() async {
            player.advance(
              player.seeks.last,
              duration: const Duration(minutes: 4),
            );
            await tester.pumpAndSettle();
          }

          await reportPosition();
          await capture('focus');
          focused('Resume');
          visible('Audio and subtitles');
          final bar = tester.getRect(find.byKey(const ValueKey('seek-track')));
          await tester.tapAt(bar.centerLeft + Offset(bar.width * .75, 0));
          await tester.pumpAndSettle();
          expect(player.seeks, [
            const Duration(seconds: 70),
            const Duration(minutes: 3),
          ]);
          await reportPosition();
          visible('3:00');
          visible('4:00');
          await capture('seek');
          await click('Resume');
          visible('Pause');
          await key(back);
          expect(player.commands, ['open']);
          await key(back);
          focused(episode ? 'Episode 1 · Pilot' : 'Coast');
        }
        expect(player.commands, ['open', 'stop']);
        expect(find.text('Synthetic picture'), findsNothing);
      }, variant: windows);
    }
  }
}
