import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusNode, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_application/home.dart';
import 'package:library_domain/home.dart';
import 'package:library_domain/library_domain.dart';
import 'package:library_domain/search.dart';
import 'package:library_presentation/home.dart';

final class _MissingPoster implements GcPosterLoader {
  @override
  String? get detail => null;
  @override
  get load =>
      (Future<void> released) async => null;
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

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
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

        Future<void> capture(String stage) async {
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

        await changed();
        expect(find.text('Harbour lights'), findsNothing);
        expect(find.textContaining('Resume from'), findsNothing);
        expect(find.widgetWithText(GcPosterCard, 'Voyage'), findsOneWidget);
        expect(find.widgetWithText(GcTile, 'Coast'), findsOneWidget);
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
        await capture('shelves');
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
        await capture('failure');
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
        expect(find.byType(GcTile), findsNothing);
        expect(find.byType(GcPosterCard), findsNothing);
        expect(fallback.hasFocus, isTrue);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
        expect(data.updates.hasListener, isFalse);
      },
    );
  }
}
