import 'dart:async';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show SizedBox, Texture, RawImage;
import 'package:flutter_test/flutter_test.dart';

typedef _Frame = ({int columns, int rows, Uint8List? rgba, int? textureId});

class _Feed implements GcSoftwareVideoFeed {
  final controller = StreamController<_Frame?>.broadcast(sync: true);
  final released = <Uint8List>[];
  final errors = <Uint8List>[];

  @override
  Stream<_Frame?> get frames => controller.stream;

  @override
  bool Function(Uint8List) get valid =>
      (pixels) => !invalid.contains(pixels);
  final invalid = <Uint8List>{};
  @override
  void Function(Uint8List, GcVideoConversion) get complete => (pixels, result) {
    released.add(pixels);
    if (result == GcVideoConversion.failed) errors.add(pixels);
  };

  Uint8List send(int width, {bool malformed = false}) {
    final pixels = Uint8List(malformed ? 0 : width * 4);
    controller.add((columns: width, rows: 1, rgba: pixels, textureId: null));
    return pixels;
  }
}

Future<void> _wait(WidgetTester tester, _Feed feed, int count) async {
  for (
    var attempt = 0;
    attempt < 60 && feed.released.length < count;
    attempt++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
    await tester.pump();
  }
  expect(feed.released, hasLength(count));
  await tester.pump();
}

void main() {
  late _Feed feed;
  setUp(() {
    feed = _Feed();
    addTearDown(feed.controller.close);
  });

  testWidgets(
    'only the latest redraw follows a pending picture and first image fires once',
    (tester) async {
      var first = 0;
      await tester.pumpWidget(
        GcApp(
          home: GcVideoPicture(feed: feed, onFirstImage: () => first++),
        ),
      );
      final current = feed.send(1);
      final obsolete = feed.send(2);
      final paused = feed.send(3);
      expect(feed.released, [same(obsolete)]);
      await _wait(tester, feed, 3);
      expect(feed.released, [same(obsolete), same(current), same(paused)]);
      expect(feed.errors, isEmpty);
      expect(first, 1);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image?.width, 3);
    },
  );

  testWidgets(
    'seek discards pending and queued pictures but keeps the last painted frame',
    (tester) async {
      await tester.pumpWidget(GcApp(home: GcVideoPicture(feed: feed)));
      feed.send(1);
      await _wait(tester, feed, 1);
      final pending = feed.send(2);
      final queued = feed.send(3);
      feed.invalid.addAll([pending, queued]);
      await _wait(tester, feed, 3);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image?.width, 1);
      feed.send(4);
      await _wait(tester, feed, 4);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image?.width, 4);
      expect(feed.errors, isEmpty);
    },
  );

  testWidgets(
    'failed conversion clears the old picture, reports once and permits recovery',
    (tester) async {
      await tester.pumpWidget(GcApp(home: GcVideoPicture(feed: feed)));
      feed.send(1);
      await _wait(tester, feed, 1);
      final invalid = feed.send(2, malformed: true);
      await _wait(tester, feed, 2);
      expect(feed.errors, [same(invalid)]);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNull);
      feed.send(3);
      await _wait(tester, feed, 3);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image?.width, 3);
      expect(feed.errors, hasLength(1));
    },
  );

  testWidgets(
    'stop, texture switch, replacement and disposal abandon only their own pictures',
    (tester) async {
      await tester.pumpWidget(GcApp(home: GcVideoPicture(feed: feed)));
      final current = feed.send(1, malformed: true);
      final queued = feed.send(2);
      feed.controller.add(null);
      expect(feed.released, [same(current), same(queued)]);
      final replaced = feed.send(3);
      feed.controller.add((textureId: 23, columns: 3, rows: 1, rgba: null));
      await tester.pump();
      expect(feed.errors, isEmpty);
      expect(feed.released, [same(current), same(queued), same(replaced)]);
      expect(find.byType(Texture), findsOneWidget);
      final other = _Feed();
      addTearDown(other.controller.close);
      final old = feed.send(4);
      await tester.pumpWidget(GcApp(home: GcVideoPicture(feed: other)));
      expect(feed.controller.hasListener, isFalse);
      expect(feed.released.last, same(old));
      feed.send(5);
      final latest = other.send(6);
      await _wait(tester, other, 1);
      expect(other.released, [same(latest)]);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image?.width, 6);
      final abandoned = other.send(7);
      await tester.pumpWidget(const SizedBox());
      expect(other.controller.hasListener, isFalse);
      expect(other.released, [same(latest), same(abandoned)]);
      expect(feed.released, hasLength(4));
      expect(other.errors, isEmpty);
    },
  );
}
