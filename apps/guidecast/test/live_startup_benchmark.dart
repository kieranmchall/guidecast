import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_presentation/playback_presentation.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_mpv/surface.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

// Explicit benchmark only. Every source, including the playlist and segments,
// is synthetic. The server never records the request target or any headers.
class _Binding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

final class _LocalOnly extends IOOverrides {
  _LocalOnly(this.port, [this.sample]);
  final int port;
  final _Sample? sample;

  @override
  Future<ConnectionTask<Socket>> socketStartConnect(
    dynamic address,
    int port, {
    dynamic sourceAddress,
    int sourcePort = 0,
  }) {
    final host = address is InternetAddress
        ? address.address
        : address.toString();
    if (host != InternetAddress.loopbackIPv4.address || port != this.port) {
      throw StateError('Non-fixture connection refused');
    }
    sample?.mark('connect');
    return super.socketStartConnect(InternetAddress.loopbackIPv4, port);
  }
}

enum _Profile { fast, delayed, jitter }

// Observe the engine boundary without changing the player or its transport.
final class _TimedPlayer implements PlayerEngine {
  _TimedPlayer(this.player, this.server);
  final PlayerEngine player;
  final _Server server;
  @override
  Future<int> open(MediaKind kind, ResolveSource resolve) {
    final sample = server.current;
    final prefix = sample.marks.containsKey('open') ? 'fallback' : '';
    sample.mark('${prefix}open');
    return player.open(kind, (tune) async {
      sample.mark('${prefix}resolve');
      final source = await resolve(tune);
      sample.mark('${prefix}resolved');
      return source;
    });
  }

  @override
  Stream<PlayerEvent> get events => player.events;
  @override
  void stop() {
    final sample = server.current;
    sample.mark('stop');
    player.stop();
    sample.mark('stopped');
  }

  @override
  void select(TrackKind kind, int? id) => player.select(kind, id);
  @override
  void pause(bool paused) => player.pause(paused);
  @override
  void seek(Duration position) => player.seek(position);
  @override
  void dispose() => player.dispose();
}

class _Sample {
  _Sample(this.ts, this.profile, this.gop, this.warm, this.channel);
  final bool ts, warm;
  final int gop, channel;
  final _Profile profile;
  final watch = Stopwatch();
  final marks = <String, int>{};
  int requests = 0, bytes = 0, openings = 0, stalls = 0;
  void mark(String key) =>
      marks.putIfAbsent(key, () => watch.elapsedMicroseconds);
  void event(PlayerEvent event) {
    if (openings == 0 && event is! PhaseChanged) return;
    switch (event) {
      case PhaseChanged(phase: PlaybackPhase.opening):
        openings++;
      case PhaseChanged(phase: PlaybackPhase.playing):
        mark('playing');
        marks.putIfAbsent('bytesAtPlay', () => bytes);
      case PhaseChanged(phase: PlaybackPhase.buffering):
        stalls++;
      case TracksChanged(audio: final id?) when id > 0:
        mark('audioTrack');
      case PositionChanged(position: final t) when t > Duration.zero:
        mark('progress');
      case PlaybackFailed(failure: PlayerFailure.unsupported):
        mark('unsupported');
      default:
        break;
    }
  }
}

// The streams start on an I-frame. Switch between two visible centre markers
// so a stale frame from the previous tune can never count as the new picture.
class _Server {
  late HttpServer http;
  late _Sample current;
  int pair = 0;
  final media = <(int, int), List<Uint8List>>{};
  Uri get origin => Uri(
    scheme: 'http',
    host: InternetAddress.loopbackIPv4.address,
    port: http.port,
    path: '/run$pair/',
  );

  Future<void> start() async {
    final dir = await Directory.systemTemp.createTemp('guidecast-timing-');
    try {
      for (final gop in [12, 48]) {
        for (final channel in [1, 2]) {
          final colour = channel == 1 ? 'red' : 'blue';
          final result = await Process.run('ffmpeg', [
            '-y',
            '-loglevel',
            'error',
            '-f',
            'lavfi',
            '-i',
            'testsrc2=size=384x216:rate=24:duration=6,drawbox=x=128:y=72:w=128:h=72:color=$colour:t=fill',
            '-f',
            'lavfi',
            '-i',
            'sine=frequency=330:duration=6',
            '-c:v',
            'mpeg2video',
            '-threads',
            '1',
            '-g',
            '$gop',
            '-sc_threshold',
            '1000000000',
            '-c:a',
            'mp2',
            '-f',
            'hls',
            '-hls_time',
            '2',
            '-hls_list_size',
            '0',
            '-hls_segment_filename',
            'p%d.ts',
            'index.m3u8',
          ], workingDirectory: dir.path);
          if (result.exitCode != 0)
            throw StateError('Synthetic media creation failed');
          media[(gop, channel)] = [
            for (var i = 0; i < 3; i++)
              await File('${dir.path}/p$i.ts').readAsBytes(),
          ];
        }
      }
    } finally {
      await dir.delete(recursive: true);
    }
    http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);

