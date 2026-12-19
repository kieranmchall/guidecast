import 'dart:async';
import 'dart:convert';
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
const _missing = 'Drift beyond the distant shores of the northern sea';
const _failed = 'Nightfall', _late = 'Dusk', _unratedShow = 'Islands';

void _movies(LocalDatabase db, {bool refresh = false}) {
  db.beginSection(LibraryKind.movies)
    ..stage([
      ListingRow(
        '1',
        _film,
        format: 'mp4',
        year: '2024',
        rating: refresh ? null : '8.2',
        artwork: '/movie.png',
      ),
      ListingRow('2', _missing, format: 'mp4', year: '2021'),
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
        rating: '7.5',
        artwork: '/series.png',
      ),
      ListingRow('2', _unratedShow),
    ])
    ..commit(success: homeDate);
  db.cacheEpisodes('1', _series, [
    EpisodeRow('7', 'The lighthouse', format: 'mkv', season: 2, number: 1),
  ]);
  for (final kind in [LibraryKind.movies, LibraryKind.series]) {
    db.save(LibraryKey(kind, '1'), enabled: true);
    db.save(LibraryKey(kind, '2'), enabled: true);
  }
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
  HomeShelf shelf = HomeShelf.unfinished,
}) async {
  final stride = tester.view.physicalSize.width.toInt();
  int offset(String title) {
    final text = find.descendant(
      of: library ? find.byType(GcCollection) : find.byKey(ValueKey(shelf)),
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
      '$platform late movie details refresh Home before the first press',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final dir = Directory.systemTemp.createTempSync('late_rating_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final db = openLocalDatabase('${dir.path}/library.sqlite');
        db.beginSection(LibraryKind.live).commit(success: homeDate);
        db.beginSection(LibraryKind.series).commit(success: homeDate);
        db.beginSection(LibraryKind.movies)
          ..stage([ListingRow('1', _film, format: 'mp4')])
          ..commit(success: homeDate);
        final movie = ProgressKey.movie('1');
        const position = Duration(minutes: 3);
        db.progress.begin(movie).save(WatchProgress.resume(position, homeDate));
        final details = Completer<NetworkResponse>();
        final network = FakeNetworkTransport((_, _) => details.future);
        final player = await mountHome(tester, tv, db, network);

        // Leave the library while its movie details are still in flight.
        await tester.tap(find.widgetWithText(GcNavigationItem, 'Movies'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(_film));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('Loading movie details…'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Home'));
        await tester.pumpAndSettle();
        final card = _card(_film);
        final opener = tester.widget<GcPosterCard>(card).focusNode!;
        opener.requestFocus();
        await tester.pumpAndSettle();
        final rating = find.descendant(
          of: card,
          matching: find.text('Rating 8.4'),
        );
        expect(rating, findsNothing);

        details.complete(
          NetworkResponse(
            200,
            NetworkHeaders({}),
            Stream.value(
              utf8.encode('{"info":{"rating":"8.4","plot":"Daybreak."}}'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(db.unfinishedTitles(1).single.rating, '8.4');
        expect(rating, findsOneWidget);
        expect(opener.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pumpAndSettle();
        expect(find.text('Daybreak.'), findsOneWidget);
        expect(
          find.widgetWithText(GcButton, 'Resume from 03:00'),
          findsOneWidget,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(opener.hasPrimaryFocus, isTrue);
        expect(db.progress.read(movie)!.position, position);
        expect(player.commands, isEmpty);
        expect(network.requests, 1);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );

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
        Finder caption(Pattern text) =>
            find.descendant(of: _shelf, matching: find.textContaining(text));
        expect(caption('Rating 8.2'), findsOneWidget);
        expect(caption('Rating 7.5'), findsOneWidget);
        expect(caption('Rating'), findsNWidgets(2));
        expect(
          caption(
            RegExp(
              '202[145]|Movie|Series|The lighthouse|Episode|Resume from|[0-9]:[0-9]',
            ),
          ),
          findsNothing,
        );
        poster(_series).focusNode!.requestFocus();
        const mixed = {
          _film: _Art.film,
          _series: _Art.series,
          _missing: _Art.fallback,
          _failed: _Art.fallback,
          _late: _Art.fallback,
        };
        await _checkFrame(tester, '$platform-continue-mixed', mixed);

        // Identical listing IDs must resolve to the correct family even
        // when the same title is displayed on several shelves.
        for (final (shelf, label, art, detail) in [
          (HomeShelf.movies, _film, _Art.film, '2024 · Rating 8.2'),
          (HomeShelf.series, _series, _Art.series, '2025 · Rating 7.5'),
        ]) {
          final group = find.byKey(ValueKey(shelf));
          final card = find.descendant(
            of: group,
            matching: find.widgetWithText(GcPosterCard, label),
          );
          expect(
            find.descendant(of: card, matching: find.text(detail)),
            findsOneWidget,
          );
          tester.widget<GcPosterCard>(card).focusNode!.requestFocus();
          await tester.pumpAndSettle();
          await tester.ensureVisible(group);
          await _checkFrame(tester, '$platform-favourite-${shelf.name}', {
            label: art,
            (shelf == HomeShelf.movies ? _missing : _unratedShow):
                _Art.fallback,
          }, shelf: shelf);
        }
        poster(_series).focusNode!.requestFocus();
        await tester.pumpAndSettle();
        await tester.ensureVisible(_shelf);
        await tester.pumpAndSettle();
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
        expect(find.textContaining('Rating 8.2'), findsNothing);
        expect(caption('Rating 7.5'), findsOneWidget);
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
          await tester.tap(find.text('Favourites'));
          await tester.pumpAndSettle();
          await _checkFrame(
            tester,
            '$platform-favourites-group-$section',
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
        final reopened = openLocalDatabase(path);
        final relaunched = await mountHome(tester, tv, reopened, network());
        expect(order(), reordered);
        final saved = reopened.unfinishedTitles(5);
        expect(saved.first.position, const Duration(minutes: 32));
        final episode = saved.singleWhere((row) => row.episodeId == '7');
        expect(episode.episodeTitle, 'The lighthouse');
        expect(episode.position, const Duration(minutes: 2));
        expect(caption('Rating 7.5'), findsOneWidget);
        expect(caption('Rating 8.2'), findsNothing);
        expect(caption('Resume from'), findsNothing);
        await _checkFrame(tester, '$platform-continue-relaunched', updated);
        expect(relaunched.commands, isEmpty);
        await close();
      },
    );
  }
}
