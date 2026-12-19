import 'dart:async';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Offset, Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_domain/home.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';

import 'home_fixture.dart';
import 'poster_fixture.dart';

const _film = 'Sunrise', _series = 'Harbour';
const _missing = 'Drift', _failed = 'Nightfall', _late = 'Dusk';

void _movies(LocalDatabase db, {bool refresh = false}) {
  db.beginSection(LibraryKind.movies)
    ..stage([
      ListingRow(
        '1',
        _film,
        format: 'mp4',
        year: '2024',
        artwork: '/movie.png',
      ),
      ListingRow('2', _missing, format: 'mp4'),
      ListingRow('3', _failed, format: 'mp4', artwork: '/failed.png'),
      ListingRow(
        '4',
        _late,
        format: 'mp4',
        artwork: refresh ? '/movie.png' : '/late.png',
      ),
    ])
    ..commit(success: homeDate);
}

void _seed(LocalDatabase db) {
  db.beginSection(LibraryKind.live).commit(success: homeDate);
  _movies(db);
  db.cacheMovie('2', _missing, TitleExtras(summary: 'A journey.'));
  db.cacheMovie('3', _failed, TitleExtras(summary: 'After sunset.'));
  // Intentionally reuse the film ID. The episode needs the series listing.
  db.beginSection(LibraryKind.series)
    ..stage([
      GroupRow('g', 'Drama'),
      ListingRow(
        '1',
        _series,
        groups: ['g'],
        year: '2025',
        artwork: '/series.png',
      ),
    ])
    ..commit(success: homeDate);
  db.cacheEpisodes('1', _series, [
    EpisodeRow('7', 'The lighthouse', format: 'mkv', season: 2, number: 1),
  ]);
  final keys = [
    ProgressKey.movie('1'),
    ProgressKey.episode('1', '7'),
    for (final id in ['2', '3', '4']) ProgressKey.movie(id),
  ];
  for (final (i, key) in keys.indexed) {
    db.progress
        .begin(key)
        .save(
          WatchProgress.resume(
            Duration(minutes: i + 1),
            homeDate.subtract(Duration(minutes: i)),
          ),
        );
  }
}

enum _Art { film, series, fallback }

Finder get _shelf => find.byKey(const ValueKey(HomeShelf.unfinished));
Finder _card(String title) => find.descendant(
  of: _shelf,
  matching: find.widgetWithText(GcPosterCard, title),
);

