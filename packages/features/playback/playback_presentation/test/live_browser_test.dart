import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, FocusNode, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_presentation/playback_presentation.dart';

final class _Feed
    implements
        LiveTransport,
        VideoFailureSource,
        AudioFocusFailureSource,
        StreamFailureSource {
  @override
  StreamProblem? streamProblem;
  @override
  AudioFocusProblem? audioFocusProblem;
  @override
  VideoProblem? videoProblem;
  @override
  TrackResult selectTrack(PlaybackTrack choice) =>
      fail('unexpected track selection');
  @override
  PlaybackInformation? information;
  @override
  LiveIncompatibility? incompatibility;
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
    streamProblem = null;
    if (active) current.close();
    active = false;
  }
}

final class _Directory implements ChannelDirectory {
  final ids = ['41', '42', '43'];
  final start = DateTime.utc(2026);
  @override
  LiveChannel? adjacent(String id, {required bool forward}) {
    final rows = ids;
    final index = rows.indexOf(id);
    final next = forward
        ? index + 1
        : index < 0
        ? rows.length - 1
        : index - 1;
    return next < 0 || next >= rows.length ? null : accessible(rows[next]);
  }

  @override
  LiveChannel? inGroup(String id) => ids.contains(id) ? accessible(id) : null;

  @override
  LiveChannel? accessible(String id) =>
      ids.contains(id) ? LiveChannel(id, label: 'Station $id') : null;
  @override
  ChannelProgrammes programmes(String id) => (
    current: 'Current $id',
    next: 'Following $id',
    start: start,
    end: start.add(const Duration(hours: 1)),
  );
}

final class _Picture implements GcVideoComposer {
  final shapes = <GcPictureShape>[];

  @override
  void compose(GcPictureShape shape) => shapes.add(shape);

  @override
  void Function(double?) get positionCaptions => (_) {};

