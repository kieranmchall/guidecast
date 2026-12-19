import 'dart:async';
import 'dart:convert';

import 'package:design_system/design_system.dart';
import 'package:design_system/src/focus.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Feed implements GcGroupFeed, GcListingFeed {
  @override
  int get editingIndex => 0;
  @override
  int get selectedIndex => 0;
  int activations = 0;
  String prefix = "i";
  @override
  int get count => 500;
  @override
  get itemAt =>
      (int i) => (
        id: '$prefix$i',
        label: 'Item $i',
        detail: null,
        activate: () {
          activations++;
        },
      );
  @override
  get rows => (int start, int limit) {
    expect(limit, lessThanOrEqualTo(48));
    return [
      for (var i = start; i < start + limit && i < 100; i++)
        (id: 'g$i', label: 'Group $i', locked: false, hidden: false),
    ];
  };
}

class _Posters extends _Feed implements GcPosterFeed {
  int loads = 0;
  @override
  int count = 2;
  @override
  get poster => (int index, Future<void> released) async {
    if (index != 0) return null;
    loads++;
    return (
      explainFailure: null,
      localAddress: null,
      bytes: base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAABQAAAPoCAAAAAD7WoEuAAAAK0lEQVR4nO3BMQEAAADCoPVPbQsvoAAAAAAAAAAAAAAAAAAAAAAAAAAAeBhSCAABkK6C0gAAAABJRU5ErkJggg==',
      ),
    );
  };
}

final class _ShelfPoster implements GcPosterLoader {
  _ShelfPoster(this.load, {this.detail});
  @override
  final String? detail;
  @override
  final Future<GcPosterArtwork?> Function(Future<void>) load;
}

