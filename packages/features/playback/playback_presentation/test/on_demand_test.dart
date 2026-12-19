import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, FocusManager, Offset, Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_presentation/playback_presentation.dart';

final class _Refusal implements OnDemandSession, StreamFailureSource {
  @override
  StreamProblem? streamProblem;
  _Refusal(this.phase, [this.failure]);
  final ResumeFailure? failure;
  final starts = <bool>[];
  final OnDemandPhase phase;
  int attempts = 0;
  @override
  TrackResult selectTrack(PlaybackTrack choice) =>
      fail('unexpected track selection');
  @override
  Stream<OnDemandProgress> play(OnDemandTarget item, bool Function() allowed) {
    attempts++;
    starts.add(item.restart);
    return Stream.value((
      information: null,
      resumeFailure: failure,
      phase: phase,
      position: Duration.zero,
      duration: null,
      seek: false,
    ));
  }

  @override
  void pause(bool value) => fail('unexpected pause');
  @override
  void seek(Duration position) => fail('unexpected seek');
  @override
  void stop() {}
}

final class _Timing extends _Refusal implements SubtitleAdjustment {
  _Timing() : super(OnDemandPhase.playing);
  final progress = StreamController<OnDemandProgress>();
  Duration offset = Duration.zero;
  Duration position = const Duration(seconds: 12);
  final seeks = <Duration>[];

  @override
  void seek(Duration target) {
    seeks.add(target);
    position = target;
    active(true);
  }

  TimingProblem? problem;
  final writes = <Duration>[];

  void active(bool enabled) => progress.add((
    information: PlaybackInformation(
      1,
      'Fixture',
      tracks: [
        PlaybackTrack(
          'Subtitle 1',
          subtitle: true,
          selected: true,
          canTime: enabled,
        ),
      ],
    ),
    resumeFailure: null,
    phase: phase,
    position: position,
    duration: const Duration(minutes: 2),
    seek: true,
  ));

  @override
  Stream<OnDemandProgress> play(OnDemandTarget item, bool Function() allowed) {
    attempts++;
    active(true);
    return progress.stream;
  }

  @override
  TimingResult timing(PlaybackTrack track, Duration? value) {
    expect(track.canTime, isTrue);
    if (problem != null) return (offset: null, problem: problem);
    if (value != null) {
      writes.add(value);
      offset = value;
    }
    return (offset: offset, problem: null);
  }
}

/// Keep reported time independent of commands to simulate delayed samples.
final class _Screening implements OnDemandSession, PlaybackAccess {
  bool allowed = true;
  final changes = StreamController<void>.broadcast(sync: true);
  @override
  Stream<void> get accessChanges => changes.stream;
  final picks = <PlaybackTrack>[];
  final events = StreamController<OnDemandProgress>();
  final seeks = <Duration>[];
  final pauses = <bool>[];
  int opens = 0;
  Duration position = Duration.zero;
  Duration? duration;
  bool seekable = true;
  late PlaybackInformation information;

  @override
  Stream<OnDemandProgress> play(OnDemandTarget item, bool Function() allowed) {
    information = PlaybackInformation(
      ++opens,
      item.identity,
      codec: 'H.264',
      width: 1280,
      height: 720,
      fps: 24,
      tracks: const [
        PlaybackTrack('Audio 1', subtitle: false, selected: true),
        PlaybackTrack('Subtitles off', subtitle: true, selected: true),
      ],
    );
    report();
    return events.stream;
  }

  void report() => events.add((
    information: information,
    resumeFailure: null,
    phase: pauses.lastOrNull == true
        ? OnDemandPhase.paused
        : OnDemandPhase.playing,
    position: position,
    duration: duration,
    seek: seekable,
  ));

  @override
  void pause(bool value) {
    pauses.add(value);
    report();
  }

  @override
  void seek(Duration position) => seeks.add(position);
  @override
  void stop() {
    events.close();
    scheduleMicrotask(changes.close);
  }

  @override
  TrackResult selectTrack(PlaybackTrack choice) {
    picks.add(choice);
    return TrackResult.accepted;
  }
}

class _Remote {
  final bindings = <MediaCommands>[];
  final states = <(bool, bool)>[];
  int released = 0;

  MediaControls connect(MediaCommands commands) {
    bindings.add(commands);
    return (
      update: (paused, seekable) => states.add((paused, seekable)),
      close: () => released++,
    );
  }
}

Future<({Future<void> done, WatchOnDemand watch})> _open(
  WidgetTester tester,
  _Screening session,
  bool tv, {
  _Remote? remote,
  MediaControlsFactory? connect,
}) async {
  final app = GcApp(
    tv: tv,
    home: const GcStatus(message: 'Library'),
  );
  final factory = connect ?? remote?.connect;
  await tester.pumpWidget(
    factory == null ? app : PlaybackMediaScope(connect: factory, child: app),
  );
  final watch = WatchOnDemand(session);
  final done = showOnDemand(
    tester.element(find.text('Library')),
    watch,
    OnDemandTarget(
      '42',
      'Coastlines',
      format: tv ? 'mkv' : 'mp4',
      episode: tv
          ? (id: '2', title: 'The crossing', number: 2, season: 1)
          : null,
    ),
    (_) => const GcStatus(message: 'Synthetic picture'),
    () => session.allowed,
  );
  await tester.pumpAndSettle();
  return (done: done, watch: watch);
}

