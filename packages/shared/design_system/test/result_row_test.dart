import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final class _Programmes implements GcResultFeed {
  final ranges = <(int, int)>[];
  @override
  int get count => 1000;
  @override
  void Function(int, int) get reveal =>
      (first, last) => ranges.add((first, last));
  @override
  Widget? Function(int) get card =>
      (i) => GcTile(
        key: ValueKey(i),
        inRow: true,
        label: 'Programme $i with a very long title that wraps over many lines',
        detail: 'Station with a long channel name · 18 Dec 2026 18:30',
        symbol: GcSymbol.live,
        onPressed: () {},
      );
}

void main() {
  for (final tv in [false, true]) {
    testWidgets('a complete shelf scrolls only on overflow, TV=$tv', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 880);
      addTearDown(tester.view.reset);
      final memory = GcResultMemory();
      final feed = _Programmes();
      final fallback = FocusNode();
      addTearDown(fallback.dispose);
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: GcPage(
            title: 'Home',
            body: GcShelf.paged(
              key: const ValueKey('channels'),
              title: 'Favourite channels',
              fallback: fallback,
              memory: memory,
              posters: false,
              complete: true,
              count: 2,
              card: feed.card,
              reveal: feed.reveal,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(GcShelf), findsOneWidget);
      expect(feed.ranges, isEmpty);
      tester.view.physicalSize = const Size(420, 880);
      await tester.pumpAndSettle();
      expect(find.byType(GcResultRow), findsOneWidget);
      expect(feed.ranges.last.$1, 0);
      expect(feed.ranges.last.$2, lessThan(2));
      tester.view.physicalSize = const Size(1440, 880);
      await tester.pumpAndSettle();
      expect(find.byType(GcShelf), findsOneWidget);
      expect(find.byType(GcTile), findsNWidgets(2));
    });
    testWidgets(
      'long programme row reports absolute ranges after scrolling and resize, TV=$tv',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1080, 880);
        addTearDown(tester.view.reset);
        final memory = GcResultMemory();
        final feed = _Programmes();
        Future<void> mount() async {
          await tester.pumpWidget(
            GcApp(
              tv: tv,
              home: GcPage(
                title: 'Search',
                body: GcResultRow(
                  title: 'Programmes',
                  feed: feed,
                  memory: memory,
                  programmes: true,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await mount();
        expect(feed.ranges.single.$1, 0);
        expect(feed.ranges.single.$2, lessThan(5));
        expect(find.byType(GcTile).evaluate().length, lessThan(8));
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(find.byType(GcResultRow)),
            scrollDelta: const Offset(1600, 0),
          ),
        );
        await tester.pumpAndSettle();
        final anchor = feed.ranges.last.$1;
        expect(anchor, greaterThan(0));
        await tester.pumpWidget(const SizedBox.shrink());
        await mount();
        expect(feed.ranges.last.$1, anchor);
        tester.view.physicalSize = const Size(760, 900);
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(feed.ranges.last.$1, greaterThan(0));
        expect(find.byType(GcTile).evaluate().length, lessThan(8));
      },
    );
  }
}
