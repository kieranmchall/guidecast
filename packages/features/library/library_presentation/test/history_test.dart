import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_application/library_application.dart';
import 'package:library_domain/library_domain.dart';
import 'package:library_presentation/library_presentation.dart';

final class _History implements HistoryRepository {
  bool watched = false, failRead = true, failMark = true;
  final writes = <bool>[];

  @override
  ViewingCheckpoint read(ViewingId id) {
    if (failRead)
      throw const HistoryFailure(HistoryOperation.read, HistoryCause.busy);
    return (
      state: (position: null, watched: watched),
      tracks: (audio: null, subtitle: null),
    );
  }

  @override
  void mark(ViewingId id, DateTime? at) {
    final next = at != null;
    writes.add(next);
    if (failMark) {
      throw HistoryFailure(
        next ? HistoryOperation.markWatched : HistoryOperation.markUnwatched,
        HistoryCause.storage,
      );
    }
    watched = next;
  }

  @override
  HistoryWriter begin(ViewingId id, {required bool restart}) =>
      fail('Unexpected playback');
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

  for (final tv in [false, true]) {
    testWidgets('progress retry repeats only the failed operation, tv=$tv', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final store = _History();
      var allowed = true;
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: GcPage(
            title: 'Library',
            body: ViewingActions(
              history: ManageHistory(store, () => DateTime.utc(2026)),
              id: (
                listing: 'private-fixture',
                episode: tv ? 'fixture-episode' : null,
              ),
              focus: null,
              allowed: () => allowed,
              play: (_) => fail('Unexpected playback'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> retry(String code) async {
        expect(find.textContaining('($code)'), findsOneWidget);
        expect(find.textContaining('fixture'), findsNothing);
        expect(find.text('Retry progress').hitTestable(), findsOneWidget);
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pumpAndSettle();
      }

      store.failRead = false;
      await retry('W102');
      expect(store.writes, isEmpty);
      await tester.tap(find.text('Mark watched'));
      await tester.pumpAndSettle();
      final directory = Platform.environment['GUIDECAST_EVIDENCE'];
      if (directory != null) {
        final platform = tv ? 'tv' : 'desktop';
        final shot = captureImage(tester.element(find.byType(GcApp)));
        await tester.runAsync(() async {
          final image = await shot;
          final bytes = await image.toByteData();
          image.dispose();
          await File('$directory/$platform-history.rgba')
              .writeAsBytes(bytes!.buffer.asUint8List());
        });
      }
      allowed = false;
      await retry('W205');
      expect(store.writes, [true]);
      allowed = true;
      store.failMark = false;
      store.failRead = true;
      await retry('W205');
      expect(store.writes, [true, true]);
      store.failRead = false;
      await retry('W102');
      expect(store.writes, [true, true]);
      store.failMark = true;
      await tester.tap(find.text('Mark unwatched'));
      await tester.pumpAndSettle();
      store.failMark = false;
      await retry('W305');
      expect(store.writes, [true, true, false, false]);
      expect(find.text('Mark watched'), findsOneWidget);
      expect(find.text('Retry progress'), findsNothing);
    });
  }
}
