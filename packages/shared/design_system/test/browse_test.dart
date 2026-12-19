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
    testWidgets(
      'arrows reach each poster star and Select never opens details tv=$tv',
      (tester) async {
        final feed = _Posters();
        final changed = <String>[];
        final back = FocusNode();
        final manage = FocusNode();
        addTearDown(back.dispose);
        addTearDown(manage.dispose);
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
                manage: () {},
                manageFocus: manage,
                child: GcCollection(
                  section: GcSymbol.movies,
                  feed: feed,
                  favourite: (id, label) => GcFavourite(
                    title: label,
                    compact: true,
                    saved: id == 'i1',
                    failed: false,
                    onPressed: () => changed.add(id),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        back.requestFocus();
        await tester.pumpAndSettle();
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        String? focusedStar() => FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<GcFavourite>()
            ?.title;
        bool focusedCard(String title) {
          final context = FocusManager.instance.primaryFocus?.context;
          return context != null &&
              find
                  .descendant(
                    of: find.byWidget(context.widget),
                    matching: find.text(title),
                  )
                  .evaluate()
                  .isNotEmpty;
        }

        await press(LogicalKeyboardKey.arrowRight);
        expect(focusedCard('Item 0'), isTrue);
        await press(LogicalKeyboardKey.arrowRight);
        expect(focusedStar(), 'Item 0');
        await press(LogicalKeyboardKey.select);
        expect(changed, ['i0']);
        await press(LogicalKeyboardKey.arrowRight);
        expect(focusedCard('Item 1'), isTrue);
        await press(LogicalKeyboardKey.arrowRight);
        expect(focusedStar(), 'Item 1');
        await press(LogicalKeyboardKey.select);
        expect(changed, ['i0', 'i1']);
        await press(LogicalKeyboardKey.arrowLeft);
        expect(focusedCard('Item 1'), isTrue);
        await press(LogicalKeyboardKey.arrowLeft);
        expect(focusedCard('Item 0'), isTrue);
        expect(feed.activations, 0);
      },
    );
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
    'poster stars accept pointer and keyboard without opening the title',
    (tester) async {
      final feed = _Posters();
      final changed = <String>[];
      await tester.pumpWidget(
        GcApp(
          tv: true,
          home: Scaffold(
            body: GcCollection(
              section: GcSymbol.movies,
              feed: feed,
              favourite: (id, label) => GcFavourite(
                title: label,
                compact: true,
                saved: id == 'i1',
                failed: false,
                onPressed: () => changed.add(id),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Remove from favourites · Item 1'), findsOneWidget);
      await tester.tap(find.byTooltip('Add to favourites · Item 0'));
      await tester.pumpAndSettle();
      expect(changed, ['i0']);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      for (var i = 0; i < 4; i++) {
        final context = FocusManager.instance.primaryFocus?.context;
        if (context != null &&
            context.findAncestorWidgetOfExactType<GcFavourite>() != null)
          break;
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(changed, hasLength(2));
      expect(feed.activations, 0);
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
      final back = FocusNode(), manage = FocusNode();
      addTearDown(back.dispose);
      addTearDown(manage.dispose);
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
              manage: () {},
              manageFocus: manage,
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
