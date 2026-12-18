import 'dart:async';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show SizedBox, Texture, RawImage;
import 'package:flutter_test/flutter_test.dart';

typedef _Frame = ({int columns, int rows, Uint8List? rgba, int? textureId});

class _Feed implements GcVideoFeed {
  final controller = StreamController<_Frame?>.broadcast(sync: true);
  @override
  Stream<_Frame?> get frames => controller.stream;
}

void main() {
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
