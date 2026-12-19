import 'dart:async';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show Size, Rect, SizedBox, Texture, RawImage;
import 'package:flutter_test/flutter_test.dart';

typedef _Frame = ({int columns, int rows, Uint8List? rgba, int? textureId});

class _Feed implements GcVideoFeed {
  final controller = StreamController<_Frame?>.broadcast(sync: true);
  @override
  Stream<_Frame?> get frames => controller.stream;
}

class _Composer extends _Feed implements GcVideoComposer {
  double? bottom;
  @override
  void compose(GcPictureShape shape) {}
  @override
  void Function(double?) get positionCaptions =>
      (value) => bottom = value;
}

void main() {
  testWidgets('safe inset lifts captions only within the fitted picture', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    final feed = _Composer();
    addTearDown(feed.controller.close);
    await tester.pumpWidget(
      GcApp(
        home: GcVideoSlot(
          surface: (_) => GcVideoPicture(feed: feed),
          label: 'Show controls',
          fullScreen: true,
          onPressed: () {},
        ),
      ),
    );
    feed.controller.add((textureId: 23, columns: 1280, rows: 720, rgba: null));
    await tester.pump();
    expect(feed.bottom, isNull);
    // Forty pixels of letterbox fit below the picture.
    tester.view.padding = const FakeViewPadding(bottom: 40);
    await tester.pumpAndSettle();
    expect(feed.bottom, isNull);
    tester.view.padding = const FakeViewPadding(bottom: 112);
    await tester.pumpAndSettle();
    expect(feed.bottom, closeTo(0.9, 0.001));
    // Resize while paused. No new texture arrives to trigger placement.
    tester.view.physicalSize = const Size(1280, 720);
    await tester.pumpAndSettle();
    expect(feed.bottom, closeTo(608 / 720, 0.001));
    tester.view.resetPadding();
    await tester.pumpAndSettle();
    expect(feed.bottom, isNull);
  });
  testWidgets(
    'resizing and returning preserves one centred texture without another frame',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final feed = _Feed();
      addTearDown(feed.controller.close);
      var firstImages = 0;
      await tester.pumpWidget(
        GcApp(
          home: GcVideoPicture(
            feed: feed,
            waiting: 'Waiting',
            onFirstImage: () => firstImages++,
          ),
        ),
      );
      expect(find.text('Waiting'), findsOneWidget);
      feed.controller.add((
        textureId: 23,
        columns: 3840,
        rows: 2160,
        rgba: null,
      ));
      for (final wide in [false, true, false]) {
        tester.view.physicalSize = wide
            ? const Size(1280, 720)
            : const Size(800, 600);
        await tester.pumpAndSettle();
        expect(firstImages, 1);
        expect(find.text('Waiting'), findsNothing);
        final texture = find.byType(Texture);
        expect(tester.widget<Texture>(texture).textureId, 23);
        expect(
          tester.getRect(texture),
          wide
              ? const Rect.fromLTWH(0, 0, 1280, 720)
              : const Rect.fromLTWH(0, 75, 800, 450),
        );
      }
    },
  );
  testWidgets(
    'texture keeps its source aspect, replaces pending pixels and clears on stop',
    (tester) async {
      final feed = _Feed();
      addTearDown(feed.controller.close);
      await tester.pumpWidget(GcApp(home: GcVideoPicture(feed: feed)));
      feed.controller.add((
        textureId: null,
        columns: 1,
        rows: 1,
        rgba: Uint8List(4),
      ));
      feed.controller.add((
        textureId: 23,
        columns: 3840,
        rows: 2160,
        rgba: null,
      ));
      await tester.pump();
      final texture = find.byType(Texture);
      expect(tester.widget<Texture>(texture).textureId, 23);
      expect(tester.getSize(texture).aspectRatio, closeTo(16 / 9, 0.001));
      expect(find.byType(RawImage), findsNothing);
      feed.controller.add((textureId: 42, columns: 640, rows: 480, rgba: null));
      await tester.pump();
      expect(tester.widget<Texture>(texture).textureId, 42);
      expect(tester.getSize(texture).aspectRatio, closeTo(4 / 3, 0.001));
      feed.controller.add(null);
      await tester.pump();
      expect(texture, findsNothing);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNull);
      await tester.pumpWidget(const SizedBox());
      expect(feed.controller.hasListener, isFalse);
    },
  );
}
