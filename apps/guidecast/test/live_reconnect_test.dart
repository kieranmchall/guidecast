import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/surface.dart';
import 'package:test/test.dart' as checks show expect;
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'media_fixture.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

// Socket, server and player callbacks can run during a guarded tester.pump.
// Use package:test assertions there to check the state at the event itself.
// The provider and both simulated public hosts share one loopback socket.
final class _LocalOnly extends IOOverrides {
  _LocalOnly(this.provider, this.first, this.second);
  final Uri provider, first, second;
  int resolutions = 0;
  int replacements = 0;

  @override
  Future<ConnectionTask<Socket>> socketStartConnect(
    dynamic address,
    int port, {
    dynamic sourceAddress,
    int sourcePort = 0,
  }) {
    if (port != provider.port) throw StateError('Unexpected port');
    if (address is InternetAddress && address.address == second.host) {
      replacements++;
      checks.expect(
        resolutions,
        greaterThanOrEqualTo(3),
        reason: 'Never connect on the rejected response',
      );
    } else if (!(address is InternetAddress && address.address == first.host) &&
        address.toString() != provider.host) {
      throw StateError('Unexpected destination');
    }
    return super.socketStartConnect(InternetAddress.loopbackIPv4, port);
  }
}

void main() {
  _Binding();
  testWidgets('a live playlist rotation resumes moving video without input', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 360);
    addTearDown(tester.view.reset);
    final diagnostics = MpvDiagnostics();
    late PlayerEngine player;
    late PlaybackSession session;
    late _LocalOnly only;
    var resumed = false;
    final phases = <LiveStatus>[];
    final failures = <LiveRefreshFailure?>[];
    final opened = <int>[];
    final media = <String>[];
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('guidecast-rotation-');
      addTearDown(() => dir.delete(recursive: true));
      final generated = await Process.run('ffmpeg', [
        '-loglevel',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc2=size=384x216:rate=25:duration=12',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:duration=12',
        '-c:v',
        'mpeg2video',
        '-g',
        '50',
        '-c:a',
        'mp2',
        '-f',
        'hls',
        '-hls_time',
        '2',
        '-hls_list_size',
        '0',
        '-hls_segment_filename',
        'part%d.ts',
        'index.m3u8',
      ], workingDirectory: dir.path);
      expect(generated.exitCode, 0);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final origin = Uri.http('127.0.0.1:${server.port}', '');
      final first = fixtureDestination(server.port);
      final second = first.replace(host: '93.184.216.35', path: '/discarded');
      only = _LocalOnly(origin, first, second);
      server.listen((request) async {
        final response = request.response;
        try {
          final path = request.uri.path;
          if (request.headers.host == origin.host) {
            checks.expect(path == '/live/fixture/marker/1.m3u8', isTrue);
            response.statusCode = HttpStatus.found;
            final target = switch (++only.resolutions) {
              1 => first,
              2 => second,
              _ => second.replace(path: '/fresh'),
            };
            response.headers.set('location', target.toString());
          } else {
            for (final header in ['authorization', 'cookie', 'referer']) {
              checks.expect(request.headers[header] == null, isTrue);
            }
            final fresh = request.headers.host == second.host;
            media.add(path);
            if (path == (fresh ? '/fresh' : '/ticket')) {
              // The new server returns a long overlapping window. Only
              // part3 is new. A subsequent refresh advances normally.
              final count = fresh ? (only.resolutions == 3 ? 4 : 6) : 3;
              response.write(
                [
                  '#EXTM3U',
                  '#EXT-X-TARGETDURATION:${fresh ? 2 : 14}',
                  '#EXT-X-MEDIA-SEQUENCE:${fresh ? 0 : 27}',
                  if (fresh)
                    for (var i = 0; i < 27; i++) '#EXTINF:2,\nold$i.ts',
                  for (var i = 0; i < count; i++) '#EXTINF:2,\npart$i.ts',
                  '',
                ].join('\n'),
              );
            } else {
              checks.expect(
                path,
                matches(fresh ? r'^/part[345]\.ts$' : r'^/part[012]\.ts$'),
              );
              await response.addStream(File('${dir.path}$path').openRead());
            }
          }
          await response.close();
        } on IOException {
          // An in-flight request may be cancelled when playback stops.
        }
      });
      final db = MemoryDatabase();
      addTearDown(db.close);
      db.beginSection(LibraryKind.live)
        ..stage([ListingRow('1', 'Channel')])
        ..commit();
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials(origin.toString(), 'fixture', 'marker'),
      );
      final policy = OriginPolicy(consentedHttp: [origin]);
      await IOOverrides.runWithIOOverrides(() async {
        player = createMpvPlayer(
          policy,
          silent: true,
          diagnostics: diagnostics,
        );
        addTearDown(player.dispose);
        session = PlaybackSession(
          XtreamLive(player, vault, policy, db, interactive: true),
        );
        addTearDown(session.dispose);
        final states = session.states.listen(phases.add);
        addTearDown(states.cancel);
        final events = player.events.listen((event) {
          if (event case PhaseChanged(phase: PlaybackPhase.opening)) {
            checks.expect(failures.length, opened.length);
            opened.add(event.generation);
          } else if (event case PlaybackFailed(
            :final failure,
            :final liveRefresh,
          )) {
            failures.add(liveRefresh);
            checks.expect(failure, PlayerFailure.redirectBlocked);
            checks.expect(diagnostics.failureOperation, MediaOperation.read);
            checks.expect(diagnostics.failureStage, MediaStage.response);
            checks.expect(diagnostics.refusal, MediaRefusal.crossOrigin);
            checks.expect(
              diagnostics.redirectDetail,
              RedirectDetail.providerHostChange,
            );
            checks.expect(only.replacements, 0);
          }
        });
        addTearDown(events.cancel);
        diagnostics.onFirstFrame = (generation) {
          if (generation == 2) resumed = true;
        };
        final playing = session.states.firstWhere(
          (s) => s == LiveStatus.playing,
        );
        session.tune(LiveChannel('1'));
        await playing.timeout(const Duration(seconds: 5));
      }, only);
    });
    await tester.pumpWidget(
      GcApp(
        tv: false,
        home: GcVideoSlot(
          surface: mpvSurface(player),
          label: 'Live',
          fullScreen: true,
          onPressed: () {},
        ),
      ),
    );
    Future<Uint8List> capture() async {
      for (var i = 0; i < 12; i++) {
        const step = Duration(milliseconds: 30);
        await tester.runAsync(() => Future<void>.delayed(step));
        await tester.pump(step);
      }
      final pending = captureImage(tester.element(find.byType(GcApp)));
      final result = await tester.runAsync(() async {
        final image = await pending;
        final bytes = await image.toByteData();
        image.dispose();
        return bytes!.buffer.asUint8List();
      });
      return result!;
    }

    Future<void> motion() async {
      final a = await capture(), b = await capture();
      var changed = 0;
      for (var i = 0; i < a.length; i += 4) {
        if ((a[i] - b[i]).abs() > 12) changed++;
      }
      expect(changed, greaterThan(a.length ~/ 800));
    }

    final selection = session.selection;
    await motion();
    final deadline = Stopwatch()..start();
    while (!resumed && deadline.elapsed < const Duration(seconds: 19)) {
      const step = Duration(milliseconds: 80);
      await tester.runAsync(() => Future<void>.delayed(step));
      await tester.pump(step);
    }
    expect(resumed, isTrue);
    await motion();
    expect(session.selection, same(selection));
    expect(session.status, LiveStatus.playing);
    expect(session.channelId, '1');
    expect(opened, [1, 2]);
    expect(failures, [LiveRefreshFailure.providerHostChanged]);
    expect(
      phases,
      containsAllInOrder([
        LiveStatus.playing,
        LiveStatus.reconnecting,
        LiveStatus.playing,
      ]),
    );
    expect(only.resolutions, greaterThanOrEqualTo(3));
    expect(only.replacements, greaterThan(0));
    expect(media.take(6), [
      '/ticket',
      '/part0.ts',
      '/part1.ts',
      '/part2.ts',
      '/fresh',
      '/part3.ts',
    ]);
    session.stop();
    await tester.pump();
  });
}