void main() {
  testWidgets(
    'poster details preserve activation, require consent and retire with artwork',
    (tester) async {
      final focus = FocusNode();
      addTearDown(focus.dispose);
      var opened = 0;
      var reveals = 0;
      final loader = _ShelfPoster(
        (_) async => (
          bytes: null,
          explainFailure: ([failure]) => 'Source blocked',
          localAddress: (
            reveal: () {
              reveals++;
              return 'https://static.example.org:9443/poster.jpg';
            },
            revoked: const Stream<void>.empty(),
          ),
        ),
      );
      Future<void> render(int generation) async {
        await tester.pumpWidget(
          GcApp(
            home: Scaffold(
              body: GcPosterCard(
                label: 'Film',
                artworkKey: ValueKey(generation),
                focusNode: focus,
                poster: loader,
                onPressed: () => opened++,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await render(1);
      focus.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(opened, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
      await tester.pumpAndSettle();
      expect(reveals, isZero);
      await tester.tap(find.text('Show URL'));
      await tester.pumpAndSettle();
      expect(reveals, isPositive);
      expect(
        tester.binding.rootElement!.toStringDeep(),
        isNot(contains('static.example.org')),
      );
      await render(2);
      expect(find.text('Poster details'), findsNothing);
      expect(
        find.bySemanticsLabel('Blocked poster URL shown on screen'),
        findsNothing,
      );
      expect(opened, 1);
    },
  );

  for (final tv in [false, true]) {
    testWidgets(
      'shelf poster matches a catalogue card and releases obsolete art tv=$tv',
      (tester) async {
        final feed = _Posters();
        final node = FocusNode();
        addTearDown(node.dispose);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: Scaffold(
              body: GcCollection(section: GcSymbol.movies, feed: feed),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final size = tester.getSize(find.byType(Image));
        final caption = tester.widget<Text>(find.text('Item 0'));
        final pending = Completer<GcPosterArtwork?>();
        var cancelled = false;
        var opened = false;
        Future<void> render(
          Key key,
          GcPosterLoader poster, {
          String label = 'Item 0',
          ({String? rating})? continueWatching,
        }) async {
          await tester.pumpWidget(
            GcApp(
              tv: tv,
              home: Scaffold(
                body: GcShelf(
                  title: 'Recent',
                  fallback: node,
                  children: [
                    GcPosterCard(
                      key: const ValueKey('focus'),
                      label: label,
                      focusNode: node,
                      artworkKey: key,
                      poster: poster,
                      continueWatching: continueWatching,
                      onPressed: () => opened = true,
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await render(
          const ValueKey('first'),
          _ShelfPoster((released) {
            released.then((_) => cancelled = true);
            return pending.future;
          }),
        );
        node.requestFocus();
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
        await render(
          const ValueKey('second'),
          _ShelfPoster((released) => feed.poster(0, released)),
        );
        expect(cancelled, isTrue);
        pending.complete(null);
        await tester.pumpAndSettle();
        expect(tester.getSize(find.byType(Image)), size);
        final recent = tester.widget<Text>(find.text('Item 0'));
        expect(recent.style, caption.style);
        expect(recent.maxLines, caption.maxLines);
        expect(node.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pumpAndSettle();
        expect(opened, isTrue);

        final card = find.byType(GcPosterCard);
        final fullHeight = tester.getSize(card).height;
        const longTitle =
            'An unusually long series title that wraps over several lines';
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        for (final scale in [1.0, 1.6]) {
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          for (final label in ['Item 0', longTitle]) {
            Future<void> compact(String? rating) => render(
              ValueKey((label, scale, rating)),
              _ShelfPoster(
                (released) => feed.poster(0, released),
                detail: '2026 · Rating 7.5',
              ),
              label: label,
              continueWatching: (rating: rating),
            );
            await compact('7.5');
            final rated = tester.getSize(card);
            final artwork = tester.getSize(find.byType(Image));
            final line = tester.getSize(find.text('Rating 7.5')).height;
            if (scale == 1) expect(rated.height, lessThan(fullHeight));
            expect(find.textContaining('2026'), findsNothing);
            final title = tester.widget<Text>(find.text(label));
            expect(title.style, caption.style);
            expect(title.maxLines, caption.maxLines);
            expect(
              tester.getRect(find.text(label)).bottom,
              lessThanOrEqualTo(tester.getRect(find.text('Rating 7.5')).top),
            );
            for (final missing in [null, '   ']) {
              await compact(missing);
              expect(find.textContaining('Rating'), findsNothing);
              expect(tester.getSize(find.byType(Image)), artwork);
              expect(
                tester.getSize(card).height,
                closeTo(rated.height - line, .01),
              );
              expect(node.hasPrimaryFocus, isTrue);
            }
          }
        }
      },
    );
  }

  testWidgets('Down leaves the old boundary when more posters arrive', (
    tester,
  ) async {
    final feed = _Posters();
    final collection = find.byType(GcCollection);
    await tester.pumpWidget(
      GcApp(
        home: Scaffold(
          body: GcCollection(
            section: GcSymbol.movies,
            feed: feed,
            footer: GcButton(label: 'Other action', onPressed: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final first = Focus.of(tester.element(find.text('Item 0')));
    first.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(first.hasPrimaryFocus, isTrue);

    feed.count = 20;
    tester.element(collection).markNeedsBuild();
    await tester.pumpAndSettle();
    expect(first.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(first.hasPrimaryFocus, isFalse);
    final columns =
        tester.widget<SliverGrid>(find.byType(SliverGrid)).gridDelegate
            as SliverGridDelegateWithFixedCrossAxisCount;
    expect(
      Focus.of(tester.element(find.text('Item ${columns.crossAxisCount}')))
          .hasPrimaryFocus,
      isTrue,
    );
  });

  for (final tv in [false, true]) {
    testWidgets('arrows and repeats move directly between posters tv=$tv', (
      tester,
    ) async {
      final feed = _Posters()..count = 3;
      final device = tv ? 'android' : 'macos';
      final back = FocusNode();
      addTearDown(back.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: Scaffold(
            body: GcGroupsPane(
              title: 'Movies',
              selected: null,
              groups: feed,
              back: back,
              select: (_) {},
              child: GcCollection(
                section: GcSymbol.movies,
                feed: feed,
                isFavourite: (id) => id == 'i1',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      back.requestFocus();
      await tester.pumpAndSettle();
      void focused(int index) {
        final card = Focus.of(tester.element(find.text('Item $index')));
        expect(card.hasPrimaryFocus, isTrue, reason: 'Expected Item $index');
      }

      Future<void> hold(LogicalKeyboardKey key, int next, int repeated) async {
        await tester.sendKeyDownEvent(key, platform: device);
        await tester.pumpAndSettle();
        focused(next);
        await tester.sendKeyRepeatEvent(key, platform: device);
        await tester.pumpAndSettle();
        focused(repeated);
        await tester.sendKeyUpEvent(key, platform: device);
      }

      await tester.sendKeyEvent(
        LogicalKeyboardKey.arrowRight,
        platform: device,
      );
      await tester.pumpAndSettle();
      focused(0);
      await hold(LogicalKeyboardKey.arrowRight, 1, 2);
      await hold(LogicalKeyboardKey.arrowLeft, 1, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab, platform: device);
      await tester.pumpAndSettle();
      focused(1);
      expect(feed.activations, 0);
      await tester.sendKeyEvent(
        tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        platform: device,
      );
      await tester.pumpAndSettle();
      expect(feed.activations, 1);
    });
  }

  testWidgets(
    'the group editor keeps the ring after replacing a focused action',
    (tester) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      Future<void> show(String action) async {
        await tester.pumpWidget(
          GcApp(
            tv: true,
            home: Scaffold(
              body: GcGroupsPane.editor(
                title: 'Groups',
                selected: 'g0',
                groups: _Feed(),
                select: (_) {},
                menuFocus: node,
                menu: GcForm(
                  key: ValueKey(action),
                  children: [
                    GcButton(label: action, focusNode: node, onPressed: () {}),
                    GcButton(label: 'Done', onPressed: () {}),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      bool outlined() {
        final ring = find
            .descendant(
              of: find.byType(FocusRing).first,
              matching: find.byType(AnimatedContainer),
            )
            .first;
        final decoration =
            tester.widget<AnimatedContainer>(ring).foregroundDecoration!
                as BoxDecoration;
        return decoration.border != null;
      }

      await show('Hide');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(outlined(), isTrue);
      await show('Restore');
      expect(node.hasPrimaryFocus, isTrue);
      expect(outlined(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(node.hasFocus, isFalse);
      expect(outlined(), isFalse);
    },
  );

  testWidgets(
    'poster status shares the title action and omits unknown states',
    (tester) async {
      final feed = _Posters()..count = 3;
      await tester.pumpWidget(
        GcApp(
          tv: true,
          home: Scaffold(
            body: GcCollection(
              section: GcSymbol.series,
              feed: feed,
              isFavourite: (id) => switch (id) {
                'i0' => false,
                'i1' => true,
                _ => null,
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(IconButton), findsNothing);
      expect(find.byType(Tooltip), findsNothing);
      expect(find.byIcon(Icons.star_border), findsOneWidget);
      expect(find.byIcon(Icons.star), findsOneWidget);
      for (final (index, icon, status) in [
        (0, Icons.star_border, 'Not in favourites'),
        (1, Icons.star, 'In favourites'),
      ]) {
        final title = find.text('Item $index');
        final star = find.byIcon(icon);
        final node = tester.getSemantics(title);
        expect(node.label, 'Item $index\n$status');
        expect(tester.getSemantics(star).id, node.id);
        await tester.tapAt(tester.getCenter(star));
        await tester.pumpAndSettle();
        expect(Focus.of(tester.element(title)).hasPrimaryFocus, isTrue);
        expect(feed.activations, index + 1);
      }
      expect(tester.getSemantics(find.text('Item 2')).label, 'Item 2');
    },
  );
  testWidgets(
    'decode a poster once across hover and keep the missing image fallback',
    (tester) async {
      final feed = _Posters();
      await tester.pumpWidget(
        GcApp(
          home: Scaffold(
            body: GcCollection(section: GcSymbol.movies, feed: feed),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      await tester.runAsync(() async {
        final image = tester.widget<Image>(find.byType(Image));
        await precacheImage(image.image, tester.element(find.byType(Image)));
      });
      await tester.pumpAndSettle();
      final decoded = tester.widget<RawImage>(find.byType(RawImage)).image!;
      expect(decoded.height, lessThanOrEqualTo(480));
      expect(decoded.width, lessThanOrEqualTo(10));
      expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer();
      for (final item in ['Item 0', 'Item 1', 'Item 0']) {
        await mouse.moveTo(tester.getCenter(find.text(item)));
        await tester.pumpAndSettle();
      }
      await mouse.removePointer();
      expect(feed.loads, 1);
      expect(feed.activations, 0);
      final cache = tester.binding.imageCache;
      expect(cache.currentSize, greaterThan(0));
      expect(cache.liveImageCount, greaterThan(0));
      final held = OneFrameImageStreamCompleter(Completer<ImageInfo>().future);
      cache.putIfAbsent(Object(), () => held);
      expect(cache.pendingImageCount, greaterThan(0));
      GcArtwork.evictAll();
      expect(cache.currentSize, 0);
      expect(cache.pendingImageCount, 0);
      expect(cache.liveImageCount, 0);
    },
  );

  for (final tv in [false, true]) {
    testWidgets('wheel, trackpad, hover and remote move independently tv=$tv', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      final feed = _Feed();
      final back = FocusNode();
      addTearDown(back.dispose);
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: GcBrowseShell(
            section: GcSymbol.movies,
            memory: GcBrowseMemory(),
            items: const [],
            child: GcGroupsPane(
              title: 'Movies',
              selected: null,
              back: back,
              groups: feed,
              select: (_) {},
              child: GcCollection(section: GcSymbol.movies, feed: feed),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final first = tester.getTopLeft(find.text('Item 0'));
      final point = tester.getCenter(find.text('Group 2'));
      await tester.sendEventToBinding(
        PointerScrollEvent(position: point, scrollDelta: const Offset(0, 130)),
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('Item 0')), first);
      final group = tester.getTopLeft(find.text('Group 4'));
      expect(group.dy, lessThan(point.dy + 50));
      final pad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
      final item = tester.getCenter(find.text('Item 2'));
      final before = tester.getTopLeft(find.text('Item 5')).dy;
      await pad.panZoomStart(item);
      await pad.panZoomUpdate(item, pan: const Offset(0, -40));
      await pad.panZoomUpdate(item, pan: const Offset(0, -160));
      await pad.panZoomEnd();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('Group 4')), group);
      expect(tester.getTopLeft(find.text('Item 5')).dy, lessThan(before));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: item);
      await mouse.moveTo(item);
      await tester.pumpAndSettle();
      expect(feed.activations, 0);
      await mouse.removePointer();
      final pending = await tester.startGesture(
        tester.getCenter(find.text('Item 5')),
      );
      feed.prefix = 'changed';
      tester.element(find.byType(GcCollection)).markNeedsBuild();
      await tester.pump();
      await pending.up();
      await tester.pumpAndSettle();
      expect(feed.activations, 0);
      await tester.tap(find.text('Item 5'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 23; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
      }
      expect(find.text('Item 28').hitTestable(), findsOneWidget);
      expect(feed.activations, 1);
      await tester.sendKeyEvent(
        tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
      );
      await tester.pumpAndSettle();
      expect(feed.activations, 2);
    });
  }
}