Future<void> _capture(WidgetTester tester, String name) async {
  final directory = Platform.environment['GUIDECAST_EVIDENCE'];
  if (directory == null) return;
  final shot = captureImage(tester.element(find.byType(GcApp)));
  await tester.runAsync(() async {
    final image = await shot;
    final bytes = await image.toByteData();
    image.dispose();
    await File('$directory/$name.rgba')
        .writeAsBytes(bytes!.buffer.asUint8List());
  });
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
    final platform = tv ? 'tv' : 'desktop';
    testWidgets('$platform subtitle timing adjusts only the current track', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final session = _Timing();
      addTearDown(session.progress.close);
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: const GcPage(
            title: 'Library',
            body: GcStatus(message: 'Ready'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final closed = showOnDemand(
        tester.element(find.text('Ready')),
        WatchOnDemand(session),
        OnDemandTarget(
          '1',
          'Fixture',
          format: 'mp4',
          episode: tv ? (id: '2', title: 'Part', number: 1, season: 1) : null,
        ),
        (_) => const GcStatus(message: 'Picture'),
        () => true,
      );
      await tester.pumpAndSettle();
      final picture = tester.element(find.text('Picture'));
      final activate = tv
          ? LogicalKeyboardKey.select
          : LogicalKeyboardKey.enter;
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      Future<void> back() async {
        if (tv) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        }
        await tester.pumpAndSettle();
      }

      await press(LogicalKeyboardKey.arrowDown);
      expect(find.text('Subtitle timing').hitTestable(), findsOneWidget);
      for (var i = 0; i < 3; i++) {
        await press(LogicalKeyboardKey.arrowRight);
      }
      await press(activate);
      expect(find.textContaining('0.0 s · Original'), findsOneWidget);
      await press(activate);
      expect(find.textContaining('-0.1 s · Earlier'), findsOneWidget);
      await press(LogicalKeyboardKey.arrowRight);
      await press(activate);
      await press(activate);
      expect(find.textContaining('+0.1 s · Later'), findsOneWidget);
      await _capture(tester, '$platform-timing');
      await back();
      expect(find.text('Subtitle timing'), findsOneWidget);
      expect(find.text('0:12'), findsOneWidget);
      expect(find.text('2:00'), findsOneWidget);
      expect(session.seeks, isEmpty);
      if (tv) {
        await press(LogicalKeyboardKey.arrowUp);
        await press(LogicalKeyboardKey.arrowRight);
      } else {
        final track = tester.getRect(find.byKey(const ValueKey('seek-track')));
        await tester.tapAt(track.centerLeft + Offset(track.width * .75, 0));
        await tester.pumpAndSettle();
      }
      final target = tv
          ? const Duration(seconds: 22)
          : const Duration(seconds: 90);
      expect(session.seeks, [target]);
      expect(find.text(tv ? '0:22' : '1:30'), findsOneWidget);
      expect(session.writes.map((d) => d.inMilliseconds), [-100, 0, 100]);
      await _capture(tester, '$platform-seek-with-timing');
      await press(LogicalKeyboardKey.arrowDown);
      expect(
        tester
            .widget<GcButton>(find.widgetWithText(GcButton, 'Subtitle timing'))
            .focusNode!
            .hasFocus,
        isTrue,
      );
      await press(activate);
      expect(find.textContaining('+0.1 s · Later'), findsOneWidget);
      expect(session.attempts, 1);
      expect(tester.element(find.text('Picture')), same(picture));
      await tester.pump(GcVideoSlot.inactivity + const Duration(seconds: 1));
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(find.textContaining('0.0 s · Original'), findsOneWidget);
      expect(session.writes.map((d) => d.inMilliseconds), [-100, 0, 100, 0]);
      await back();
      expect(find.text('Subtitle timing'), findsOneWidget);
      await press(activate);
      for (final problem in TimingProblem.values) {
        session.problem = problem;
        await tester.tap(find.text('Later'));
        await tester.pumpAndSettle();
        expect(find.textContaining('(${problem.code})'), findsOneWidget);
      }
      session.problem = null;
      final held = await tester.startGesture(
        tester.getCenter(find.text('Earlier')),
      );
      session.active(false);
      await tester.pumpAndSettle();
      await held.up();
      await tester.pumpAndSettle();
      expect(find.text('Earlier'), findsNothing);
      expect(find.text('Subtitle timing'), findsNothing);
      expect(session.writes, hasLength(4));
      expect(session.seeks, [target]);
      expect(session.attempts, 1);
      expect(tester.element(find.text('Picture')), same(picture));
      await back();
      await back();
      await closed;
    });
    testWidgets(
      '$platform pointer hiding follows playing, pause, buffering and end',
      (tester) async {
        final session = _Screening();
        final closed = await _open(tester, session, tv);
        bool playing() => tester
            .widget<GcPlaybackInput>(find.byType(GcPlaybackInput))
            .fullScreenPlaying;
        expect(playing(), isTrue);
        session.pause(true);
        await tester.pumpAndSettle();
        expect(playing(), isFalse);
        for (final phase in [OnDemandPhase.buffering, OnDemandPhase.ended]) {
          session.pause(false);
          await tester.pumpAndSettle();
          expect(playing(), isTrue);
          session.events.add((
            information: null,
            resumeFailure: null,
            phase: phase,
            position: session.position,
            duration: session.duration,
            seek: false,
          ));
          await tester.pumpAndSettle();
          expect(playing(), isFalse);
        }
        await tester.tap(find.text('Exit playback'));
        await tester.pumpAndSettle();
        await closed.done;
        expect(find.byType(GcPlaybackInput), findsNothing);
      },
    );

    testWidgets(
      '$platform restore guidance stays in the picker with the real selection',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final session = _Screening()..position = const Duration(seconds: 23);
        final closed = await _open(tester, session, tv);
        const tracks = [
          PlaybackTrack('Audio 1', subtitle: false, selected: true),
          PlaybackTrack('Subtitles off', subtitle: true, selected: false),
          PlaybackTrack('Subtitle 1', subtitle: true, selected: true),
        ];
        for (final (failure, guidance) in [
          (
            TrackResult.unsupported,
            'Track unavailable. Choose another track. (TRACK-107)',
          ),
          (
            TrackResult.subtitleRejected,
            'Subtitle switch rejected. Choose another track. (OS826)',
          ),
          (
            TrackResult.subtitleUnconfirmed,
            'Subtitle switch not confirmed. Check the current track. (OS827)',
          ),
          (
            TrackResult.unknown,
            'Cannot change track. Keep the current selection or choose another. (TRACK-199)',
          ),
        ]) {
          session.information = session.information.withTracks(
            tracks,
            restoreFailures: (audio: null, subtitle: failure),
          );
          session.report();
          await tester.pumpAndSettle();
          expect(find.textContaining(failure.code!), findsNothing);
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
          expect(find.textContaining(failure.code!), findsNothing);
          await tester.tap(find.byKey(const ValueKey('track-selector')));
          await tester.pumpAndSettle();
          expect(
            find.text('Couldn’t restore subtitles. $guidance').hitTestable(),
            findsOneWidget,
          );
          expect(
            tester
                .widget<GcButton>(find.widgetWithText(GcButton, 'Subtitle 1'))
                .selected,
            isTrue,
          );
          expect(
            tester
                .widget<GcButton>(
                  find.widgetWithText(GcButton, 'Subtitles off'),
                )
                .selected,
            isFalse,
          );
          await _capture(tester, '$platform-restore-${failure.code}');
          session.information = session.information.withTracks(tracks);
          session.report();
          await tester.pumpAndSettle();
          expect(find.textContaining(failure.code!), findsNothing);
          await tester.tap(find.text('Subtitle 1'));
          await tester.pumpAndSettle();
        }
        expect(session.opens, 1);
        expect(session.picks, List.filled(4, tracks.last));
        expect(session.pauses, isEmpty);
        expect(session.seeks, isEmpty);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await closed.done;
      },
    );
    testWidgets(
      '$platform first picture press, held seeking, options and cancel',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final session = _Screening()
          ..position = const Duration(minutes: 1)
          ..duration = const Duration(minutes: 2);
        final closed = await _open(tester, session, tv);
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        const right = LogicalKeyboardKey.arrowRight;
        const left = LogicalKeyboardKey.arrowLeft;
        const down = LogicalKeyboardKey.arrowDown;
        const back = LogicalKeyboardKey.escape;
        void focused(String label) {
          final node = FocusManager.instance.primaryFocus!.context!;
          expect(
            find.descendant(
              of: find.byWidget(node.widget),
              matching: find.text(label),
            ),
            findsOneWidget,
          );
        }

        // Entry information is visible and the picture is already active.
        await tester.sendKeyDownEvent(choose);
        await tester.pumpAndSettle();
        await tester.sendKeyRepeatEvent(choose);
        await tester.sendKeyUpEvent(choose);
        await tester.pumpAndSettle();
        expect(session.pauses, [true]);
        await tester.pump(GcVideoSlot.inactivity);
        await tester.pumpAndSettle();
        expect(find.text('Resume'), findsNothing);
        await press(LogicalKeyboardKey.space);
        expect(session.pauses, [true, false]);
        await press(LogicalKeyboardKey.mediaPlayPause);
        expect(session.pauses.last, isTrue);
        await press(LogicalKeyboardKey.mediaPlay);
        await press(LogicalKeyboardKey.mediaPause);
        expect(session.pauses, [true, false, true, false, true]);

        // A down event reveals a proposed time, before any player seek.
        await tester.sendKeyDownEvent(right);
        await tester.pumpAndSettle();
        await _capture(tester, '$platform-direct-first');
        expect(find.text('Seek to 1:10'), findsOneWidget);
        expect(find.text('1:00'), findsOneWidget);
        expect(session.seeks, isEmpty);
        await tester.sendKeyUpEvent(right);
        await tester.pumpAndSettle();
        await press(right);
        await press(LogicalKeyboardKey.mediaFastForward);
        await press(LogicalKeyboardKey.mediaRewind);
        expect(session.seeks.map((time) => time.inSeconds), [70, 80, 90, 80]);
        await press(back);
        expect(find.byType(GcSeekBar), findsNothing);

        session.position = const Duration(seconds: 65);
        session.report();
        await tester.pump(const Duration(seconds: 3));
        await tester.sendKeyDownEvent(right);
        for (var i = 0; i < 3; i++) {
          await tester.sendKeyRepeatEvent(right);
        }
        await tester.pumpAndSettle();
        expect(find.text('Seek to 1:45'), findsOneWidget);
        expect(session.seeks, hasLength(4));
        await _capture(tester, '$platform-direct-held');
        await tester.sendKeyUpEvent(right);
        await tester.pumpAndSettle();
        expect(session.seeks, hasLength(5));
        expect(session.seeks.last.inSeconds, 105);
        expect(session.pauses.last, isTrue);
        await press(down);
        focused('Resume');
        await _capture(tester, '$platform-direct-options');
        expect(session.pauses, hasLength(5));
        await press(right);
        focused('Back 10 seconds');
        await tester.sendKeyDownEvent(choose);
        await tester.sendKeyRepeatEvent(choose);
        await tester.pumpAndSettle();
        expect(session.seeks, hasLength(5));
        expect(find.text('Seek to 1:25'), findsOneWidget);
        await tester.sendKeyUpEvent(choose);
        await tester.pumpAndSettle();
        expect(session.seeks.last.inSeconds, 85);
        await press(right);
        focused('Forward 10 seconds');
        await press(choose);
        expect(session.seeks.last.inSeconds, 95);
        await press(right);
        focused('Aspect ratio · Auto');
        await press(right);
        focused('Audio and subtitles');
        await press(choose);
        await press(right);
        focused('Subtitles off');
        await press(back);
        focused('Audio and subtitles');
        await press(choose);
        await press(choose);
        expect(session.picks.single.label, 'Audio 1');
        expect(find.byType(GcSeekBar), findsNothing);
        expect(session.pauses, hasLength(5));

        final count = session.seeks.length;
        await tester.sendKeyDownEvent(left);
        await tester.pumpAndSettle();
        await press(down);
        await tester.sendKeyUpEvent(left);
        await tester.pumpAndSettle();
        expect(session.seeks, hasLength(count));
        focused('Resume');
        await press(back);
        await tester.sendKeyDownEvent(right);
        await tester.pumpAndSettle();
        await press(back);
        await tester.sendKeyUpEvent(right);
        await tester.pumpAndSettle();
        expect(session.seeks, hasLength(count));
        await tester.tap(find.byType(GcVideoSlot));
        await tester.pumpAndSettle();
        focused('Resume');
        final skip = find.text('Forward 10 seconds');
        final finger = await tester.startGesture(tester.getCenter(skip));
        await tester.pump(const Duration(milliseconds: 800));
        expect(session.seeks, hasLength(count));
        expect(find.textContaining('Seek to'), findsOneWidget);
        await finger.cancel();
        await tester.pumpAndSettle();
        expect(session.seeks, hasLength(count));
        final hold = await tester.startGesture(tester.getCenter(skip));
        await tester.pump(const Duration(milliseconds: 800));
        expect(session.seeks, hasLength(count));
        await hold.up();
        await tester.pumpAndSettle();
        expect(session.seeks, hasLength(count + 1));

        session.seekable = false;
        session.report();
        await tester.pumpAndSettle();
        await press(back);
        await press(right);
        await press(LogicalKeyboardKey.mediaRewind);
        expect(find.byType(GcSeekBar), findsNothing);
        expect(session.seeks, hasLength(count + 1));
        await press(down);
        focused('Resume');
        await press(choose);
        expect(session.pauses.last, isFalse);
        expect(session.opens, 1);
        await press(back);
        await press(back);
        await closed.done;
      },
    );
    testWidgets(
      '$platform Mac registration errors keep local controls active',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        for (final (failure, code, guidance) in [
          (MediaControlProblem.linkage, 'MC101', 'update Guidecast'),
          (MediaControlProblem.unavailable, 'MC201', 'reopen Guidecast'),
          (StateError('synthetic-private-error'), 'MC299', 'in-app controls'),
        ]) {
          final session = _Screening()..duration = const Duration(minutes: 2);
          final closed = await _open(
            tester,
            session,
            tv,
            connect: (_) => throw failure,
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
          expect(find.textContaining('($code)').hitTestable(), findsOneWidget);
          expect(find.textContaining(guidance), findsOneWidget);
          expect(find.textContaining('synthetic-private-error'), findsNothing);
          expect(find.text('Pause').hitTestable(), findsOneWidget);
          await _capture(tester, '$platform-$code');
          await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
          await tester.pumpAndSettle();
          expect(session.pauses, [true]);
          await tester.sendKeyEvent(
            tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
          );
          await tester.pumpAndSettle();
          expect(session.pauses, [true, false]);
          for (final key in [
            LogicalKeyboardKey.arrowRight,
            LogicalKeyboardKey.arrowRight,
            tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
          ]) {
            await tester.sendKeyEvent(key);
            await tester.pumpAndSettle();
          }
          expect(session.seeks.single, const Duration(seconds: 10));
          await tester.tap(find.text('Exit playback'));
          await tester.pumpAndSettle();
          await closed.done;
        }
      },
    );

    testWidgets('$platform pending skips survive same-tune buffering', (
      tester,
    ) async {
      final session = _Screening()
        ..position = const Duration(minutes: 1)
        ..duration = const Duration(minutes: 2);
      final remote = _Remote();
      final closed = await _open(tester, session, tv, remote: remote);
      final original = remote.bindings.single;
      for (final keyboard in [false, true]) {
        if (keyboard) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        } else {
          original.skip(true);
        }
        await tester.pumpAndSettle();
        expect(session.seeks.last.inSeconds, 70);
        session.events.add((
          information: null,
          resumeFailure: null,
          phase: OnDemandPhase.buffering,
          position: session.position,
          duration: session.duration,
          seek: true,
        ));
        await tester.pumpAndSettle();
        expect(remote.released, 0);
        expect(remote.states.last, (false, false));
        original.skip(true);
        await tester.pump(const Duration(seconds: 3));
        session.report();
        await tester.pumpAndSettle();
        if (keyboard) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        } else {
          original.skip(true);
        }
        await tester.pumpAndSettle();
        expect(session.seeks.map((t) => t.inSeconds), [70, 80]);
        expect(remote.bindings.single, original);
        expect(remote.states.last, (false, true));
        session.seeks.clear();
        session.position = const Duration(seconds: 80);
        session.report();
        session.position = const Duration(seconds: 60);
        session.report();
        await tester.pumpAndSettle();
      }
      session.information = const PlaybackInformation(
        2,
        'Replacement',
        tracks: [],
      );
      session.report();
      await tester.pumpAndSettle();
      expect(remote.released, 1);
      original.skip(true);
      remote.bindings.last.skip(true);
      await tester.pumpAndSettle();
      expect(session.seeks.single.inSeconds, 70);
      closed.watch.stop();
      await tester.pumpAndSettle();
      expect(remote.released, 2);
      await tester.tap(find.text('Exit playback'));
      await tester.pumpAndSettle();
      await closed.done;
    });

    testWidgets('$platform system controls are scoped to one permitted tune', (
      tester,
    ) async {
      final session = _Screening()
        ..position = const Duration(minutes: 1)
        ..duration = const Duration(minutes: 2);
      final remote = _Remote();
      final closed = await _open(tester, session, tv, remote: remote);
      final commands = remote.bindings.single;
      expect(remote.states.last, (false, true));

      // Focused keyboard media events are already owned by this binding.
      await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      await tester.sendKeyEvent(LogicalKeyboardKey.mediaFastForward);
      await tester.pumpAndSettle();
      expect(session.pauses, isEmpty);
      expect(session.seeks, isEmpty);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(session.seeks, isEmpty);
      commands.playback(true);
      await tester.pumpAndSettle();
      expect(session.pauses, [true]);
      expect(remote.states.last, (true, true));
      commands.skip(true);
      commands.skip(true);
      commands.skip(false);
      await tester.pumpAndSettle();
      expect(session.seeks.map((t) => t.inSeconds), [70, 80, 70]);
      commands.seek(true, true);
      await tester.pump(const Duration(milliseconds: 750));
      expect(session.seeks, hasLength(3));
      commands.seek(true, false);
      await tester.pumpAndSettle();
      expect(session.seeks.last.inSeconds, 100);
      expect(session.seeks, hasLength(4));
      expect(session.pauses, [true]);
      commands.playback(null);
      await tester.pumpAndSettle();
      expect(session.pauses, [true, false]);
      expect(remote.states.last, (false, true));
      expect(remote.bindings, hasLength(1));

      // A cancelled seek can leave its timeline visible until the idle
      // deadline. Restore the picture if that timeline vanished while away.
      expect(find.byType(GcSeekBar), findsOneWidget);
      await tester.pump(GcVideoSlot.inactivity);
      await tester.pumpAndSettle();
      expect(find.byType(GcSeekBar), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await tester.pump();
      final picture = tester.widget<GcVideoSlot>(find.byType(GcVideoSlot));
      expect(picture.focusNode?.hasPrimaryFocus, isTrue);
      expect(session.seeks, hasLength(4));
      expect(session.opens, 1);

      // An old key-up or queued remote command cannot move another title.
      commands.seek(false, true);
      session.information = const PlaybackInformation(
        2,
        'Next synthetic episode',
        tracks: const [],
      );
      session.report();
      await tester.pumpAndSettle();
      expect(remote.released, 1);
      commands.seek(false, false);
      commands.skip(true);
      commands.playback(true);
      await tester.pumpAndSettle();
      expect(session.pauses, hasLength(2));
      expect(session.seeks, hasLength(4));
      final current = remote.bindings.last;
      session.seekable = false;
      session.report();
      await tester.pumpAndSettle();
      expect(remote.states.last, (false, false));
      current.skip(true);
      current.seek(false, true);
      current.seek(false, false);
      current.playback(true);
      await tester.pumpAndSettle();
      expect(session.seeks, hasLength(4));
      expect(session.pauses.last, isTrue);

      session.allowed = false;
      session.changes.add(null);
      current.playback(false);
      await tester.pumpAndSettle();
      await closed.done;
      expect(session.pauses, hasLength(3));
      expect(remote.released, 2);
      expect(session.opens, 1);
      expect(find.text('Library'), findsOneWidget);
    });

    testWidgets('$platform system ownership ends on host stop and exit', (
      tester,
    ) async {
      for (final stop in [false, true]) {
        final session = _Screening()..duration = const Duration(minutes: 2);
        final remote = _Remote();
        final closed = await _open(tester, session, tv, remote: remote);
        final lateCommand = remote.bindings.single;
        if (stop) {
          closed.watch.stop();
          await tester.pumpAndSettle();
          expect(remote.released, 1);
        }
        if (!stop) {
          await tester.pump(GcVideoSlot.inactivity);
          await tester.pumpAndSettle();
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        if (find.byType(GcVideoSlot).evaluate().isNotEmpty) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
        }
        await closed.done;
        lateCommand.playback(false);
        lateCommand.skip(true);
        await tester.pumpAndSettle();
        expect(session.pauses, isEmpty);
        expect(session.seeks, isEmpty);
        expect(remote.released, 1);
      }
    });
    testWidgets(
      '$platform on-demand timeline follows the player through pause and seek',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: const GcStatus(message: 'Library'),
          ),
        );
        final session = _Screening();
        final closed = showOnDemand(
          tester.element(find.text('Library')),
          WatchOnDemand(session),
          OnDemandTarget(
            '42',
            tv ? 'Coastlines' : 'The expedition',
            format: tv ? 'mkv' : 'mp4',
            episode: tv
                ? (id: '2', title: 'The crossing', number: 2, season: 1)
                : null,
          ),
          (_) => const GcStatus(message: 'Synthetic picture'),
          () => true,
        );
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Future<void> sample(Duration position) async {
          session.position = position;
          session.report();
          await tester.pumpAndSettle();
        }

        void unavailable() {
          expect(find.byType(GcSeekBar), findsNothing);
          expect(find.textContaining('10 seconds'), findsNothing);
          expect(find.text('Pause'), findsOneWidget);
        }

        await tester.pumpAndSettle();
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        await press(LogicalKeyboardKey.arrowDown);
        unavailable();
        session.duration = Duration.zero;
        await sample(Duration.zero);
        unavailable();
        const total = Duration(hours: 2);
        session.duration = total;
        session.seekable = false;
        await sample(Duration.zero);
        unavailable();
        session.seekable = true;
        await sample(Duration.zero);
        expect(find.text('0:00'), findsOneWidget);
        expect(find.text('2:00:00'), findsOneWidget);
        expect(session.opens, 1);
        expect(session.seeks, isEmpty);
        expect(session.pauses, isEmpty);

        await sample(const Duration(minutes: 37, seconds: 18));
        expect(find.text('37:18'), findsOneWidget);
        await press(choose);
        expect(session.pauses, [true]);
        await press(LogicalKeyboardKey.arrowUp);
        const right = LogicalKeyboardKey.arrowRight;
        const left = LogicalKeyboardKey.arrowLeft;
        await tester.sendKeyDownEvent(right);
        for (var i = 0; i < 5; i++) {
          await tester.sendKeyRepeatEvent(right);
        }
        await tester.pumpAndSettle();
        await tester.pump(GcVideoSlot.inactivity);
        await tester.pumpAndSettle();
        expect(find.text('Seek to 38:18'), findsOneWidget);
        expect(find.text('37:18'), findsOneWidget);
        expect(find.text('Resume'), findsOneWidget);
        expect(session.seeks, isEmpty);
        await _capture(tester, '$platform-seek-focused');
        await tester.sendKeyUpEvent(right);
        await tester.pumpAndSettle();
        expect(session.seeks, [const Duration(minutes: 38, seconds: 18)]);
        // Repeated individual presses accumulate even before the player replies.
        await press(left);
        await press(left);
        expect(session.seeks.last, const Duration(minutes: 37, seconds: 58));
        await sample(session.seeks.last);
        expect(find.text('37:58'), findsOneWidget);
        expect(find.textContaining('Seek to'), findsNothing);
        await press(LogicalKeyboardKey.arrowDown);
        await press(choose);
        expect(session.pauses, [true, false]);
        expect(find.text('Pause'), findsOneWidget);

        final track = tester.getRect(find.byKey(const ValueKey('seek-track')));
        await tester.tapAt(track.centerLeft + Offset(track.width * .75, 0));
        await tester.pumpAndSettle();
        const target = Duration(hours: 1, minutes: 30);
        expect(session.seeks.last, target);
        expect(find.text('Seek to 1:30:00'), findsOneWidget);
        expect(find.text('37:58'), findsOneWidget);
        await _capture(tester, '$platform-seek-target');
        await sample(target);
        await sample(target + const Duration(seconds: 2));
        expect(find.text('1:30:02'), findsOneWidget);
        expect(find.textContaining('Seek to'), findsNothing);
        await _capture(tester, '$platform-seek-playing');

        await sample(total - const Duration(seconds: 3));
        await press(right);
        expect(session.seeks.last, total);
        await sample(total);
        await sample(const Duration(seconds: 4));
        await press(left);
        expect(session.seeks.last, Duration.zero);
        await sample(Duration.zero);
        final count = session.seeks.length;
        await tester.sendKeyDownEvent(right);
        session.seekable = false;
        await sample(Duration.zero);
        await tester.sendKeyUpEvent(right);
        await tester.pumpAndSettle();
        unavailable();
        expect(session.seeks, hasLength(count));
        expect(session.pauses, [true, false]);
        expect(session.opens, 1);
        await press(LogicalKeyboardKey.escape);
        expect(find.text('Pause'), findsNothing);
        await press(LogicalKeyboardKey.escape);
        await closed;
      },
    );
    testWidgets(
      '$platform completion failures stay redacted and never advance',
      (tester) async {
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: const GcPage(
              title: 'Library',
              body: GcStatus(message: 'Ready'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final code in ['W602', 'W605', 'W600', 'E101', 'E102']) {
          final session = _Refusal(OnDemandPhase.ended);
          final closed = showOnDemand(
            tester.element(find.text('Ready')),
            WatchOnDemand(session),
            const OnDemandTarget(
              '42',
              'private-fixture',
              format: 'mp4',
              episode: (id: '2', title: 'Part', number: 1, season: 1),
            ),
            (_) => const GcStatus(message: 'No picture'),
            () => true,
            episodes: (
              recorded: (_) => switch (code) {
                'W602' => const EpisodeCheckpoint.failed(ProgressCause.busy),
                'W605' => const EpisodeCheckpoint.failed(ProgressCause.storage),
                'W600' => throw StateError('private-fixture'),
                'E101' => const EpisodeCheckpoint.stale(),
                _ => const EpisodeCheckpoint.recorded(),
              },
              following: (_) => null,
              advanced: (_) => fail('unexpected progression'),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('($code)'), findsOneWidget);
          expect(find.textContaining('private-fixture'), findsNothing);
          expect(find.text('Series complete.'), findsNothing);
          expect(find.text('Play now'), findsNothing);
          await tester.pump(const Duration(seconds: 12));
          expect(session.attempts, 1);
          await tester.tap(find.text('Back to episodes'));
          await tester.pumpAndSettle();
          await closed;
        }
      },
    );
    testWidgets(
      '$platform resume failures offer explicit recovery without repeating a refused request',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: const GcPage(
              title: 'Library',
              body: GcStatus(message: 'Ready'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final (problem, code) in const [
          (ResumeFailure(ResumeStep.read, ProgressCause.storage), 'W105'),
          (ResumeFailure(ResumeStep.open), 'W400'),
          (ResumeFailure(ResumeStep.restart, ProgressCause.busy), 'W502'),
          (ResumeFailure(ResumeStep.timeout), 'R102'),
          (ResumeFailure(ResumeStep.unavailable), 'R101'),
          (ResumeFailure(ResumeStep.rejected), 'R103'),
          (ResumeFailure(ResumeStep.ended), 'R104'),
          (ResumeFailure(ResumeStep.interrupted), 'R105'),
          (ResumeFailure(ResumeStep.unknown), 'R100'),
        ]) {
          final restart = problem.step == ResumeStep.restart;
          final session = _Refusal(OnDemandPhase.failed, problem);
          final closed = showOnDemand(
            tester.element(find.text('Ready')),
            WatchOnDemand(session),
            OnDemandTarget(
              '42',
              'private-fixture',
              format: 'mp4',
              episode: tv
                  ? (id: '2', title: 'Part', number: 1, season: 1)
                  : null,
            ),
            (_) => const GcStatus(message: 'No picture'),
            () => true,
            restart: restart,
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('($code)'), findsOneWidget);
          expect(find.textContaining('private-fixture'), findsNothing);
          expect(find.text('Retry').hitTestable(), findsOneWidget);
          expect(
            find.text('Start over'),
            restart ? findsNothing : findsOneWidget,
          );
          expect(session.starts, [restart]);
          if (problem.step == ResumeStep.timeout) {
            await _capture(tester, '$platform-resume');
          }
          final activate = tv
              ? LogicalKeyboardKey.select
              : LogicalKeyboardKey.enter;
          await tester.sendKeyEvent(activate);
          await tester.pumpAndSettle();
          expect(session.starts, [restart, restart]);
          if (!restart) {
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pumpAndSettle();
            await tester.sendKeyEvent(activate);
            await tester.pumpAndSettle();
            expect(session.starts, [false, false, true]);
          }
          await tester.tap(find.text('Exit playback'));
          await tester.pumpAndSettle();
          await closed;
        }
      },
    );
    testWidgets(
      '$platform a rejected range or server failure offers one access-checked action',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: const GcStatus(message: 'Ready'),
          ),
        );
        await tester.pumpAndSettle();
        for (final (operation, cause, code) in [
          (StreamOperation.resume, StreamCause.unsatisfiedRange, 'N6326'),
          (StreamOperation.open, StreamCause.server, 'N1313'),
          (StreamOperation.resume, StreamCause.server, 'N6313'),
          (StreamOperation.open, StreamCause.interrupted, 'N1324'),
          (StreamOperation.resume, StreamCause.interrupted, 'N6324'),
        ]) {
          final restart = cause == StreamCause.unsatisfiedRange;
          for (final relock in [false, true]) {
            final session = _Refusal(OnDemandPhase.refused)
              ..streamProblem = StreamProblem(
                operation,
                StreamStage.response,
                cause,
              );
            var allowed = true;
            final closed = showOnDemand(
              tester.element(find.text('Ready')),
              WatchOnDemand(session),
              OnDemandTarget(
                '42',
                'Fixture',
                format: 'mp4',
                episode: tv
                    ? (id: '2', title: 'Part', number: 1, season: 1)
                    : null,
              ),
              (_) => const GcStatus(message: 'No picture'),
              () => allowed,
            );
            await tester.pumpAndSettle();
            expect(find.textContaining('($code)'), findsOneWidget);
            expect(find.text(restart ? 'Retry' : 'Start over'), findsNothing);
            expect(
              find.text(restart ? 'Start over' : 'Retry').hitTestable(),
              findsOneWidget,
            );
            expect(session.starts, [false]);
            if (!relock)
              await _capture(
                tester,
                restart ? '$platform-unsatisfied' : '$platform-$code',
              );
            allowed = !relock;
            await tester.sendKeyEvent(
              tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
            );
            await tester.pumpAndSettle();
            expect(session.starts, [false, if (!relock) restart]);
            if (!relock) {
              await tester.tap(find.text('Exit playback'));
              await tester.pumpAndSettle();
            }
            await closed;
          }
        }
      },
    );
    testWidgets(
      '$platform resume opens the original selection again only on request',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: const GcStatus(message: 'Ready'),
          ),
        );
        await tester.pumpAndSettle();
        for (final (phase, cause, canRecover) in [
          (OnDemandPhase.redirectBlocked, StreamCause.missingRedirect, true),
          (OnDemandPhase.failed, StreamCause.representation, true),
          (OnDemandPhase.failed, StreamCause.missingValidator, true),
          (OnDemandPhase.refused, StreamCause.backoff, false),
          (OnDemandPhase.redirectBlocked, StreamCause.unsafe, false),
          (OnDemandPhase.redirectBlocked, StreamCause.address, false),
          (OnDemandPhase.redirectBlocked, StreamCause.tls, false),
          (OnDemandPhase.refused, StreamCause.rateLimit, false),
          (OnDemandPhase.refused, StreamCause.denied, false),
        ]) {
          final session = _Refusal(phase)
            ..streamProblem = StreamProblem(
              StreamOperation.resume,
              StreamStage.response,
              cause,
            );
          final closed = showOnDemand(
            tester.element(find.text('Ready')),
            WatchOnDemand(session),
            OnDemandTarget(
              '42',
              'private-fixture',
              format: 'mp4',
              episode: tv
                  ? (id: '2', title: 'Part', number: 1, season: 1)
                  : null,
            ),
            (_) => const GcStatus(message: 'No picture'),
            () => true,
          );
          await tester.pumpAndSettle();
          expect(session.starts, [false]);
          expect(
            find.textContaining('(${session.streamProblem!.code})'),
            findsOneWidget,
          );
          expect(find.textContaining('private-fixture'), findsNothing);
          for (final label in ['Retry', 'Start over']) {
            expect(
              find.text(label).hitTestable(),
              canRecover ? findsOneWidget : findsNothing,
            );
          }
          if (canRecover) {
            if (cause == StreamCause.missingRedirect) {
              await _capture(tester, '$platform-missing-location');
            }
            await tester.sendKeyEvent(
              tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
            );
            await tester.pumpAndSettle();
            expect(session.starts, [false, false]);
            await tester.tap(find.text('Start over'));
            await tester.pumpAndSettle();
            expect(session.starts, [false, false, true]);
          }
          await tester.tap(find.text('Exit playback'));
          await tester.pumpAndSettle();
          await closed;
        }
      },
    );
    testWidgets(
      '$platform on-demand failures focus Retry only for recoverable errors',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Library',
              body: GcButton(label: 'Play', onPressed: () {}),
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final entry in {
          OnDemandPhase.redirectBlocked: 'Guidecast couldn’t verify the stream address. Contact your provider. (N0001)',
          OnDemandPhase.rejected: 'Provider login rejected.',
          OnDemandPhase.refused:
              'This stream is unavailable. Check the library later. (N6312)',
          OnDemandPhase.denied: tv
              ? 'Access to this episode is restricted.'
              : 'Access to this movie is restricted.',
          OnDemandPhase.unsupported: 'Unsupported video format.',
          OnDemandPhase.videoConversion:
              'Video output failed (VIDEO-CONVERSION). Retry playback or exit.',
          OnDemandPhase.videoDraw:
              'Video output failed (VIDEO-DRAW). Retry playback or exit.',
          OnDemandPhase.subtitleTimeout:
              'Subtitle switch timed out. Retry playback or exit. (OS828)',
          OnDemandPhase.subtitleOff: 'Couldn’t turn off the previous subtitles. Retry playback or exit. (OS820)',
          OnDemandPhase.subtitleOffUnconfirmed: 'Couldn’t confirm subtitles are off. Retry playback or exit. (OS821)',
          OnDemandPhase.cancelled: 'Playback stopped.',
        }.entries) {
          final session = _Refusal(entry.key);
          if (entry.key == OnDemandPhase.refused) {
            session.streamProblem = const StreamProblem(
              StreamOperation.resume,
              StreamStage.response,
              StreamCause.unavailable,
            );
          }
          final closed = showOnDemand(
            tester.element(find.text('Play')),
            WatchOnDemand(session),
            OnDemandTarget(
              '42',
              'Fixture',
              format: 'mp4',
              episode: tv
                  ? (id: '2', title: 'Part', number: 1, season: 1)
                  : null,
            ),
            (_) => const GcStatus(message: 'No picture'),
            () => true,
          );
          await tester.pumpAndSettle();
          expect(find.text(entry.value), findsOneWidget);
          if (entry.key == OnDemandPhase.refused) {
            await _capture(tester, '$platform-unavailable');
          } else if (entry.key == OnDemandPhase.subtitleTimeout ||
              entry.key == OnDemandPhase.subtitleOff ||
              entry.key == OnDemandPhase.subtitleOffUnconfirmed) {
            await _capture(tester, '$platform-${entry.key.name}');
          }
          final recoverable = const {
            OnDemandPhase.videoDraw,
            OnDemandPhase.videoConversion,
            OnDemandPhase.subtitleOff,
            OnDemandPhase.subtitleOffUnconfirmed,
            OnDemandPhase.subtitleTimeout,
          }.contains(entry.key);
          expect(
            find.text('Retry'),
            recoverable ? findsOneWidget : findsNothing,
          );
          expect(session.attempts, 1);
          expect(find.text('Replay'), findsNothing);
          expect(find.text('Exit playback'), findsOneWidget);
          await tester.sendKeyEvent(
            tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
          );
          await tester.pumpAndSettle();
          if (recoverable) {
            expect(session.attempts, 2);
            await tester.tap(find.text('Exit playback'));
            await tester.pumpAndSettle();
          }
          await closed;
          expect(find.text('Play'), findsOneWidget);
          expect(session.attempts, recoverable ? 2 : 1);
        }
      },
    );
  }
}