  @override
  Stream<({Uint8List? rgba, int? textureId, int columns, int rows})?>
  get frames => const Stream.empty();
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
    testWidgets(
      'audio and subtitles retain one picture and reject stale taps on $tv',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final aspect = PlaybackAspect();
        addTearDown(aspect.close);
        final selections = <PlaybackTrack>[];
        var result = TrackResult.accepted;
        Future<void> show(int generation, List<PlaybackTrack> tracks) async {
          await tester.pumpWidget(
            GcApp(
              tv: tv,
              home: AspectPlayback(
                aspect: aspect,
                surface: (_) => const GcStatus(message: 'Picture'),
                information: PlaybackInformation(
                  generation,
                  'Channel',
                  tracks: tracks,
                ),
                controls: (_) => [],
                selectTrack: (choice) {
                  if (result == TrackResult.accepted) selections.add(choice);
                  return result;
                },
                exit: () => fail('Playback exited'),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        final select = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        bool focused(String text) {
          final context = FocusManager.instance.primaryFocus?.context;
          return context != null &&
              find
                  .descendant(
                    of: find.byWidget(context.widget),
                    matching: find.text(text),
                  )
                  .evaluate()
                  .isNotEmpty;
        }

        final tracks = [
          const PlaybackTrack(
            'Audio 1 · English',
            subtitle: false,
            selected: true,
          ),
          const PlaybackTrack(
            'Audio 2 · French',
            subtitle: false,
            selected: false,
          ),
          const PlaybackTrack('Subtitles off', subtitle: true, selected: true),
          const PlaybackTrack('Subtitle 1', subtitle: true, selected: false),
        ];
        await show(1, tracks);
        final picture = tester.element(find.text('Picture'));
        await key(select);
        expect(focused('Aspect ratio · Auto'), isTrue);
        await key(select);
        await key(LogicalKeyboardKey.arrowRight);
        await key(select);
        expect(focused('Aspect ratio · 16:9'), isTrue);
        await key(LogicalKeyboardKey.arrowRight);
        expect(focused('Audio and subtitles'), isTrue);
        await key(select);
        expect(focused(tracks.first.label), isTrue);
        for (final choice in tracks) {
          final button = tester.widget<GcButton>(
            find.ancestor(
              of: find.text(choice.label),
              matching: find.byType(GcButton),
            ),
          );
          expect(button.selected, choice.selected);
        }
        await tester.pump(GcVideoSlot.inactivity);
        expect(find.text('Subtitles off'), findsOneWidget);
        Future<void> captureSelector(String suffix) async {
          final evidence = Platform.environment['GUIDECAST_EVIDENCE'];
          if (evidence == null) return;
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final data = await image.toByteData();
            image.dispose();
            final name = tv ? 'tv' : 'desktop';
            await File('$evidence/$name-selector$suffix.rgba')
                .writeAsBytes(data!.buffer.asUint8List());
          });
        }

        await captureSelector('');
        await key(LogicalKeyboardKey.arrowRight);
        expect(focused(tracks[1].label), isTrue);
        await key(select);
        expect(selections, [tracks[1]]);
        expect(find.text('Exit playback'), findsNothing);
        expect(
          tester
              .widget<GcVideoSlot>(find.byType(GcVideoSlot))
              .focusNode!
              .hasPrimaryFocus,
          isTrue,
        );
        expect(aspect.state, GcPictureShape.wide);
        await key(select);
        await key(LogicalKeyboardKey.arrowRight);
        await key(select);
        for (final (error, message) in [
          (
            TrackResult.stale,
            'Tracks changed. Choose from the current list. (TRACK-101)',
          ),
          (
            TrackResult.denied,
            'Access changed. Return to the library to check access. (TRACK-102)',
          ),
          (
            TrackResult.unsupported,
            'Track unavailable. Choose another track. (TRACK-107)',
          ),
          (
            TrackResult.focusNative,
            'The TV could not request audio focus. Restart Guidecast and retry. (TRACK-132)',
          ),
          (
            TrackResult.focusCleanupPending,
            'Previous audio is stopping. Wait a moment and retry. (TRACK-136)',
          ),
          (
            TrackResult.focusCleanupFailed,
            'Previous audio could not stop. Restart Guidecast. (TRACK-137)',
          ),
          (
            TrackResult.unknown,
            'Cannot change track. Keep the current selection or choose another. (TRACK-199)',
          ),
        ]) {
          result = error;
          await tester.tap(find.text('Subtitle 1'));
          await tester.pumpAndSettle();
          expect(find.text(message), findsOneWidget);
          if (error == TrackResult.focusCleanupPending ||
              error == TrackResult.focusCleanupFailed) {
            await captureSelector('-${error.code}');
          }
          expect(focused(tracks.first.label), isTrue);
          expect(selections, [tracks[1]]);
          expect(tester.element(find.text('Picture')), same(picture));
        }
        result = TrackResult.accepted;
        await key(LogicalKeyboardKey.escape);
        expect(focused('Audio and subtitles'), isTrue);
        await key(select);
        final held = await tester.startGesture(
          tester.getCenter(find.text('Subtitle 1')),
        );
        await show(2, [tracks.first]);
        await held.up();
        await tester.pumpAndSettle();
        expect(selections, [tracks[1]]);
        expect(find.text('Subtitle 1'), findsNothing);
        await key(select);
        await key(LogicalKeyboardKey.arrowRight);
        await key(select);
        expect(find.text('No embedded subtitles'), findsOneWidget);
        await show(2, []);
        expect(find.text('No embedded audio'), findsOneWidget);
        expect(focused('Done'), isTrue);
        await key(select);
        expect(focused('Audio and subtitles'), isTrue);
        expect(tester.element(find.text('Picture')), same(picture));
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Done')));
      },
    );
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform switches retain the session, successful history and two-stage Back',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final feed = _Feed();
        final directory = _Directory();
        final session = PlaybackSession(feed);
        addTearDown(session.dispose);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Guide',
              body: LiveBrowser(
                session: session,
                directory: directory,
                now: () => directory.start.add(const Duration(minutes: 15)),
                surface: (_) => const GcStatus(message: 'Synthetic picture'),
                channels: (play, preview) => GcSectionsList(
                  children: [
                    GcButton(
                      label: 'Tune',
                      onPressed: () => play('41', 'Station 41'),
                    ),
                    if (preview != null)
                      GcVideoSlot(
                        surface: preview,
                        label: 'Preview',
                        onPressed: () => play(session.channelId!, 'Active'),
                      ),
                  ],
                ),
                openSettings: () => fail('Unexpected settings'),
              ),
            ),
          ),
        );
        Future<void> tap(String label) async {
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }

        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Future<void> picture(String id) async {
          feed.information = PlaybackInformation(
            feed.calls.length,
            'Station $id',
          );
          feed.current.add(LiveEvent.playing);
          await tester.pumpAndSettle();
        }

        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        await tap('Tune');
        await picture('41');
        await tap('Tune');
        expect(find.textContaining('Current 41'), findsOneWidget);
        await key(choose);
        expect(find.text('Previous channel'), findsNothing);
        await tap('Channel down');
        await tester.pump(ChannelSwitching.settle);
        await tester.pumpAndSettle();
        expect(feed.calls, ['41', '42']);
        await picture('42');
        expect(find.textContaining('Current 42'), findsOneWidget);
        expect(find.textContaining('25%'), findsOneWidget);
        expect(find.textContaining('Following 42'), findsOneWidget);
        expect(find.textContaining('Current 41'), findsNothing);
        final path = Platform.environment['GUIDECAST_EVIDENCE'];
        if (path != null) {
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = await image.toByteData();
            image.dispose();
            await File('$path/$platform-switch.rgba')
                .writeAsBytes(bytes!.buffer.asUint8List());
          });
        }
        await tester.pump(GcVideoSlot.inactivity);
        await tester.pumpAndSettle();
        expect(find.textContaining('Current 42'), findsNothing);
        await key(choose);
        await tap('Channel down');
        await tester.pump(ChannelSwitching.settle);
        await tester.pumpAndSettle();
        expect(feed.calls, ['41', '42', '43']);
        feed.current.add(LiveEvent.failed);
        await tester.pumpAndSettle();
        await tap('Previous channel');
        expect(feed.calls, ['41', '42', '43', '41']);
        feed.current.add(LiveEvent.failed);
        await tester.pumpAndSettle();
        await tap('Previous channel');
        expect(feed.calls.last, '42');
        await picture('42');
        await key(LogicalKeyboardKey.escape);
        await key(LogicalKeyboardKey.arrowUp);
        await tester.pump(ChannelSwitching.settle);
        await tester.pumpAndSettle();
        expect(feed.calls.last, '41');
        expect(find.text('Channel down').hitTestable(), findsOneWidget);
        await key(LogicalKeyboardKey.arrowDown);
        await tester.pump(ChannelSwitching.settle);
        await tester.pumpAndSettle();
        expect(feed.calls.last, '42');
        feed.current.add(LiveEvent.buffering);
        await tester.pumpAndSettle();
        await tap('Channel down');
        await tester.pump(ChannelSwitching.settle);
        await tester.pumpAndSettle();
        expect(feed.calls.last, '43');
        final before = List.of(feed.calls);
        final held = await tester.startGesture(
          tester.getCenter(find.text('Channel up')),
        );
        feed.current.add(LiveEvent.failed);
        await tester.pumpAndSettle();
        await held.up();
        await tester.pump(ChannelSwitching.settle);
        await tester.pumpAndSettle();
        expect(feed.calls, before);
        expect(find.text('Retry'), findsOneWidget);
        await tap('Previous channel');
        expect(feed.calls.last, '41');
        await picture('41');
        await key(LogicalKeyboardKey.escape);
        expect(find.textContaining('Current 41'), findsNothing);
        expect(find.text('Tune').hitTestable(), findsNothing);
        await key(LogicalKeyboardKey.escape);
        expect(find.text('Tune').hitTestable(), findsOneWidget);
        expect(feed.active, isTrue);
        expect(feed.calls, [
          '41',
          '42',
          '43',
          '41',
          '42',
          '41',
          '42',
          '43',
          '41',
        ]);
      },
    );

    for (final (problem, code) in [
      (VideoProblem.videoDraw, 'VIDEO-DRAW'),
      (VideoProblem.videoConversion, 'VIDEO-CONVERSION'),
    ])
      testWidgets(
        '$platform display failure $code offers a manual retry and clears on recovery',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = tv
              ? const Size(1280, 720)
              : const Size(1024, 768);
          addTearDown(tester.view.reset);
          final feed = _Feed();
          final session = PlaybackSession(feed);
          addTearDown(session.dispose);
          await tester.pumpWidget(
            GcApp(
              tv: tv,
              home: LiveBrowser(
                session: session,
                surface: (_) => const GcStatus(message: 'Test signal'),
                channels: (play, preview) => GcButton(
                  label: 'Channel',
                  onPressed: () => play('41', 'Channel'),
                ),
                openSettings: () => fail('Unexpected account route'),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Channel'));
          feed.videoProblem = problem;
          feed.current.add(LiveEvent.failed);
          await tester.pumpAndSettle();
          expect(feed.calls, ['41']);
          expect(find.textContaining(code), findsOneWidget);
          expect(find.text('Retry'), findsOneWidget);
          expect(find.text('Exit playback'), findsOneWidget);
          await tester.sendKeyEvent(
            tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
          );
          await tester.pumpAndSettle();
          expect(feed.calls, ['41', '41']);
          expect(find.textContaining(code), findsNothing);
        },
      );
    testWidgets('$platform audio focus failure requires an explicit retry', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final feed = _Feed();
      final session = PlaybackSession(feed);
      addTearDown(session.dispose);
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: LiveBrowser(
            session: session,
            surface: (_) => const GcStatus(message: 'Test signal'),
            channels: (play, preview) => GcButton(
              label: 'Channel',
              onPressed: () => play('41', 'Channel'),
            ),
            openSettings: () => fail('Unexpected account route'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Channel'));
      feed.audioFocusProblem = AudioFocusProblem.denied;
      feed.current.add(LiveEvent.failed);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 20));
      expect(feed.calls, ['41']);
      expect(
        find.text(
          'Audio focus denied. Stop other audio and retry. (FOCUS-DENIED)',
        ),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Exit playback'), findsOneWidget);
      final directory = Platform.environment['GUIDECAST_EVIDENCE'];
      if (directory != null) {
        final shot = captureImage(tester.element(find.byType(GcApp)));
        await tester.runAsync(() async {
          final image = await shot;
          final bytes = await image.toByteData();
          image.dispose();
          await File('$directory/$platform-focus-denied.rgba')
              .writeAsBytes(bytes!.buffer.asUint8List());
        });
      }
      await tester.sendKeyEvent(
        tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
      );
      await tester.pumpAndSettle();
      expect(feed.calls, ['41', '41']);
      expect(find.textContaining('FOCUS-'), findsNothing);
      feed.audioFocusProblem = AudioFocusProblem.cleanupPending;
      feed.current.add(LiveEvent.failed);
      await tester.pumpAndSettle();
      expect(find.textContaining('FOCUS-CLOSING'), findsOneWidget);
      await tester.sendKeyEvent(
        tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
      );
      await tester.pumpAndSettle();
      expect(feed.calls, ['41', '41', '41']);
      feed.audioFocusProblem = AudioFocusProblem.cleanupFailed;
      feed.current.add(LiveEvent.failed);
      await tester.pumpAndSettle();
      expect(find.textContaining('FOCUS-RELEASE'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      await tester.sendKeyEvent(
        tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
      );
      await tester.pumpAndSettle();
      expect(find.text('Channel'), findsOneWidget);
      expect(feed.calls, ['41', '41', '41']);
      for (final problem in [
        AudioFocusProblem.playerRelease,
        AudioFocusProblem.focusRelease,
        AudioFocusProblem.playerFocusRelease,
        AudioFocusProblem.textureRelease,
        AudioFocusProblem.playerTextureRelease,
        AudioFocusProblem.textureFocusRelease,
        AudioFocusProblem.allRelease,
      ]) {
        await tester.tap(find.text('Channel'));
        await tester.pumpAndSettle();
        final attempts = feed.calls.length;
        feed.audioFocusProblem = problem;
        feed.current.add(LiveEvent.failed);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Restart Guidecast. (${problem.code})'),
          findsOneWidget,
        );
        expect(find.text('Retry'), findsNothing);
        expect(find.text('Exit playback'), findsOneWidget);
        if (problem == AudioFocusProblem.textureRelease) {
          expect(find.textContaining('audio'), findsNothing);
          expect(find.textContaining('video surface'), findsOneWidget);
        }
        if (directory != null &&
            (problem == AudioFocusProblem.textureRelease ||
                problem == AudioFocusProblem.allRelease)) {
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = await image.toByteData();
            image.dispose();
            await File('$directory/$platform-live-${problem.name}.rgba')
                .writeAsBytes(bytes!.buffer.asUint8List());
          });
        }
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pumpAndSettle();
        expect(find.text('Channel'), findsOneWidget);
        expect(feed.calls, hasLength(attempts));
      }
    });
    testWidgets(
      '$platform stop before the first full-screen frame restores the guide',
      (tester) async {
        final feed = _Feed();
        final session = PlaybackSession(feed);
        addTearDown(session.dispose);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Live TV',
              body: LiveBrowser(
                session: session,
                surface: (_) => const GcStatus(message: 'Test signal'),
                channels: (play, preview) => GcButton(
                  label: 'Harbour TV',
                  onPressed: () => play('41', 'Harbour TV'),
                ),
                openSettings: () => fail('Unexpected account route'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Harbour TV'));
        await tester.pumpAndSettle();
        expect(feed.active, isTrue);
        await tester.tap(find.text('Harbour TV'));
        session.stop();
        await tester.pumpAndSettle();
        expect(find.byType(PlaybackOverlay), findsNothing);
        expect(find.text('Playback stopped.'), findsNothing);
        expect(find.text('Harbour TV').hitTestable(), findsOneWidget);
        expect(feed.calls, ['41']);
        expect(feed.active, isFalse);
      },
    );
    testWidgets(
      '$platform live shape follows one tune through preview and reconnect',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final feed = _Feed();
        final session = PlaybackSession(feed);
        addTearDown(session.dispose);
        final picture = _Picture();
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Live TV',
              body: LiveBrowser(
                session: session,
                surface: (_) => GcVideoPicture(feed: picture),
                channels: (play, preview) => GcSectionsList(
                  children: [
                    for (final id in ['41', '42'])
                      GcButton(
                        label: 'Station $id',
                        onPressed: () => play(id, 'Station $id'),
                      ),
                    if (preview != null)
                      GcVideoSlot(
                        surface: preview,
                        label: 'Live preview',
                        onPressed: () => fail('Unexpected preview activation'),
                      ),
                  ],
                ),
                openSettings: () => fail('Unexpected account route'),
              ),
            ),
          ),
        );
        Future<void> tune(String id) async {
          await tester.tap(find.text('Station $id'));
          await tester.pumpAndSettle();
        }

        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        await tune('41');
        feed.current.add(LiveEvent.playing);
        await tester.pumpAndSettle();
        expect(picture.shapes.last, GcPictureShape.automatic);
        await tune('41');
        expect(find.byType(AspectPlayback), findsOneWidget);
        await press(choose);
        await press(choose);
        expect(find.text('Auto'), findsOneWidget);
        await press(LogicalKeyboardKey.arrowRight);
        await press(choose);
        expect(find.text('Aspect ratio · 16:9'), findsOneWidget);
        expect(picture.shapes.last, GcPictureShape.wide);
        await press(LogicalKeyboardKey.escape);
        await press(LogicalKeyboardKey.escape);
        expect(find.byType(AspectPlayback), findsNothing);
        expect(find.byType(GcVideoPicture), findsOneWidget);
        expect(picture.shapes.last, GcPictureShape.wide);
        expect(feed.calls, ['41']);

        feed.current.add(LiveEvent.interrupted);
        await tester.pumpAndSettle();
        expect(find.text('Reconnecting…'), findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
        feed.current.add(LiveEvent.playing);
        await tester.pumpAndSettle();
        expect(picture.shapes.last, GcPictureShape.wide);
        await tune('41');
        await press(choose);
        expect(find.text('Aspect ratio · 16:9'), findsOneWidget);
        await press(LogicalKeyboardKey.escape);
        await press(LogicalKeyboardKey.escape);
        await tune('42');
        feed.current.add(LiveEvent.playing);
        await tester.pumpAndSettle();
        expect(picture.shapes.last, GcPictureShape.automatic);
        await tune('42');
        await press(choose);
        expect(find.text('Aspect ratio · Auto'), findsOneWidget);
        expect(feed.calls, ['41', '41', '42']);
        await press(LogicalKeyboardKey.escape);
        await press(LogicalKeyboardKey.escape);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        expect(feed.active, isFalse);
      },
    );
    testWidgets(
      '$platform initial refusal focuses the only exit without traversal',
      (tester) async {
        var exits = 0;
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: PlaybackOverlay(
              terminal: true,
              message: 'Stream refused.',
              surface: (_) => const GcStatus(message: 'No picture'),
              controls: (_) => [],
              exit: () => exits++,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Exit playback'), findsOneWidget);
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pumpAndSettle();
        expect(exits, 1);
      },
    );
    testWidgets(
      '$platform channel, tune, stall, retry, back and account recovery',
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
            home: GcBack(
              onBack: session.stop,
              child: GcPage(
                title: 'Live TV',
                body: LiveBrowser(
                  session: session,
                  surface: (_) => const GcStatus(message: 'Test signal'),
                  channels: (play, preview) => GcSectionsList(
                    children: [
                      GcButton(
                        label: 'Back',
                        focusNode: back,
                        autofocus: true,
                        onPressed: () {},
                      ),
                      GcButton(
                        label: 'Harbour TV',
                        onPressed: () => play('41', 'Harbour TV'),
                      ),
                      if (preview != null)
                        GcVideoSlot(
                          surface: preview,
                          label: 'Live preview',
                          onPressed: () => play('41', 'Harbour TV'),
                        ),
                    ],
                  ),
                  openSettings: () => settings = true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await key(LogicalKeyboardKey.arrowDown);
        await capture('group');
        expect(feed.calls, isEmpty);
        await key(choose);
        expect(feed.calls, ['41']);
        expect(find.text('Connecting to channel…'), findsOneWidget);
        expect(find.text('Exit playback'), findsNothing);
        await key(choose);
        expect(feed.calls, ['41']);
        expect(find.text('Connecting to channel…'), findsOneWidget);
        bool playing() => tester
            .widget<GcPlaybackInput>(find.byType(GcPlaybackInput))
            .fullScreenPlaying;
        expect(playing(), isFalse);
        expect(find.text('Exit playback'), findsOneWidget);
        feed.current.add(LiveEvent.playing);
        await tester.pumpAndSettle();
        expect(find.text('Test signal'), findsOneWidget);
        expect(find.text('Connecting to channel…'), findsNothing);
        await key(choose);
        expect(find.text('Exit playback'), findsOneWidget);
        await key(LogicalKeyboardKey.escape);
        expect(feed.active, isTrue);
        expect(find.text('Exit playback'), findsNothing);
        await capture('playing');
        expect(playing(), isTrue);
        feed.current.add(LiveEvent.buffering);
        await tester.pumpAndSettle();
        expect(find.text('Reconnecting…'), findsOneWidget);
        expect(playing(), isFalse);
        feed.current.add(LiveEvent.failed);
        await tester.pumpAndSettle();
        await capture('retry');
        expect(playing(), isFalse);
        await key(choose);
        expect(feed.calls, ['41', '41']);
        await key(LogicalKeyboardKey.escape);
        expect(feed.active, isTrue);
        expect(feed.calls, ['41', '41']);
        expect(find.text('Connecting to channel…'), findsOneWidget);
        feed.current.add(LiveEvent.playing);
        await tester.pumpAndSettle();
        expect(find.text('Test signal'), findsOneWidget);
        expect(find.text('Harbour TV'), findsOneWidget);
        expect(find.byType(GcPlaybackInput), findsNothing);
        await key(LogicalKeyboardKey.escape);
        expect(feed.active, isFalse);
        for (final (operation, cause, code) in [
          (StreamOperation.open, StreamCause.missingRedirect, 'N1303'),
          (StreamOperation.open, StreamCause.emptyRedirect, 'N1304'),
          (StreamOperation.refresh, StreamCause.missingRedirect, 'N2303'),
          (StreamOperation.refresh, StreamCause.emptyRedirect, 'N2304'),
        ]) {
          await tester.tap(find.text('Harbour TV'));
          await tester.pumpAndSettle();
          if (operation == StreamOperation.refresh) {
            feed.current.add(LiveEvent.playing);
            await tester.pumpAndSettle();
          }
          final attempts = feed.calls.length;
          feed.streamProblem = StreamProblem(
            operation,
            StreamStage.response,
            cause,
          );
          feed.current.add(LiveEvent.redirectBlocked);
          await tester.pumpAndSettle();
          expect(feed.active, isFalse);
          expect(feed.calls, hasLength(attempts));
          expect(find.textContaining('($code)'), findsOneWidget);
          expect(find.text('Retry').hitTestable(), findsOneWidget);
          final directory = Platform.environment['GUIDECAST_EVIDENCE'];
          if (directory != null) {
            final shot = captureImage(tester.element(find.byType(GcApp)));
            await tester.runAsync(() async {
              final image = await shot;
              final bytes = await image.toByteData();
              image.dispose();
              await File('$directory/$platform-live-$code.rgba')
                  .writeAsBytes(bytes!.buffer.asUint8List());
            });
          }
          await key(choose);
          expect(feed.calls, hasLength(attempts + 1));
          expect(feed.calls.last, '41');
          expect(find.textContaining('($code)'), findsNothing);
          feed.streamProblem = const StreamProblem(
            StreamOperation.open,
            StreamStage.response,
            StreamCause.denied,
          );
          feed.current.add(LiveEvent.blocked);
          await tester.pumpAndSettle();
          expect(find.textContaining('(N1311)'), findsOneWidget);
          expect(find.text('Retry'), findsNothing);
          await key(choose);
          expect(feed.active, isFalse);
          expect(feed.calls, hasLength(attempts + 1));
        }
        for (final refusal in {
          LiveEvent.redirectBlocked: 'Guidecast couldn’t verify the new stream address. Contact your provider. (N0001)',
          LiveEvent.providerLimit:
              'The server is limiting requests. Try again later. (N2310)',
        }.entries) {
          await tester.tap(find.text('Harbour TV'));
          await tester.pumpAndSettle();
          feed.streamProblem = refusal.key == LiveEvent.providerLimit
              ? const StreamProblem(
                  StreamOperation.refresh,
                  StreamStage.response,
                  StreamCause.rateLimit,
                )
              : null;
          feed.current.add(refusal.key);
          await tester.pumpAndSettle();
          expect(find.text(refusal.value), findsOneWidget);
          expect(find.text('Retry'), findsNothing);
          expect(feed.active, isFalse);
          await key(choose);
          expect(find.text('Exit playback'), findsNothing);
        }
        await tester.tap(find.text('Harbour TV'));
        await tester.pumpAndSettle();
        feed.current.add(LiveEvent.rejected);
        await tester.pumpAndSettle();
        expect(find.text('Retry'), findsNothing);
        await tester.tap(find.text('Account settings'));
        await tester.pumpAndSettle();
        expect(settings, isTrue);
        expect(feed.active, isFalse);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      },
    );
  }
}
