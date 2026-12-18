import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_presentation/playback_presentation.dart';

final class _Refusal implements OnDemandSession {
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
    position: const Duration(seconds: 12),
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

      await press(activate);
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
      final directory = Platform.environment['GUIDECAST_EVIDENCE'];
      if (directory != null) {
        final shot = captureImage(tester.element(find.byType(GcApp)));
        await tester.runAsync(() async {
          final image = await shot;
          final bytes = await image.toByteData();
          image.dispose();
          await File('$directory/$platform-timing.rgba')
              .writeAsBytes(bytes!.buffer.asUint8List());
        });
      }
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
      expect(session.attempts, 1);
      expect(tester.element(find.text('Picture')), same(picture));
      await back();
      await back();
      await closed;
    });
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
          final directory = Platform.environment['GUIDECAST_EVIDENCE'];
          if (directory != null && problem.step == ResumeStep.timeout) {
            final shot = captureImage(tester.element(find.byType(GcApp)));
            await tester.runAsync(() async {
              final image = await shot;
              final bytes = await image.toByteData();
              image.dispose();
              await File('$directory/$platform-resume.rgba')
                  .writeAsBytes(bytes!.buffer.asUint8List());
            });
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
          OnDemandPhase.redirectBlocked: 'Playback blocked by security policy.',
          OnDemandPhase.rejected: 'Provider login rejected.',
          OnDemandPhase.refused: 'Server refused playback.',
          OnDemandPhase.denied: tv
              ? 'Access to this episode is restricted.'
              : 'Access to this movie is restricted.',
          OnDemandPhase.unsupported: 'Unsupported video format.',
          OnDemandPhase.videoDraw:
              'Video output failed (VIDEO-DRAW). Retry playback or exit.',
          OnDemandPhase.subtitleTimeout:
              'Subtitle switch timed out. Retry playback or exit. (OS828)',
          OnDemandPhase.subtitleOff: 'Couldn’t turn off the previous subtitles. Retry playback or exit. (OS820)',
          OnDemandPhase.subtitleOffUnconfirmed: 'Couldn’t confirm subtitles are off. Retry playback or exit. (OS821)',
          OnDemandPhase.cancelled: 'Playback stopped.',
        }.entries) {
          final session = _Refusal(entry.key);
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
          final directory = Platform.environment['GUIDECAST_EVIDENCE'];
          if (directory != null &&
              (entry.key == OnDemandPhase.subtitleTimeout ||
                  entry.key == OnDemandPhase.subtitleOff ||
                  entry.key == OnDemandPhase.subtitleOffUnconfirmed)) {
            final shot = captureImage(tester.element(find.byType(GcApp)));
            await tester.runAsync(() async {
              final image = await shot;
              final bytes = await image.toByteData();
              image.dispose();
              await File('$directory/$platform-${entry.key.name}.rgba')
                  .writeAsBytes(bytes!.buffer.asUint8List());
            });
          }
          final recoverable = const {
            OnDemandPhase.videoDraw,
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
