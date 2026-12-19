import 'dart:async';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusNode, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guide_application/guide_application.dart';
import 'package:guide_domain/guide_domain.dart';
import 'package:guide_presentation/guide_presentation.dart';

class _Schedule implements ScheduleSource {
  @override
  GuideFailure? readFailure;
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

class _Guide implements GuideRepository {
  _Guide(this.clock, this.schedule);
  final DateTime Function() clock;
  final _Schedule schedule;
  @override
  DateTime? lastSuccess;
  Object? failure, readFailure;
  int downloads = 0;
  bool cancelled = false;
  Completer<void>? gate;
  @override
  Future<void> refresh() async {
    downloads++;
    if (failure case final error?) throw error;
    await gate?.future;
    lastSuccess = clock();
    schedule.title = 'Replacement';
    schedule.updates.add(null);
  }

  @override
  List<Programme> read(String channel, DateTime from, DateTime until) {
    if (readFailure case final error?) throw error;
    return [Programme(schedule.title, from, until)];
  }

  @override
  void cancel() {
    cancelled = true;
  }
}

class _Corrections implements CorrectionRepository {
  GuideFailure? failure;
  @override
  ScheduleCorrection settings(String live) {
    if (failure case final error?) throw error;
    return const ScheduleCorrection(
      manual: null,
      automatic: null,
      missing: false,
      provider: 0,
      extra: 0,
      channel: 0,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('unexpected correction operation');
}

void main() {
  testWidgets(
    'a busy correction keeps authorised rows and preview until a local retry succeeds',
    (tester) async {
      final schedule = _Schedule();
      final corrections = _Corrections()..failure = GuideFailure.readBusy;
      final window = WatchGuideWindow(schedule, now: () => DateTime.utc(2027));
      addTearDown(schedule.updates.close);
      addTearDown(window.dispose);
      var tunes = 0;
      await tester.pumpWidget(
        GcApp(
          home: GcGuideViewport(
            child: ScheduleBrowser(
              window: window,
              corrections: CorrectSchedule(corrections, () {}),
              navigation: ScheduleNavigation(),
              allowed: (_) => true,
              preview: (_) => const GcStatus(message: 'Preview'),
              onTune: (_, _) => tunes++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('GD125'), findsOneWidget);
      expect(find.text('Preview'), findsOneWidget);
      final grid = tester.widget<GcTimeline>(find.byType(GcTimeline)).focusNode;
      grid.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(tunes, 1);
      corrections.failure = null;
      await tester.tap(find.text('Retry guide'));
      await tester.pumpAndSettle();
      expect(find.textContaining('GD125'), findsNothing);
      expect(find.text('Preview'), findsOneWidget);
      expect(tunes, 1);
      corrections.failure = GuideFailure.denied;
      schedule.updates.add(null);
      await tester.pumpAndSettle();
      expect(find.byType(GcTimeline), findsNothing);
      expect(find.text('Preview'), findsNothing);
      expect(find.textContaining('First programme'), findsNothing);
    },
  );

  testWidgets('guide recovery advice is based only on the typed cause', (
    tester,
  ) async {
    for (final (error, code, advice) in [
      (GuideFailure.commitFull, 'GD101', 'Free disk space'),
      (GuideFailure.commitBusy, 'GD102', 'Retry at'),
      (GuideFailure.denied, 'GD105', 'Check your account'),
      (GuideFailure.invalid, 'GD106', 'Check with provider'),
      (GuideFailure.stageFull, 'GD107', 'Free disk space'),
      (GuideFailure.stageBusy, 'GD108', 'Retry at'),
      (StateError('secret=marker.invalid'), 'GD124', 'Try again later'),
    ]) {
      final now = DateTime.utc(2027);
      final schedule = _Schedule();
      final guide = _Guide(() => now, schedule)..failure = error;
      final bloc = GuideBloc(
        RefreshGuide(guide, now: () => now),
        const Stream.empty(),
      );
      await tester.pumpWidget(
        GcApp(
          home: GuideListings(
            bloc: bloc,
            builder: (notice) => GcStatus(message: notice?.text ?? 'Loading'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining(code), findsOneWidget);
      expect(find.textContaining(advice), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.textContaining('marker'), findsNothing);
      if (advice != 'Free disk space')
        expect(find.textContaining('space'), findsNothing);
      unawaited(bloc.close());
      unawaited(schedule.updates.close());
    }
  });

  for (final tv in [false, true]) {
    testWidgets(
      'cached guide, pending and exhausted retry, manual recovery with focus, tv=$tv',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(960, 540)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        var now = DateTime.utc(2027);
        DateTime clock() => now;
        final schedule = _Schedule();
        final guide = _Guide(clock, schedule)
          ..lastSuccess = now.subtract(const Duration(days: 2))
          ..failure = GuideFailure.timeout;
        final window = WatchGuideWindow(schedule, now: clock);
        final bloc = GuideBloc(
          RefreshGuide(guide, now: clock),
          Stream.value(['1']),
        );
        final navigation = ScheduleNavigation();
        addTearDown(schedule.updates.close);
        addTearDown(window.dispose);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GuideListings(
              bloc: bloc,
              builder: (notice) => GcGuideViewport(
                child: ScheduleBrowser(
                  window: window,
                  navigation: navigation,
                  notice: notice,
                  allowed: (_) => true,
                  onTune: (_, _) => fail('Retry should not tune'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('GD104'), findsOneWidget);
        expect(find.textContaining('Retry at'), findsOneWidget);
        expect(find.textContaining('First programme'), findsWidgets);
        expect(find.text('Retry guide'), findsNothing);
        final grid = tester
            .widget<GcTimeline>(find.byType(GcTimeline))
            .focusNode;
        grid.requestFocus();
        for (final minutes in [1, 5, 15]) {
          final delay = Duration(minutes: minutes);
          now = now.add(delay);
          await tester.pump(delay);
          await tester.pumpAndSettle();
        }
        expect(guide.downloads, 4);
        expect(find.text('Retry guide'), findsOneWidget);
        expect(find.textContaining('Retry at'), findsNothing);
        expect(grid.hasPrimaryFocus, isTrue);
        guide.failure = null;
        guide.gate = Completer<void>();
        if (tv) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<GcButton>(find.byType(GcButton))
                .focusNode!
                .hasPrimaryFocus,
            isTrue,
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
        } else {
          await tester.tap(find.text('Retry guide'));
        }
        await tester.pumpAndSettle();
        expect(guide.downloads, 5);
        expect(grid.hasPrimaryFocus, isTrue);
        expect(find.textContaining('Refreshing guide'), findsOneWidget);
        guide.gate!.complete();
        await tester.pumpAndSettle();
        expect(find.textContaining('GD104'), findsNothing);
        expect(find.textContaining('Replacement'), findsWidgets);
        expect(grid.hasPrimaryFocus, isTrue);
        expect(bloc.state.status.saved, now);
        expect(bloc.state.current['1']?.title, 'Replacement');
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        unawaited(bloc.close());
        expect(guide.cancelled, isTrue);
      },
    );
  }

  testWidgets(
    'local read recovery never starts a download or leaks diagnostic data',
    (tester) async {
      final now = DateTime.utc(2027);
      final schedule = _Schedule();
      final guide = _Guide(() => now, schedule)
        ..lastSuccess = now
        ..readFailure = StateError('https://marker.invalid?password=secret');
      final bloc = GuideBloc(
        RefreshGuide(guide, now: () => now),
        Stream.value(['1']),
      );
      addTearDown(schedule.updates.close);
      await tester.pumpWidget(
        GcApp(
          home: GuideListings(
            bloc: bloc,
            builder: (notice) => GcStatus(message: notice?.text ?? 'Ready'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('GD103'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.textContaining('marker'), findsNothing);
      expect(find.textContaining('space'), findsNothing);
      guide.readFailure = null;
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(find.text('Ready'), findsOneWidget);
      expect(guide.downloads, 0);
      unawaited(bloc.close());
    },
  );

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
