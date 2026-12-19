import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_domain/home.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';

import 'home_fixture.dart';

const _title = 'Coastal paths';
const _add = 'Add to favourites';
const _remove = 'Remove from favourites';

Finder _card(HomeShelf shelf) => find.descendant(
  of: find.byKey(ValueKey(shelf)),
  matching: find.widgetWithText(GcPosterCard, _title),
);

void _focused(String label) {
  final focus = FocusManager.instance.primaryFocus!.context!;
  expect(
    find
        .descendant(of: find.byWidget(focus.widget), matching: find.text(label))
        .hitTestable(),
    findsOneWidget,
    reason: 'Expected visible focus on $label',
  );
}

Future<void> _capture(WidgetTester tester, String name) async {
  final folder = Platform.environment['GUIDECAST_EVIDENCE'];
  if (folder == null) return;
  final pending = captureImage(tester.element(find.byType(GcApp)));
  await tester.runAsync(() async {
    final image = await pending;
    final data = await image.toByteData();
    image.dispose();
    await File('$folder/$name.rgba').writeAsBytes(data!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHomeFonts);
  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    final device = tv ? 'android' : 'macos';
    final select = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
    const down = LogicalKeyboardKey.arrowDown;
    const up = LogicalKeyboardKey.arrowUp;

    for (final count in [1, 12]) {
      testWidgets(
        '$platform reaches and toggles favourites below $count seasons',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = tv
              ? const Size(1280, 720)
              : const Size(1024, 768);
          addTearDown(tester.view.reset);
          final db = MemoryDatabase();
          db.beginSection(LibraryKind.live).commit(success: homeDate);
          db.beginSection(LibraryKind.movies).commit(success: homeDate);
          db.beginSection(LibraryKind.series)
            ..stage([ListingRow('1', _title)])
            ..commit(success: homeDate);
          db.cacheEpisodes('1', _title, [
            for (var i = 1; i <= count; i++)
              EpisodeRow('$i', 'Walk $i', season: i, number: 1, format: 'mp4'),
          ]);
          final network = FakeNetworkTransport(
            (_, _) => throw NetworkFailure.offline,
          );
          final player = await mountHome(tester, tv, db, network);
          final changes = <DatabaseChange>[];
          final events = db.changes
              .where((e) => e == DatabaseChange.favourites)
              .listen(changes.add);
          addTearDown(events.cancel);

          Future<void> press(LogicalKeyboardKey key, String expected) async {
            await tester.sendKeyEvent(key, platform: device);
            await tester.pumpAndSettle();
            _focused(expected);
          }

          Future<void> back() async {
            if (tv) {
              await tester.binding.handlePopRoute();
            } else {
              await tester.sendKeyEvent(
                LogicalKeyboardKey.escape,
                platform: device,
              );
            }
            await tester.pumpAndSettle();
          }

          final favourite = _card(HomeShelf.series);
          expect(favourite, findsNothing);
          for (final saved in [false, true]) {
            final opener = saved ? favourite : _card(HomeShelf.newSeries);
            final action = saved ? _remove : _add;
            final last = 'Season $count';
            final name = '$platform-$count-${saved ? 'remove' : 'add'}';
            await tester.ensureVisible(opener);
            await tester.pumpAndSettle();
            await tester.tap(opener);
            await tester.pumpAndSettle();
            _focused('Season 1');
            for (var i = 2; i <= count; i++) {
              await press(down, 'Season $i');
            }
            await _capture(tester, '$name-last');
            await press(down, action);
            await _capture(tester, '$name-action');
            await press(up, last);
            await press(select, 'Episode 1 · Walk $count');
            await back();
            _focused(last);
            await press(down, action);
            expect(changes, isEmpty);
            await press(select, saved ? _add : _remove);
            expect(changes, [DatabaseChange.favourites]);
            expect(db.isSaved(LibraryKey(LibraryKind.series, '1')), !saved);
            await press(up, last);
            await back();
            expect(favourite, saved ? findsNothing : findsOneWidget);
            changes.clear();
          }
          expect(player.commands, isEmpty);
          expect(network.requests, 0);
        },
      );
    }
  }
}
