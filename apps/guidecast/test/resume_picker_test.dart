import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_domain/home.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';

import 'home_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHomeFonts);

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets('$platform Continue Watching restores both selected tracks', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final db = MemoryDatabase();
      for (final kind in LibraryKind.values) {
        final section = db.beginSection(kind);
        if (kind == LibraryKind.movies)
          section.stage([ListingRow('1', 'Film', format: 'mp4')]);
        section.commit(success: homeDate);
      }
      final movie = ProgressKey.movie('1');
      const offset = Duration(seconds: 46);
      db.progress.begin(movie).save(WatchProgress.resume(offset, homeDate));
      final network = FakeNetworkTransport(
        (_, _) => throw NetworkFailure.offline,
      );
      final player = await mountHome(tester, tv, db, network);
      final card = find.descendant(
        of: find.byKey(const ValueKey(HomeShelf.unfinished)),
        matching: find.widgetWithText(GcPosterCard, 'Film'),
      );
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      Future<void> resume() async {
        await tap(card);
        await tap(find.widgetWithText(GcButton, 'Resume from 00:46'));
        expect(player.seeks.last, offset);
      }

      Future<void> picker() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tap(find.byKey(const ValueKey('track-selector')));
      }

      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      await resume();
      await picker();
      await tap(find.text('Audio 2'));
      await picker();
      await tap(find.text('Subtitle 1'));
      await back();
      if (player.commands.last != 'stop') await back();
      expect(
        tester.widget<GcPosterCard>(card).focusNode!.hasPrimaryFocus,
        isTrue,
      );
      await resume();
      await picker();
      for (final label in [
        'Audio 1',
        'Audio 2',
        'Subtitles off',
        'Subtitle 1',
      ]) {
        final button = tester.widget<GcButton>(
          find.widgetWithText(GcButton, label),
        );
        expect(button.selected, label == 'Audio 2' || label == 'Subtitle 1');
      }
      final folder = Platform.environment['GUIDECAST_EVIDENCE'];
      if (folder != null) {
        final pending = captureImage(tester.element(find.byType(GcApp)));
        await tester.runAsync(() async {
          final image = await pending;
          final data = await image.toByteData();
          image.dispose();
          await File('$folder/$platform-resume-picker.rgba.gz')
              .writeAsBytes(gzip.encode(data!.buffer.asUint8List()));
        });
      }
      expect(player.commands, ['open', 'stop', 'open']);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Done')));
      await tester.pumpAndSettle();
    });
  }
}
