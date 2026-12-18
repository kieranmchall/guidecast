import 'dart:async';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guide_application/guide_application.dart';
import 'package:guide_data/guide_data.dart';
import 'package:guidecast/channel_directory.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/video.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_presentation/playback_presentation.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _Binding();
  final delayed = Completer<void>(), release = Completer<void>();
  late HttpServer server;
  late Uri origin;
  final requests = <String>[];

  setUpAll(() async {
    final dir = await Directory.systemTemp.createTemp('guidecast-switch-');
    addTearDown(() => dir.delete(recursive: true));
    for (final id in ['1', '3']) {
      final result = await Process.run('ffmpeg', [
        '-loglevel',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc2=size=384x216:rate=25:duration=12',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=${id == '1' ? 440 : 880}:duration=12',
        '-vf',
        'drawbox=x=144:y=80:w=96:h=56:color=${id == '1' ? 'red' : 'blue'}:t=fill',
        '-c:v',
        'mpeg2video',
        '-c:a',
        'mp2',
        '-metadata:s:a:0',
        id == '1' ? 'language=eng' : 'language=spa',
        '-f',
        'mpegts',
        '$id.ts',
      ], workingDirectory: dir.path);
      expect(result.exitCode, 0);
    }
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin = Uri.http('127.0.0.1:${server.port}', '');
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final response = request.response;
      final file = request.uri.pathSegments.last;
      final id = file.split('.').first;
      try {
        if (['1.m3u8', '2.m3u8', '3.m3u8'].contains(file)) {
          requests.add(id);
          if (id == '2') {
            delayed.complete();
            await release.future;
          }
          response.write(
            '#EXTM3U\n#EXT-X-TARGETDURATION:12\n#EXTINF:12,\n/$id.ts\n#EXT-X-ENDLIST\n',
          );
        } else if (file == '1.ts' || file == '3.ts') {
          requests.add(file);
          await response.addStream(File('${dir.path}/$file').openRead());
        } else {
          requests.add('unexpected');
          response.statusCode = 404;
        }
        await response.close();
      } on IOException {
        // The superseded manifest already lost its reader.
      }
    });
  });

  testWidgets(
    'a superseded live response cannot replace the final picture, audio or history',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 600);
      addTearDown(tester.view.reset);
      final db = MemoryDatabase();
      db.beginSection(LibraryKind.live)
        ..stage([
          GroupRow('g', 'Group'),
          for (final id in ['1', '2', '3'])
            ListingRow(id, 'Station $id', groups: ['g']),
        ])
        ..commit();
      final account = VaultAccount.generate();
      final vault = FakeVaultStore().open(account);
      await vault.replace(
        ProviderCredentials(origin.toString(), 'synthetic', 'fixture'),
      );
      final host = GuidecastSession(
        OriginPolicy(consentedHttp: [origin]),
        account: account,
        databasePath: 'unused',
        openDatabase: (_) => db,
        openVault: (_) => vault,
        createPlayer: (policy) => createMpvPlayer(policy, silent: true),
      );
      addTearDown(host.close);
      final guide = RefreshGuide(ProviderGuide(db, host.network, vault));
      addTearDown(guide.dispose);
      final directory = GuideChannels(db, guide, () => 'g', (_) => true);
      final events = <PlayerEvent>[];
      final subscription = host.player.events.listen(events.add);
      addTearDown(subscription.cancel);
      late void Function(String, String) select;
      await tester.pumpWidget(
        GcApp(
          home: LiveBrowser(
            session: host.playback,
            directory: directory,
            surface: GuidecastVideo(host).surface,
            openSettings: () => fail('Unexpected settings'),
            channels: (choose, preview) {
              select = choose;
              return GcPage(
                title: 'Preview',
                body: GcVideoSlot(
                  label: 'Preview',
                  surface: preview ?? (_) => const GcStatus(message: 'Ready'),
                  onPressed: () {},
                ),
              );
            },
          ),
        ),
      );

      Future<void> waitUntil(bool Function() ready) async {
        final clock = Stopwatch()..start();
        while (!ready()) {
          if (clock.elapsed > const Duration(seconds: 10))
            fail('Timed out waiting for the fixture');
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 24)),
          );
          await tester.pump(const Duration(milliseconds: 24));
        }
      }

      // Verify both the station marker and motion away from it on the actual
      // composited surface. Neither position nor an audio clock proves motion.
      Future<void> picture(String id) async {
        await waitUntil(
          () =>
              host.playback.channelId == id &&
              host.playback.status == LiveStatus.playing &&
              find.byType(GcVideoPicture).evaluate().isNotEmpty,
        );
        final hashes = <int>{};
        for (var i = 0; i < 60 && hashes.length < 2; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 60)),
          );
          await tester.pump(const Duration(milliseconds: 60));
          final center = tester.getCenter(find.byType(GcVideoPicture));
          final element = tester.element(find.byType(GcApp));
          await tester.runAsync(() async {
            final image = await captureImage(element);
            final bytes = await image.toByteData();
            image.dispose();
            final offset = 4 * (center.dy.floor() * 800 + center.dx.floor());
            final contrast =
                bytes!.getUint8(offset) - bytes.getUint8(offset + 2);
            if (id == '1' ? contrast > 120 : contrast < -120) {
              hashes.add(
                Object.hashAll([
                  for (var y = -48; y < 48; y += 4)
                    for (var x = -200; x < -115; x += 4)
                      bytes.getUint32(offset + 4 * (y * 800 + x)),
                ]),
              );
            }
          });
        }
        expect(hashes, hasLength(2));
        final generation = host.playback.information!.generation;
        await waitUntil(
          () =>
              events.whereType<TracksChanged>().any(
                (e) =>
                    e.generation == generation &&
                    e.audio != null &&
                    e.capabilities.audio.contains(e.audio) &&
                    e.audioLanguages[e.audio] ==
                        (id == '1'
                            ? TrackLanguage.english
                            : TrackLanguage.spanish),
              ) &&
              events.whereType<PositionChanged>().any(
                (e) =>
                    e.generation == generation &&
                    e.position.inMilliseconds > 100,
              ),
        );
      }

      try {
        await tester.runAsync(() async => select('1', 'Station 1'));
        await picture('1');
        select('1', 'Station 1');
        await tester.pump();
        await picture('1');
        final controls = tester
            .widget<PlaybackOverlay>(find.byType(PlaybackOverlay))
            .switching!;
        await tester.runAsync(() async => controls.step(forward: true));
        await waitUntil(() => delayed.isCompleted);
        await tester.runAsync(() async => controls.step(forward: true));
        await waitUntil(() => requests.contains('3'));
        release.complete();
        await picture('3');
        expect(controls.canReturn, isTrue);
        await tester.runAsync(() async => controls.previous());
        await picture('1');
        for (
          var i = 0;
          i < 2 && find.byType(PlaybackOverlay).evaluate().isNotEmpty;
          i++
        ) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          await tester.pump();
        }
        expect(find.byType(PlaybackOverlay), findsNothing);
        await picture('1');
        host.playback.stop();
        await tester.pump();
        expect(requests, ['1', '1.ts', '2', '3', '3.ts', '1', '1.ts']);
        final phases = events.whereType<PhaseChanged>().where(
          (e) =>
              e.phase == PlaybackPhase.opening ||
              e.phase == PlaybackPhase.stopped,
        );
        expect(phases.map((e) => (e.generation, e.phase)), [
          for (var generation = 1; generation <= 4; generation++) ...[
            (generation, PlaybackPhase.opening),
            (generation, PlaybackPhase.stopped),
          ],
        ]);
      } finally {
        if (!release.isCompleted) release.complete();
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Done')));
      }
    },
  );
}
