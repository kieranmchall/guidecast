import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show GlobalKey, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/surface.dart';

import 'fixtures.dart';

class _FixtureBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _FixtureBinding();
  final fixtures = Fixtures();
  setUpAll(() async {
    await fixtures.start();
    final font = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    );
    await (FontLoader(
      'Roboto',
    )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
  });
  tearDownAll(fixtures.close);

  for (final format in [StreamFormat.mp4, StreamFormat.mkv]) {
    for (final tv in [false, true]) {
      final layout = tv ? 'tv' : 'desktop';
      testWidgets(
        '$layout ${format.name} keeps the same decoded picture and audio through expansion',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = tv
              ? const Size(1280, 720)
              : const Size(1024, 768);
          addTearDown(tester.view.reset);
          final player = createMpvPlayer(fixtures.policy, silent: true);
          addTearDown(player.dispose);
          final events = <PlayerEvent>[];
          final subscription = player.events.listen(events.add);
          addTearDown(subscription.cancel);
          final surface = mpvSurface(player);
          final slot = GlobalKey();
          var actions = 0;
          var opens = 0;
          final source = fixtures.source('/movie.${format.name}', format);
          final id = await tester.runAsync(
            () => player.open(MediaKind.onDemand, (tune) {
              opens++;
              return source(tune);
            }),
          );
          expect(id, isNotNull);
          await tester.runAsync(() async {
            final selected = player.events.firstWhere(
              (e) => e is TracksChanged && e.subtitle == 1,
            );
            player.select(TrackKind.subtitle, 1);
            await selected.timeout(const Duration(seconds: 5));
          });
          final video = events.whereType<VideoChanged>().last.video;
          // Enabling a subtitle track can itself prime the demuxer on MKV.
          // Start measuring transitions once that operation has settled.
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 400));
          });
          final initial = events
              .whereType<PhaseChanged>()
              .map((e) => e.phase)
              .toList();
          expect(initial.first, PlaybackPhase.opening);
          expect(initial.last, PlaybackPhase.playing);
          expect(
            initial.skip(1),
            everyElement(
              isIn([PlaybackPhase.playing, PlaybackPhase.buffering]),
            ),
          );
          final positions = <Duration>[];
          final snapshots = <Uint8List>[];
          for (final step in ['preview', 'full', 'return']) {
            final full = step == 'full';
            final picture = GcVideoSlot(
              key: slot,
              surface: surface,
              label: 'Channel preview',
              information: full
                  ? (
                      title: 'Synthetic film',
                      format:
                          '${video.codec!.label} · ${video.width} × ${video.height} · ${video.fps} fps',
                    )
                  : null,
              onPressed: () => actions++,
              fullScreen: full,
              controls: full
                  ? GcTransportBar(
                      actions: [
                        GcButton(
                          label: 'Pause',
                          onPressed: () => player.pause(true),
                        ),
                        GcButton(
                          label: 'Back 10 seconds',
                          onPressed: () => player.seek(Duration.zero),
                        ),
                        GcButton(
                          label: 'Forward 10 seconds',
                          onPressed: () =>
                              player.seek(const Duration(seconds: 10)),
                        ),
                        GcButton(
                          label: 'Exit playback',
                          kind: GcButtonKind.secondary,
                          onPressed: player.stop,
                        ),
                      ],
                    )
                  : null,
            );
            await tester.pumpWidget(
              GcApp(
                tv: tv,
                home: full
                    ? picture
                    : GcPage(title: 'Channel preview', body: picture),
              ),
            );
            if (step == 'preview') {
              await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            }
            await tester.pump();
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 400)),
            );
            await tester.pump(const Duration(milliseconds: 500));
            await tester.pump();
            await tester.sendKeyEvent(
              tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
            );
            await tester.pump();
            expect(actions, positions.length + 1);
            expect(find.byType(GcVideoPicture), findsOneWidget);
            final bounds = tester.getRect(find.byType(GcVideoPicture));
            final margin = full ? 0 : (tv ? 48 : 24);
            expect(bounds.top, greaterThanOrEqualTo(margin));
            expect(
              bounds.bottom,
              lessThanOrEqualTo(tester.view.physicalSize.height - margin),
            );
            if (full) {
              expect(bounds.size, tester.view.physicalSize);
              expect(find.textContaining('MPEG-4 · 384 × 216'), findsOneWidget);
            }
            positions.add(events.whereType<PositionChanged>().last.position);
            final shot = captureImage(tester.element(find.byType(GcApp)));
            await tester.runAsync(() async {
              final image = await shot;
              final data = (await image.toByteData())!.buffer.asUint8List();
              image.dispose();
              snapshots.add(data);
              final directory = Platform.environment['GUIDECAST_EVIDENCE'];
              if (directory != null) {
                await File(
                  '$directory/$layout-$step${format == StreamFormat.mp4 ? '' : '-mkv'}.rgba',
                ).writeAsBytes(data);
              }
            });
            // The synthetic colour bars have strong red and green regions.
            final bytes = snapshots.last;
            var colourful = 0;
            for (var i = 0; i < bytes.length; i += 4) {
              if ((bytes[i] - bytes[i + 1]).abs() > 120) colourful++;
            }
            expect(colourful, greaterThan(bytes.length ~/ 40));
          }
          expect(snapshots.first, isNot(equals(snapshots.last)));
          expect(positions[1], greaterThan(positions[0]));
          expect(positions[2], greaterThan(positions[1]));
          expect(opens, 1);
          expect(events.whereType<TracksChanged>().last.subtitle, 1);
          expect(events.whereType<VideoChanged>().map((e) => e.video).toSet(), {
            video,
          });
          expect(events.every((event) => event.generation == id), isTrue);
          expect(events.whereType<PhaseChanged>().map((e) => e.phase), initial);
          expect(
            events.whereType<TracksChanged>().map((e) => e.audio).toSet(),
            {1},
          );
          expect(events.whereType<PlaybackFailed>(), isEmpty);
          player.dispose();
          await tester.pump();
        },
      );
    }
  }
}
