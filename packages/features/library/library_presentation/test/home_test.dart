import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent, Offset;
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusNode, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_application/home.dart';
import 'package:library_domain/home.dart';
import 'package:library_domain/library_domain.dart';
import 'package:library_domain/search.dart';
import 'package:library_presentation/home.dart';

final class _MissingPoster implements GcPosterLoader {
  _MissingPoster([this.delay]);
  final Future<void>? delay;
  @override
  String? get detail => null;
  @override
  get load => (Future<void> released) async {
    await delay;
    return null;
  };
}

final class _Library implements HomeRepository {
  final updates = StreamController<void>.broadcast();
  @override
  Stream<void> get changes => updates.stream;
  bool broken = false;
  final rows = <HomeShelf, List<HomeCard>>{};

  @override
  List<HomeCard> read(HomeShelf shelf, int limit, {int offset = 0}) {
    if (broken && shelf == HomeShelf.movies)
      throw const HomeFailure(HomeShelf.movies, HistoryCause.storage);
    return rows[shelf]?.skip(offset).take(limit).toList() ?? const [];
  }
}

HomeCard _card(
  String name, {
  GroupFamily family = GroupFamily.movies,
  String? episode,
  Duration? progress,
}) => (
  item: (family: family, id: name),
  title: name,
  rating: null,
  format: progress == null ? null : 'mp4',
  position: progress,
  episode: episode,
  episodeTitle: episode,
);