    http.listen(_serve);
  }

  Future<void> _serve(HttpRequest request) async {
    final sample = current;
    final response = request.response;
    // The pair and channel are carried in every route. Never count a late
    // request from a cancelled tune as work for its replacement.
    final path = request.uri.path;
    final base = origin.path;
    final channel = sample.channel;
    final live = '${base}live/fixture/fixture/$channel';
    final segments = [
      for (var i = 0; i < 3; i++) '${base}segments/$channel/p$i.ts',
    ];
    final index = segments.indexOf(path);
    final manifest = path == '$live.m3u8';
    final direct = sample.ts && path == '$live.ts';
    final segment = !sample.ts && index >= 0;
    if (request.method != 'GET' ||
        request.uri.hasQuery ||
        (!manifest && !direct && !segment) ||
        (!manifest && !sample.marks.containsKey('manifestReply'))) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    sample.requests++;
    sample.mark('request');
    try {
      if (manifest) {
        sample.mark('manifest');
        if (sample.ts) {
          response.statusCode = 415;
        } else {
          if (sample.profile == _Profile.delayed) {
            await Future<void>.delayed(const Duration(milliseconds: 120));
          }
          response.write('#EXTM3U\n#EXT-X-TARGETDURATION:2\n');
          for (final segment in segments) {
            response.write('#EXTINF:2,\n$segment\n');
          }
          response.write('#EXT-X-ENDLIST\n');
        }
        sample.mark('manifestReply');
      } else {
        sample.mark('mediaRequest');
        final parts = media[(sample.gop, sample.channel)]!;
        final selected = direct ? parts : [parts[index]];
        if (sample.profile == _Profile.delayed) {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }
        response.bufferOutput = false;
        response.contentLength = selected.fold<int>(0, (n, p) => n + p.length);
        for (final part in selected) {
          const chunk = 16384;
          for (var offset = 0; offset < part.length; offset += chunk) {
            if (sample.profile == _Profile.jitter) {
              final gap = [4, 12, 6, 22][(offset ~/ chunk) % 4];
              await Future<void>.delayed(Duration(milliseconds: gap));
            }
            if (sample != current) {
              await response.close();
              return;
            }
            final packet = Uint8List.sublistView(
              part,
              offset,
              min(offset + chunk, part.length),
            );
            response.add(packet);
            await response.flush();
            sample.mark('media');
            sample.bytes += packet.length;
          }
        }
      }
      await response.close();
    } on IOException {
      // An in-flight response is cancelled when the next tune takes over.
    }
  }
}

Future<void> _sleep(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 8)),
  );
  await tester.pump(const Duration(milliseconds: 8));
}

Future<void> _visible(WidgetTester tester, _Sample sample, String label) async {
  final picture = find.byType(GcVideoPicture);
  while (sample.watch.elapsed < const Duration(seconds: 8)) {
    await _sleep(tester);
    if (find.text('Connecting to channel…').evaluate().isNotEmpty ||
        find.text('Reconnecting…').evaluate().isNotEmpty) {
      sample.mark('feedback');
    }
    if (picture.evaluate().isEmpty) continue;
    final center = tester.getCenter(picture);
    final width = tester.view.physicalSize.width.toInt();
    final height = tester.view.physicalSize.height.toInt();
    final element = tester.element(find.byType(GcApp));
    final captured = sample.watch.elapsedMicroseconds;
    final visible = await tester.runAsync(() async {
      final shot = await captureImage(element);
      final data = await shot.toByteData();
      final offset = 4 * (center.dy.floor() * width + center.dx.floor());
      shot.dispose();
      if (data == null) return false;
      if (data.lengthInBytes != width * height * 4) {
        throw StateError('Capture dimensions differ from the test view');
      }
      final contrast = data.getUint8(offset) - data.getUint8(offset + 2);
      return sample.channel == 1 ? contrast > 130 : contrast < -130;
    });
    if (visible == true) {
      sample.marks[label] = captured;
      return;
    }
  }
  throw StateError('No matching picture within the observation window');
}

