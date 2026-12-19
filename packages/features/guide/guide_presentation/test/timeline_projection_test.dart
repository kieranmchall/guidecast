import 'dart:async';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show FocusNode, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guide_application/guide_application.dart';
import 'package:guide_domain/guide_domain.dart';
import 'package:guide_presentation/guide_presentation.dart';

class _Schedule implements ScheduleSource {
  final updates = StreamController<void>.broadcast(sync: true);
  final requests = <Completer<Uint8List?>>[];
  String title = 'First programme';
  @override
  Stream<void> get changes => updates.stream;
  @override
  bool hasEarlier(String id, DateTime before) => false;
  @override
  void cancelLogos() {}
  @override
  Future<Uint8List?> logo(String id) {
    final request = Completer<Uint8List?>();
    requests.add(request);
    return request.future;
  }

  @override
  List<GuideChannel> readWindow(
    String? group,
    int offset,
    int limit,
    DateTime from,
    DateTime until,
  ) => [
    (
      id: '1',
      label: 'Channel',
      quality: null,
      slots: scheduleSlots(from, until, [Programme(title, from, until)]),
    ),
  ];
}

class _FailedGroups implements GcGroupFeed {
  @override
  int get editingIndex => 0;
  @override
  int get selectedIndex => 0;
  @override
  List<({String id, String label, bool locked, bool hidden})> Function(int, int)
  get rows =>
      (_, _) => fail('Group list unavailable');
}

void main() {
  for (final (id, label, allowed, interrupted) in [
    ('missing', 'Channel', true, false),
    ('1', 'Replaced', true, false),
    ('1', 'Channel', false, false),
    ('1', 'Channel', true, true),
  ]) {
    testWidgets(
      'skip a stale shortcut ($id, $label, $allowed, interrupted=$interrupted) even after refresh',
      (tester) async {
        final source = _Schedule();
        final now = DateTime.utc(2027);
        final window = WatchGuideWindow(source, now: () => now);
        final navigation = ScheduleNavigation()..openChannel(id, label, 0, now);
        // An intervening frame without the guide cancels the shortcut.
        if (interrupted) await tester.pump();
        var canPlay = allowed;
        addTearDown(window.dispose);
        addTearDown(source.updates.close);
        await tester.pumpWidget(
          GcApp(
            home: GcGuideViewport(
              child: ScheduleBrowser(
                navigation: navigation,
                window: window,
                allowed: (_) => canPlay,
                onTune: (_, _) => fail('Unexpected preview'),
                playFullScreen: (_, _) => fail('Unexpected shortcut'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        canPlay = true;
        source.updates.add(null);
        await tester.pumpAndSettle();
        expect(find.byType(GcTimeline), findsOneWidget);
      },
    );
  }

  for (final tv in [false, true]) {
    testWidgets('a failed group list leaves route Back to the host, tv=$tv', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      final source = _Schedule();
      final window = WatchGuideWindow(source, now: () => DateTime.utc(2027));
      final navigation = ScheduleNavigation();
      final back = FocusNode();
      addTearDown(back.dispose);
      addTearDown(window.dispose);
      addTearDown(source.updates.close);
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: GcGroupsPane(
            title: 'Live TV',
            selected: null,
            groups: _FailedGroups(),
            back: back,
            select: (_) {},
            failure: GcButton(label: 'Reload groups', onPressed: () {}),
            child: GcGuideViewport(
              child: ScheduleBrowser(
                navigation: navigation,
                window: window,
                allowed: (_) => true,
                onTune: (_, _) => fail('Back must not tune'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final grid = tester.widget<GcTimeline>(find.byType(GcTimeline));
      grid.focusNode.requestFocus();
      await tester.pumpAndSettle();
      expect(grid.focusNode.hasPrimaryFocus, isTrue);
      expect(find.text('Reload groups'), findsOneWidget);
      expect(navigation.back(), isFalse);
      await tester.pumpAndSettle();
      expect(navigation.back(), isFalse);
    });

    testWidgets(
      'an absent logo does not rebuild or preserve stale actions, tv=$tv',
      (tester) async {
        final source = _Schedule();
        final window = WatchGuideWindow(source, now: () => DateTime.utc(2027));
        addTearDown(window.dispose);
        addTearDown(source.updates.close);
        final tunes = <String>[];
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcGuideViewport(
              child: ScheduleBrowser(
                navigation: ScheduleNavigation(),
                window: window,
                allowed: (_) => true,
                onTune: (id, _) => tunes.add(id),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        GcTimeline grid() => tester.widget<GcTimeline>(find.byType(GcTimeline));
        final original = grid();
        source.requests.single.complete(null);
        await tester.pumpAndSettle();
        expect(identical(grid(), original), isTrue);

        // No asynchronous invalidation has reached the UI yet. Activation
        // still rereads the current programme before it can start playback.
        source.title = 'Replacement';
        original.activate();
        await tester.pumpAndSettle();
        expect(tunes, isEmpty);
        expect(grid().description, contains('Replacement'));
        expect(source.requests, hasLength(1));
        final prior = grid();
        source.updates.add(null);
        await tester.pumpAndSettle();
        expect(source.requests, hasLength(2));
        prior.activate();
        await tester.pumpAndSettle();
        expect(tunes, isEmpty);
        source.requests.last.complete(null);
        grid().activate();
        await tester.pumpAndSettle();
        expect(tunes, ['1']);
      },
    );
  }
}