Future<void> _capture(
  WidgetTester tester,
  String platform,
  String stage,
) async {
  final directory = Platform.environment['GUIDECAST_EVIDENCE'];
  if (directory == null) return;
  final shot = captureImage(tester.element(find.byType(GcApp)));
  await tester.runAsync(() async {
    final image = await shot;
    final bytes = await image.toByteData();
    image.dispose();
    await File('$directory/$platform-home-$stage.rgba.gz')
        .writeAsBytes(gzip.encode(bytes!.buffer.asUint8List()));
  });
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    Future<ByteData> font(String name) async {
      final file = File(
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
      );
      return ByteData.sublistView(await file.readAsBytes());
    }

    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  testWidgets('wide desktop opens a trailing poster unless relocked', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(3840, 900);
    addTearDown(tester.view.reset);
    final data = _Library();
    addTearDown(data.updates.close);
    final fallback = FocusNode();
    addTearDown(fallback.dispose);
    final movies = List.generate(80, (i) => _card('Film $i'));
    data.rows[HomeShelf.movies] = movies;
    var allowed = true;
    final launches = <HomeCard>[];
    await tester.pumpWidget(
      GcApp(
        home: GcPage(
          title: 'Home',
          body: HomeShelves(
            feed: ObserveHome(data, (_) => allowed),
            poster: (_) => _MissingPoster(),
            fallback: fallback,
            open: (_, card) async {
              launches.add(card);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final first = tester.getCenter(find.text('Film 0'));
    final step = tester.getCenter(find.text('Film 1')).dx - first.dx;
    await tester.sendEventToBinding(
      PointerScrollEvent(position: first, scrollDelta: Offset(10 * step, 0)),
    );
    await tester.pumpAndSettle();
    final edge = find.text('Film 30').hitTestable();
    expect(edge, findsOneWidget);
    await tester.tap(edge);
    await tester.pumpAndSettle();
    expect(launches, [movies[30]]);
    await _capture(tester, 'wide', 'trailing');
    allowed = false;
    await tester.tap(edge);
    await tester.pumpAndSettle();
    expect(launches, [movies[30]]);
    expect(find.byType(GcPosterCard), findsNothing);
  });

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    for (final (width, scale) in [(1280, 1.0), (1280, 1.5), (480, 1.5)]) {
      testWidgets('$platform favourite channels at $width and $scale', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width.toDouble(), 900);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final data = _Library();
        addTearDown(data.updates.close);
        final fallback = FocusNode();
        addTearDown(fallback.dispose);
        const name = 'Harbour regional news and weather';
        final channels = List.generate(
          33,
          (i) => _card(i == 0 ? name : 'Station $i', family: GroupFamily.live),
        );
        final opened = <HomeCard>[];
        data.rows[HomeShelf.unfinished] = [
          _card('Morning light', progress: const Duration(minutes: 2)),
        ];
        data.rows[HomeShelf.movies] = [_card('Across the water')];
        data.rows[HomeShelf.channels] = channels.take(1).toList();
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Home',
              body: HomeShelves(
                feed: ObserveHome(data, (_) => true),
                poster: (_) => _MissingPoster(),
                fallback: fallback,
                open: (_, card) async {
                  opened.add(card);
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final cards = find.byType(GcChannelCard);
        final first = find.widgetWithText(GcChannelCard, name);
        final poster = find.widgetWithText(GcPosterCard, 'Across the water');
        final posterSize = tester.getSize(poster);
        final size = tester.getSize(first);
        for (final count in [1, 3, channels.length]) {
          data.rows[HomeShelf.channels] = channels.take(count).toList();
          data.updates.add(null);
          await tester.pumpAndSettle();
          final node = tester.widget<GcChannelCard>(first).focusNode!;
          node.requestFocus();
          await tester.pumpAndSettle();
          expect(node.hasPrimaryFocus, isTrue);
          expect(opened, isEmpty);
          await _capture(tester, platform, 'channels-$width-$scale-$count');
          expect(tester.getSize(first), size);
          expect(tester.getSize(poster), posterSize);
          expect(tester.getTopLeft(first).dx, tester.getTopLeft(poster).dx);
          expect(find.bySemanticsLabel(RegExp(name)), findsOneWidget);
          expect(
            find.descendant(of: first, matching: find.text('Watch live')),
            findsOneWidget,
          );
          final left = tester.getTopLeft(first).dx;
          final right = width - left;
          expect(tester.getRect(first).right, lessThanOrEqualTo(right));
          if (width == 1280 && scale == 1.0) {
            expect(size.height, lessThan(posterSize.height / 2));
            if (count == 3) {
              expect(
                tester.getRect(cards.last).right,
                lessThan(right - size.width),
              );
            } else if (count > 3) {
              expect(
                tester.getRect(cards.at(3)).right,
                lessThanOrEqualTo(right),
              );
            }
          }
        }
      });
    }

    testWidgets('$platform Home shelves page independently and keep focus', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final data = _Library();
      addTearDown(data.updates.close);
      final fallback = FocusNode();
      addTearDown(fallback.dispose);
      final device = tv ? 'android' : 'linux';
      const last = 32;
      String title(HomeShelf shelf, int i) => '${shelf.name} $i';
      for (final shelf in HomeShelf.values) {
        data.rows[shelf] = [
          for (var i = 0; i <= last; i++)
            _card(
              title(shelf, i),
              family: switch (shelf) {
                HomeShelf.channels => GroupFamily.live,
                HomeShelf.series || HomeShelf.newSeries => GroupFamily.series,
                _ => GroupFamily.movies,
              },
              progress: shelf == HomeShelf.unfinished
                  ? const Duration(minutes: 10)
                  : null,
            ),
        ];
      }
      final art = Completer<void>();
      final launches = <HomeCard>[];
      var back = Completer<void>();
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: GcPage(
            title: 'Home',
            body: GcSectionsList(
              children: [
                GcButton(
                  label: 'Home',
                  focusNode: fallback,
                  autofocus: true,
                  onPressed: () {},
                ),
                HomeShelves(
                  feed: ObserveHome(data, (_) => true),
                  poster: (_) => _MissingPoster(art.future),
                  fallback: fallback,
                  open: (_, card) async {
                    launches.add(card);
                    fallback.requestFocus();
                    await back.future;
                  },
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('View more'), findsNothing);
      expect(find.byType(GcResultRow), findsNWidgets(6));
      expect(find.byType(GcPosterCard).evaluate().length, lessThan(60));
      FocusNode node(HomeShelf shelf, int index) {
        final label = title(shelf, index);
        return shelf == HomeShelf.channels
            ? tester
                  .widget<GcChannelCard>(
                    find.widgetWithText(GcChannelCard, label),
                  )
                  .focusNode!
            : tester
                  .widget<GcPosterCard>(
                    find.widgetWithText(GcPosterCard, label),
                  )
                  .focusNode!;
      }

      Future<void> key(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key, platform: device);
        await tester.pumpAndSettle();
      }

      final select = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
      Future<void> open(HomeShelf shelf, int index) async {
        await key(select);
        expect(launches.last, data.rows[shelf]![index]);
        expect(fallback.hasFocus, isTrue);
        back.complete();
        await tester.pumpAndSettle();
        back = Completer<void>();
        expect(node(shelf, index).hasFocus, isTrue);
        expect(find.text(title(shelf, index)).hitTestable(), findsOneWidget);
      }

      const right = LogicalKeyboardKey.arrowRight;
      const left = LogicalKeyboardKey.arrowLeft;
      for (final shelf in HomeShelf.values) {
        node(shelf, 0).requestFocus();
        await tester.ensureVisible(find.text(title(shelf, 0)));
        await tester.pumpAndSettle();
        await key(left);
        expect(node(shelf, 0).hasFocus, isTrue);
        if (shelf == HomeShelf.newSeries || shelf == HomeShelf.channels) {
          await tester.sendKeyDownEvent(right, platform: device);
          for (var i = 1; i <= last; i++) {
            if (i > 1) await tester.sendKeyRepeatEvent(right, platform: device);
            await tester.pumpAndSettle();
            expect(node(shelf, i).hasFocus, isTrue, reason: title(shelf, i));
          }
          await tester.sendKeyUpEvent(right, platform: device);
        } else {
          final position = tester.getCenter(
            find.byType(GcResultRow).at(shelf.index),
          );
          for (var i = 0; i < 3; i++) {
            await tester.sendEventToBinding(
              PointerScrollEvent(
                position: position,
                scrollDelta: const Offset(100000, 0),
              ),
            );
            await tester.pumpAndSettle();
          }
          node(shelf, last).requestFocus();
          await tester.pumpAndSettle();
        }
        await key(right);
        expect(node(shelf, last).hasFocus, isTrue);
        if (!art.isCompleted) art.complete();
        final selected = find.text(title(shelf, last));
        final beforeOpen = tester.getTopLeft(selected).dx;
        await open(shelf, last);
        if (shelf == HomeShelf.channels) {
          expect(tester.getTopLeft(selected).dx, beforeOpen);
        }
        if (shelf == HomeShelf.channels || shelf == HomeShelf.movies) {
          await _capture(tester, platform, 'paged-${shelf.name}');
        }
        if (shelf == HomeShelf.movies) {
          // Removing a favourite from details should restore its nearest
          // surviving neighbour, even on a partially filled final page.
          await key(select);
          data.rows[shelf]!.removeLast();
          data.updates.add(null);
          await tester.pumpAndSettle();
          back.complete();
          await tester.pumpAndSettle();
          back = Completer<void>();
          expect(find.text(title(shelf, last)), findsNothing);
        } else {
          await key(left);
        }
        expect(node(shelf, last - 1).hasFocus, isTrue);
      }
      const series = HomeShelf.newSeries;
      await key(LogicalKeyboardKey.arrowUp);
      expect(node(HomeShelf.newMovies, last - 1).hasFocus, isTrue);
      await key(LogicalKeyboardKey.arrowDown);
      expect(node(series, last - 1).hasFocus, isTrue);
      data.updates.add(null);
      await tester.pumpAndSettle();
      expect(node(series, last - 1).hasFocus, isTrue);
      final point = tester.getCenter(find.byType(GcResultRow).last);
      await _capture(tester, platform, 'before-wheel');
      await tester.trackpadFlingFrom(point, const Offset(360, 0), 1400);
      await tester.pumpAndSettle();
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: point,
          scrollDelta: const Offset(-100000, 0),
        ),
      );
      await tester.pumpAndSettle();
      await _capture(tester, platform, 'after-wheel');
      expect(find.text(title(series, 0)).hitTestable(), findsOneWidget);
      await open(series, last - 1);
      data.rows[series] = [];
      data.updates.add(null);
      await tester.pumpAndSettle();
      expect(fallback.hasFocus, isTrue);
      expect(find.text(title(series, last - 1)), findsNothing);
    });

    testWidgets(
      '$platform stale presses, reordering, recovery and empty fallback',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final data = _Library();
        addTearDown(data.updates.close);
        final fallback = FocusNode();
        addTearDown(fallback.dispose);
        final launches = <HomeCard>[];
        final done = Completer<void>();
        var allowed = true;
        Object? routeError;
        final feed = ObserveHome(data, (_) => allowed);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Explore',
              body: GcSectionsList(
                children: [
                  GcButton(
                    label: 'Home',
                    focusNode: fallback,
                    autofocus: true,
                    onPressed: () {},
                  ),
                  HomeShelves(
                    feed: feed,
                    poster: (card) {
                      expect(card.item.family, isNot(GroupFamily.live));
                      return _MissingPoster();
                    },
                    fallback: fallback,
                    open: (_, card) async {
                      if (routeError case final error?) throw error;
                      launches.add(card);
                      await done.future;
                    },
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(fallback.hasFocus, isTrue);
        expect(find.byType(GcShelf), findsNothing);
        final episode = _card(
          'The estuary',
          family: GroupFamily.series,
          episode: 'Harbour lights',
          progress: const Duration(minutes: 12),
        );
        final movie = _card('Journey', progress: const Duration(seconds: 20));
        data.rows[HomeShelf.unfinished] = [movie, episode];
        data.rows[HomeShelf.channels] = [
          _card('Coast', family: GroupFamily.live),
        ];
        data.rows[HomeShelf.movies] = [_card('Voyage')];
        Future<void> changed() async {
          data.updates.add(null);
          await tester.pumpAndSettle();
        }

        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        await changed();
        expect(find.text('Harbour lights'), findsNothing);
        expect(find.textContaining('Resume from'), findsNothing);
        expect(find.widgetWithText(GcPosterCard, 'Voyage'), findsOneWidget);
        expect(find.widgetWithText(GcChannelCard, 'Coast'), findsOneWidget);
        expect(launches, isEmpty);
        GcPosterCard poster(String title) => tester.widget<GcPosterCard>(
          find.widgetWithText(GcPosterCard, title),
        );
        // Down from the centre of the full-width Home button reaches the
        // nearer of the two aligned posters. Verify travel in both directions.
        await press(LogicalKeyboardKey.arrowDown);
        expect(poster('The estuary').focusNode!.hasFocus, isTrue);
        await press(LogicalKeyboardKey.arrowLeft);
        expect(poster('Journey').focusNode!.hasFocus, isTrue);
        await press(LogicalKeyboardKey.arrowRight);
        expect(poster('The estuary').focusNode!.hasFocus, isTrue);
        await _capture(tester, platform, 'shelves');
        await press(tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter);
        expect(launches, [episode]);
        data.rows[HomeShelf.unfinished] = [episode, movie];
        await changed();
        done.complete();
        await tester.pumpAndSettle();
        expect(poster('The estuary').focusNode!.hasFocus, isTrue);
        expect(launches, [episode]);

        final stale = poster('The estuary').onPressed;
        data.rows[HomeShelf.unfinished] = [movie];
        stale();
        await tester.pumpAndSettle();
        expect(launches, [episode]);
        expect(find.text('The estuary'), findsNothing);
        expect(poster('Journey').focusNode!.hasFocus, isTrue);
        data.broken = true;
        await changed();
        expect(
          find.textContaining('Check local storage and try again. (HM305)'),
          findsOneWidget,
        );
        expect(find.text('Voyage'), findsNothing);
        await _capture(tester, platform, 'failure');
        data.broken = false;
        await tester.tap(find.text('Retry Home'));
        await tester.pumpAndSettle();
        expect(find.text('Voyage'), findsOneWidget);
        await tester.tap(find.text('Journey'));
        await tester.pumpAndSettle();
        expect(launches, [episode, movie]);
        for (final (error, code) in [
          (SearchFailure.closed, 'HM-S102'),
          (StateError('private payload'), 'HM-S100'),
        ]) {
          routeError = error;
          poster('Journey').onPressed();
          await tester.pumpAndSettle();
          expect(
            find.textContaining('Check local storage and try again. ($code)'),
            findsOneWidget,
          );
          expect(find.textContaining('private payload'), findsNothing);
          await tester.tap(find.text('Retry Home'));
          await tester.pumpAndSettle();
          expect(find.textContaining(code), findsNothing);
        }
        routeError = null;
        final relocked = poster('Journey').onPressed;
        allowed = false;
        relocked();
        await tester.pumpAndSettle();
        expect(launches, [episode, movie]);
        expect(find.byType(GcChannelCard), findsNothing);
        expect(find.byType(GcPosterCard), findsNothing);
        expect(fallback.hasFocus, isTrue);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
        expect(data.updates.hasListener, isFalse);
      },
    );
  }
}
