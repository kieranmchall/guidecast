import 'dart:async';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:playback_presentation/playback_presentation.dart';

typedef _Frame = ({Uint8List? rgba, int? textureId, int columns, int rows});

class _Card implements GcVideoFeed {
  static const columns = 960;
  static const rows = 540;
  // Synthetic source media, one opaque RGBA sample per vertical bar.
  static const bars = [
    [0, 0, 0, 255],
    [128, 128, 128, 255],
    [255, 255, 255, 255],
    [255, 0, 0, 255],
    [0, 255, 0, 255],
    [0, 0, 255, 255],
  ];
  final pixels = Uint8List(columns * rows * 4);
  final stream = StreamController<_Frame?>.broadcast();
  int starts = 0;
  _Card() {
    final line = [
      for (final bar in bars)
        for (var x = 0; x < columns ~/ bars.length; x++) ...bar,
    ];
    for (var y = 0; y < rows; y++) {
      pixels.setRange(y * line.length, (y + 1) * line.length, line);
    }
    stream.onListen = () {
      starts++;
      stream.add((textureId: null, rgba: pixels, columns: columns, rows: rows));
    };
  }
  @override
  Stream<_Frame?> get frames => stream.stream;
}

void main() {
  for (final tv in [false, true]) {
    testWidgets(
      'Back and auto-hide restore the same untinted picture (tv=$tv)',
      (tester) async {
        final card = _Card();
        addTearDown(card.stream.close);
        tester.view.devicePixelRatio = 1;
        // Centre the unscaled source between two black letterbox bars.
        const margin = 90;
        const height = _Card.rows + 2 * margin;
        tester.view.physicalSize = Size(
          _Card.columns.toDouble(),
          height.toDouble(),
        );
        addTearDown(tester.view.reset);
        var exits = 0;
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: PlaybackOverlay(
              surface: (_) => GcVideoPicture(feed: card),
              exit: () => exits++,
              controls: (primary) => [
                GcButton(label: 'Pause', focusNode: primary, onPressed: () {}),
              ],
            ),
          ),
        );
        final player = tester.element(find.byType(GcVideoPicture));
        final source = card.pixels.buffer.asUint32List();
        final black = source.first; // The first colour bar is opaque black.
        final controls = find.byType(GcTransportBar);
        Future<Uint32List> capture() async {
          await tester.pumpAndSettle();
          final shot = captureImage(tester.element(find.byType(GcApp)));
          return (await tester.runAsync(() async {
            final image = await shot;
            try {
              return (await image.toByteData())!.buffer.asUint32List();
            } finally {
              image.dispose();
            }
          }))!;
        }

        // Wait for the first real frame decode, without advancing the
        // overlay clock or supplying any further frames.
        for (var i = 0; i < 20; i++) {
          final frame = await capture();
          final white = _Card.columns * 20 + 400;
          if (frame[white + margin * _Card.columns] == source[white]) break;
        }
        Future<void> verify({bool visible = false}) async {
          final frame = await capture();
          expect(exits, 0);
          expect(card.starts, 1);
          expect(card.stream.hasListener, isTrue);
          expect(tester.element(find.byType(GcVideoPicture)), same(player));
          expect(controls, visible ? findsOneWidget : findsNothing);
          final bar = visible ? tester.getRect(controls) : null;
          var changed = 0;
          for (var y = 0; y < height; y++) {
            for (var x = 0; x < _Card.columns; x++) {
              if (bar != null &&
                  y >= bar.top.floor() &&
                  y < bar.bottom.ceil() &&
                  x >= bar.left.floor() &&
                  x < bar.right.ceil())
                continue;
              final i = y * _Card.columns + x;
              final expected = y < margin || y >= margin + _Card.rows
                  ? black
                  : source[i - margin * _Card.columns];
              if (frame[i] != expected) changed++;
            }
          }
          expect(
            changed,
            0,
            reason: 'Only the transport strip may cover the picture or bars',
          );
        }

        await verify();
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await verify(visible: true);
        if (tv) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        }
        await verify();
        await tester.tap(find.byType(GcVideoSlot));
        await verify(visible: true);
        await tester.pump(GcVideoSlot.inactivity);
        await verify();
      },
    );
  }
}