Future<void> _pair(
  WidgetTester tester,
  _Server server,
  bool ts,
  _Profile profile,
  int gop,
) async {
  server.pair++;
  final policy = OriginPolicy(consentedHttp: [server.origin]);
  final vault = FakeVaultStore().open(VaultAccount.generate());
  await vault.replace(
    ProviderCredentials(server.origin.toString(), 'fixture', 'fixture'),
  );
  final db = MemoryDatabase();
  db.beginSection(LibraryKind.live)
    ..stage([
      for (final id in [1, 2]) ListingRow('$id', 'Fixture'),
    ])
    ..commit();
  final player = createMpvPlayer(policy, silent: true);
  final session = PlaybackSession(
    XtreamLive(
      _TimedPlayer(player, server),
      vault,
      policy,
      db,
      interactive: true,
    ),
  );
  final events = player.events.listen((event) => server.current.event(event));
  late void Function(String, String) select;
  await tester.pumpWidget(
    GcApp(
      home: LiveBrowser(
        session: session,
        surface: mpvSurface(player),
        openSettings: () {},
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
  try {
    for (final channel in [1, 2]) {
      final sample = server.current = _Sample(
        ts,
        profile,
        gop,
        channel == 2,
        channel,
      );
      await tester.runAsync(() async {
        IOOverrides.runWithIOOverrides(() {
          sample.watch.start();
          select('$channel', 'Fixture');
          sample.mark('dispatch');
        }, _LocalOnly(server.http.port, sample));
      });
      expect(session.channelId, '$channel');
      await _visible(tester, sample, 'picture');
      expect(find.byType(PlaybackOverlay), findsNothing);
      final openings = sample.openings;
      sample.mark('expand');
      select('$channel', 'Fixture');
      await tester.pump();
      await _visible(tester, sample, 'full');
      expect(find.byType(PlaybackOverlay), findsOneWidget);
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
      await _visible(tester, sample, 'back');
      expect(sample.openings, openings);
      expect(openings, ts ? 2 : 1);
      expect(session.status, LiveStatus.playing);
      expect(sample.marks.containsKey('media'), isTrue);
      expect(sample.marks.containsKey('playing'), isTrue);
      expect(sample.marks.containsKey('audioTrack'), isTrue);
      final result = <String, Object>{
        'format': ts ? 'ts' : 'hls',
        'profile': profile.name,
        'gop': gop,
        'warm': sample.warm,
        'requests': sample.requests,
        'opens': sample.openings,
        'stalls': sample.stalls,
        ...sample.marks,
      };
      stdout.writeln('BENCH ${jsonEncode(result)}');
    }
  } finally {
    await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Done')));
    await tester.runAsync(events.cancel);
    session.dispose();
    player.dispose();
    vault.close();
    db.close();
  }
}

void main() {
  _Binding();
  final server = _Server();
  setUpAll(server.start);
  tearDownAll(() async {
    await server.http.close(force: true);
  });
  test('stale and unexpected fixture requests do not affect timings', () async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      await IOOverrides.runWithIOOverrides(() async {
        for (final ts in [false, true]) {
          final sample = server.current = _Sample(
            ts,
            _Profile.fast,
            12,
            true,
            2,
          );
          sample.mark('manifestReply');
          for (final path in [
            'live/fixture/fixture/1.m3u8',
            'live/fixture/fixture/1.ts',
            'segments/1/p0.ts',
            'segments/2/p3.ts',
            'segments/2/p0.ts?extra',
            'other.m3u8',
            'p0.ts',
            '/old/segments/2/p0.ts',
            if (ts) 'segments/2/p0.ts' else 'live/fixture/fixture/2.ts',
          ]) {
            final request = await client.getUrl(server.origin.resolve(path));
            final response = await request.close();
            await response.drain<void>();
            expect(response.statusCode, HttpStatus.notFound);
          }
          expect(sample.requests, 0);
          expect(sample.bytes, 0);
          expect(sample.marks.keys, ['manifestReply']);
        }
      }, _LocalOnly(server.http.port));
    } finally {
      client.close(force: true);
    }
  });
  testWidgets('synthetic startup timing', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 400);
    addTearDown(tester.view.reset);
    for (var run = 0; run < 3; run++) {
      for (final profile in _Profile.values) {
        for (final gop in [12, 48]) {
          for (final ts in [false, true]) {
            await _pair(tester, server, ts, profile, gop);
          }
        }
      }
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