// Sample the actual decoded image above each title. The native decoder can
// still be working when the widget clock has settled.
Future<void> _checkFrame(
  WidgetTester tester,
  String name,
  Map<String, _Art> expected, {
  bool library = false,
}) async {
  final stride = tester.view.physicalSize.width.toInt();
  int offset(String title) {
    final text = find.descendant(
      of: library ? find.byType(GcCollection) : _shelf,
      matching: find.text(title),
    );
    final label = tester.getRect(text);
    return ((label.top - 38).round() * stride + label.center.dx.round()) * 4;
  }

  for (var attempt = 0; attempt < 20; attempt++) {
    await tester.pumpAndSettle();
    final shot = captureImage(tester.element(find.byType(GcApp)));
    final pixels = (await tester.runAsync(() async {
      final image = await shot;
      final bytes = (await image.toByteData())!.buffer.asUint8List();
      image.dispose();
      return bytes;
    }))!;
    _Art sample(String title) {
      final index = offset(title);
      final contrast = pixels[index] - pixels[index + 2];
      if (contrast > 120) return _Art.film;
      if (contrast < -120) return _Art.series;
      return _Art.fallback;
    }

    final actual = {for (final title in expected.keys) title: sample(title)};
    if (actual.entries.every((e) => e.value == expected[e.key]) ||
        attempt == 19) {
      expect(actual, expected, reason: name);
      final folder = Platform.environment['GUIDECAST_EVIDENCE'];
      if (folder != null) {
        await tester.runAsync(
          () async =>
              File('$folder/$name.rgba.gz').writeAsBytes(gzip.encode(pixels)),
        );
      }
      return;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHomeFonts);
  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform Continue Watching keeps the right posters after scroll, refresh and relaunch',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final dir = Directory.systemTemp.createTempSync('continue_posters_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = '${dir.path}/library.sqlite';
        final db = openLocalDatabase(path);
        _seed(db);
        final delayed = Completer<NetworkResponse>();
        NetworkResponse reply(List<int> bytes) =>
            NetworkResponse(200, NetworkHeaders({}), Stream.value(bytes));
        final paths = <String>{};
        FakeNetworkTransport network() =>
            FakeNetworkTransport((request, _) async {
              paths.add(request.uri.path);
              return switch (request.uri.path) {
                '/movie.png' => reply(coral),
                '/series.png' => reply(blue),
                '/late.png' => delayed.future,
                _ => throw NetworkFailure.offline,
              };
            });
        final player = await mountHome(tester, tv, db, network());
        expect(paths, {
          '/movie.png',
          '/series.png',
          '/failed.png',
          '/late.png',
        });
        GcPosterCard poster(String label) =>
            tester.widget<GcPosterCard>(_card(label));
        Iterable<String> order() => tester
            .widgetList<GcPosterCard>(
              find.descendant(of: _shelf, matching: find.byType(GcPosterCard)),
            )
            .map((p) => p.label);
        expect(order(), [_film, _series, _missing, _failed, _late]);
        expect(poster(_film).poster.detail, '2024');
        expect(poster(_series).poster.detail, '2025');
        expect(poster(_series).resume, (
          item: 'The lighthouse',
          progress: 'Resume from 02:00',
        ));
        poster(_series).focusNode!.requestFocus();
        const mixed = {
          _film: _Art.film,
          _series: _Art.series,
          _missing: _Art.fallback,
          _failed: _Art.fallback,
          _late: _Art.fallback,
        };
        await _checkFrame(tester, '$platform-continue-mixed', mixed);

        // Scroll out and immediately back while the last request is in flight.
        final center = tester.getCenter(_card(_series));
        for (final amount in [950.0, -950.0, 1150.0, -1150.0]) {
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: center,
              scrollDelta: Offset(0, amount),
            ),
          );
          await tester.pump();
          expect(
            _card(_series).hitTestable(),
            amount > 0 ? findsNothing : findsOneWidget,
          );
        }
        await _checkFrame(tester, '$platform-continue-scroll', mixed);
        _movies(db, refresh: true);
        db.progress
            .begin(ProgressKey.movie('4'))
            .save(
              WatchProgress.resume(
                const Duration(minutes: 32),
                homeDate.add(const Duration(seconds: 1)),
              ),
            );
        await tester.pumpAndSettle();
        delayed.complete(reply(blue));
        await tester.pumpAndSettle();
        final updated = {...mixed, _late: _Art.film};
        const reordered = [_late, _film, _series, _missing, _failed];
        expect(order(), reordered);
        expect(poster(_series).focusNode!.hasPrimaryFocus, isTrue);
        await _checkFrame(tester, '$platform-continue-reordered', updated);

        for (final (label, time) in [(_missing, '03:00'), (_failed, '04:00')]) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pumpAndSettle();
          expect(poster(label).focusNode!.hasPrimaryFocus, isTrue);
          await tester.sendKeyEvent(
            tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
          );
          await tester.pumpAndSettle();
          expect(
            find.widgetWithText(GcButton, 'Resume from $time'),
            findsOneWidget,
          );
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(poster(label).focusNode!.hasPrimaryFocus, isTrue);
        }
        final group = LibraryKey(LibraryKind.series, 'g');
        db.setProtected(group, enabled: true);
        await tester.pumpAndSettle();
        expect(find.text(_series, skipOffstage: false), findsNothing);
        expect(
          find.bySemanticsLabel(RegExp('Harbour|The lighthouse')),
          findsNothing,
        );
        await _checkFrame(
          tester,
          '$platform-continue-locked',
          {...updated}..remove(_series),
        );
        db.setProtected(group, enabled: false);
        await tester.pumpAndSettle();
        for (final section in ['Movies', 'Series', 'Home']) {
          final target = find.byType(GcBrowseShell).evaluate().isEmpty
              ? find.widgetWithText(GcNavigationItem, section)
              : find.byTooltip(section);
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
          if (section == 'Home') break;
          await _checkFrame(
            tester,
            '$platform-continue-library-$section',
            section == 'Movies' ? {_film: _Art.film} : {_series: _Art.series},
            library: true,
          );
        }
        await _checkFrame(tester, '$platform-continue-reopened', updated);
        Future<void> close() async {
          await tester.pumpWidget(
            const GcApp(home: GcStatus(message: 'Closed')),
          );
          await tester.pumpAndSettle();
        }

        expect(player.commands, isEmpty);
        await close();
        final relaunched = await mountHome(
          tester,
          tv,
          openLocalDatabase(path),
          network(),
        );
        expect(order(), reordered);
        expect(poster(_late).resume?.progress, 'Resume from 32:00');
        expect(poster(_series).resume, (
          item: 'The lighthouse',
          progress: 'Resume from 02:00',
        ));
        await _checkFrame(tester, '$platform-continue-relaunched', updated);
        expect(relaunched.commands, isEmpty);
        await close();
      },
    );
  }
}
