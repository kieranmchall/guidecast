import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';

import 'home_fixture.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadHomeFonts();
  });
  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform Settings observes one refresh across navigation and retries only the failed section',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final db = MemoryDatabase();
        final previous = homeDate.subtract(const Duration(hours: 1));
        for (final kind in LibraryKind.values) {
          db.beginSection(kind).commit(success: previous);
        }
        final release = Completer<void>();
        var offline = true;
        final network = FakeNetworkTransport((request, attempt) async {
          if (attempt == 1) await release.future;
          final action = request.uri.queryParameters['action'];
          if (offline && action == 'get_vod_categories')
            throw NetworkFailure.offline;
          final body = switch (action) {
            'get_live_categories' ||
            'get_series_categories' ||
            'get_vod_categories' => '[]',
            'get_live_streams' ||
            'get_vod_streams' => '[{"stream_id":1,"name":"Cliffs"}]',
            'get_series' => '[{"series_id":2,"name":"Coast"}]',
            _ => throw StateError('Unexpected action'),
          };
          return NetworkResponse(
            200,
            NetworkHeaders({}),
            Stream.value(utf8.encode(body)),
          );
        });
        await mountHome(tester, tv, db, network);

        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Future<void> settings() async {
          final target = find.widgetWithText(GcNavigationItem, 'Settings');
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        Future<void> back() async {
          if (tv) {
            await tester.binding.handlePopRoute();
          } else {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          }
          await tester.pumpAndSettle();
          expect(find.text('Explore'), findsOneWidget);
          expect(find.text('Refresh library'), findsNothing);
        }

        Future<void> capture(String stage) async {
          final folder = Platform.environment['GUIDECAST_EVIDENCE'];
          if (folder == null) return;
          final pending = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await pending;
            final data = await image.toByteData();
            image.dispose();
            await File('$folder/$platform-settings-$stage.rgba.gz')
                .writeAsBytes(gzip.encode(data!.buffer.asUint8List()));
          });
        }

        Future<void> waitForImport(LibraryKind kind) async {
          // Catalogue parsing happens in another isolate.
          for (var i = 0; i < 200 && db.lastSuccess(kind) != homeDate; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump(const Duration(milliseconds: 1));
          }
          expect(
            db.lastSuccess(kind),
            homeDate,
            reason: 'Refresh reached request #${network.requests}',
          );
          await tester.pumpAndSettle();
        }

        void focused(String label) {
          final widget = FocusManager.instance.primaryFocus!.context!.widget;
          expect(
            find.descendant(
              of: find.byWidget(widget),
              matching: find.text(label),
            ),
            findsOneWidget,
          );
          expect(find.text(label).hitTestable(), findsOneWidget);
        }

        expect(find.text('Refresh library'), findsNothing);
        await settings();
        expect(network.requests, 0);
        focused('Manage groups');
        await key(LogicalKeyboardKey.arrowDown);
        focused('Refresh library');
        await key(choose);
        expect(network.requests, 1);
        await back();
        await settings();
        expect(find.textContaining('Live TV · Refreshing'), findsOneWidget);
        expect(network.requests, 1);
        await capture('progress');
        await back();
        release.complete();
        await waitForImport(LibraryKind.series);
        expect(network.requests, 5);
        expect(db.lastSuccess(LibraryKind.movies), previous);
        await settings();
        expect(
          find.textContaining(
            'Movies · Downloading groups failed. Provider unreachable. Check your connection. (LI421)',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('Series · 1 saved'), findsOneWidget);
        expect(find.textContaining('fixture.invalid'), findsNothing);
        expect(find.textContaining('synthetic'), findsNothing);
        await capture('failure');

        tester.view.physicalSize = const Size(540, 480);
        await tester.pumpAndSettle();
        await key(LogicalKeyboardKey.arrowDown);
        focused('Refresh library');
        await key(LogicalKeyboardKey.arrowDown);
        focused('Retry Movies');
        await capture('narrow-retry');
        offline = false;
        if (tv) {
          await key(choose);
        } else {
          await tester.tap(find.text('Retry Movies'));
          await tester.pumpAndSettle();
        }
        await waitForImport(LibraryKind.movies);
        focused('Refresh library');
        expect(find.text('Retry Movies'), findsNothing);
        expect(
          find.textContaining(
            'Movies · 1 saved · Updated 2027-02-05 18:00 UTC',
          ),
          findsOneWidget,
        );
        expect(network.requests, 7);
        await capture('narrow-success');
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );
  }
}
