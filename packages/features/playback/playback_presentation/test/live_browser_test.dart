import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusNode, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_presentation/playback_presentation.dart';

final class _Directory implements LiveDirectory {
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  List<LiveChoice> read(String? group, int offset, int limit) => group == null
      ? [(id: 'region', label: 'Regional')]
      : [(id: '41', label: 'Harbour TV')];
}

final class _Feed implements LiveTransport {
  final calls = <String>[];
  late StreamController<LiveEvent> current;
  bool active = false;
  @override
  Stream<LiveEvent> start(LiveChannel channel, LiveFormat format) {
    expect(active, isFalse);
    calls.add(channel.id);
    active = true;
    current = StreamController<LiveEvent>();
    return current.stream;
  }

  @override
  void stop() {
    if (active) current.close();
    active = false;
  }
}

Future<ByteData> font(String name) async {
  final file = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
  );
  return ByteData.sublistView(await file.readAsBytes());
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform group, tune, stall, retry, back and account recovery',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final back = FocusNode();
        addTearDown(back.dispose);
        final feed = _Feed();
        final session = PlaybackSession(feed);
        addTearDown(session.dispose);
        var settings = false;
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Future<void> capture(String name) async {
          if (Platform.isLinux) {
            await expectLater(
              find.byType(GcApp),
              matchesGoldenFile('goldens/${platform}_$name.png'),
            );
          }
        }

        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Live TV',
              body: GcSectionsList(
                children: [
                  GcButton(
                    label: 'Back',
                    focusNode: back,
                    autofocus: true,
                    onPressed: () {},
                  ),
                  LiveBrowser(
                    session: session,
                    browse: BrowseLive(_Directory()),
                    surface: (_) => const GcStatus(message: 'Test signal'),
                    back: back,
                    allChannels: (_) => const GcStatus(message: 'All channels'),
                    openSettings: () => settings = true,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await key(LogicalKeyboardKey.arrowDown);
        await key(choose);
        expect(find.text('Harbour TV'), findsOneWidget);
        await key(LogicalKeyboardKey.arrowDown);
        await key(LogicalKeyboardKey.arrowDown);
        await capture('group');
        expect(feed.calls, isEmpty);
        await key(choose);
        expect(feed.calls, ['41']);
        expect(find.text('Connecting to channel…'), findsOneWidget);
        feed.current.add(LiveEvent.playing);
        await tester.pumpAndSettle();
        expect(find.text('Playing live'), findsOneWidget);
        await capture('playing');
        feed.current.add(LiveEvent.buffering);
        await tester.pumpAndSettle();
        expect(find.text('Reconnecting…'), findsOneWidget);
        feed.current.add(LiveEvent.failed);
        await tester.pumpAndSettle();
        await key(LogicalKeyboardKey.arrowDown);
        await capture('retry');
        await key(choose);
        expect(feed.calls, ['41', '41']);
        await key(LogicalKeyboardKey.escape);
        expect(feed.active, isFalse);
        expect(find.text('Harbour TV'), findsOneWidget);
        await tester.tap(find.text('Harbour TV'));
        await tester.pumpAndSettle();
        feed.current.add(LiveEvent.rejected);
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsNothing);
        await tester.tap(find.text('Account settings'));
        expect(settings, isTrue);
        expect(feed.active, isFalse);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      },
    );
  }
}
