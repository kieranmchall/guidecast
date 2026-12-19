// Standalone test target for a disposable Flutter macOS runner.
// Never opens the installed application's storage, account or network.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show runApp;
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'visibility_trace.dart';

/// Use a moving clock, changing colours and a quiet tone. Keep the files
/// outside the catalogue and discard them before showing the library.
Future<Uint8List> _generate(bool live, int seconds) async {
  final folder = await Directory.systemTemp.createTemp('guidecast-motion-');
  try {
    final name = live ? 'moving.ts' : 'moving.mp4';
    final process = await Process.run('ffmpeg', [
      '-loglevel',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc=size=384x216:rate=20',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440',
      '-t',
      '$seconds',
      '-pix_fmt',
      'yuv420p',
      '-c:v',
      live ? 'mpeg2video' : 'mpeg4',
      '-b:v',
      '380k',
      '-c:a',
      'aac',
      if (!live) ...['-movflags', '+faststart'],
      name,
    ], workingDirectory: folder.path);
    if (process.exitCode != 0)
      throw StateError('Cannot generate motion source');
    return File('${folder.path}/$name').readAsBytesSync();
  } finally {
    await folder.delete(recursive: true);
  }
}

class MotionFeed {
  MotionFeed._(this._server);
  final HttpServer _server;
  int starts = 0, ranges = 0;
  Uri get base => Uri.http('127.0.0.1:${_server.port}', '');

  static Future<MotionFeed> start({int seconds = 120}) async {
    if (seconds < 1 || seconds > 120) throw ArgumentError();
    final live = await _generate(true, seconds);
    final movie = await _generate(false, seconds);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final feed = MotionFeed._(server);
    server.listen((request) async {
      final response = request.response;
      try {
        final path = request.uri.path;
        if (request.method != 'GET' || request.headers.host != feed.base.host) {
          response.statusCode = 403;
        } else if (path == '/live/demo/local/1.m3u8') {
          response.write(
            '#EXTM3U\n#EXT-X-TARGETDURATION:$seconds\n'
            '#EXTINF:$seconds,\n1.ts\n#EXT-X-ENDLIST\n',
          );
        } else if (path == '/live/demo/local/1.ts' ||
            path == '/movie/demo/local/1.mp4' ||
            path == '/series/demo/local/2.mp4') {
          final bytes = path.endsWith('.ts') ? live : movie;
          final range = request.headers.value('range');
          final from = range == null
              ? 0
              : int.tryParse(
                  RegExp(r'^bytes=(\d+)-$').firstMatch(range)?.group(1) ?? '',
                );
          if (from == null || from >= bytes.length) {
            response.statusCode = 416;
          } else {
            from == 0 ? feed.starts++ : feed.ranges++;
            response.headers.set('accept-ranges', 'bytes');
            if (range != null) {
              response.statusCode = 206;
              response.headers.set(
                'content-range',
                'bytes $from-${bytes.length - 1}/${bytes.length}',
              );
            }
            response.contentLength = bytes.length - from;
            response.add(Uint8List.sublistView(bytes, from));
          }
        } else {
          response.statusCode = 404;
        }
        await response.close();
      } on IOException {
        // A seek or exit can cancel a response.
      }
    });
    return feed;
  }

  Future<void> close() => _server.close(force: true);
}

Future<void> main() async {
  final feed = await MotionFeed.start();
  final account = VaultAccount.generate();
  final vault = FakeVaultStore();
  final writer = vault.open(account);
  await writer.replace(
    ProviderCredentials(feed.base.toString(), 'demo', 'local'),
  );
  writer.close();
  final now = DateTime.now().toUtc();
  final db = MemoryDatabase();
  for (final kind in LibraryKind.values) {
    db.beginSection(kind)
      ..stage([
        GroupRow('g', 'Test group'),
        ListingRow(
          '1',
          'Motion',
          groups: ['g'],
          guideId: 'a',
          format: kind == LibraryKind.movies ? 'mp4' : null,
        ),
      ])
      ..commit(success: now);
  }
  db.beginGuide(GuideSource.provider)
    ..stage([
      GuideStation('a'),
      GuideInterval('a', now, now.add(const Duration(hours: 1)), 'Motion'),
    ])
    ..commit(now);
  db.cacheMovie('1', 'Motion', TitleExtras(summary: 'Synthetic film'));
  db.cacheEpisodes('1', 'Motion', [
    EpisodeRow('2', 'Motion', season: 1, number: 1, format: 'mp4'),
  ]);
  final diagnostics = MpvDiagnostics();
  runApp(
    GcApp(
      tv: false,
      home: SignedInLibrary(
        keepPlayingWhenHidden: Platform.isMacOS,
        openSession: () {
          final session = GuidecastSession(
            OriginPolicy(consentedHttp: [feed.base]),
            account: account,
            databasePath: 'unused',
            openDatabase: (_) => db,
            openVault: vault.open,
            diagnostics: diagnostics,
            connect: (policy) => ScopedNetworkClient(
              FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
              policy,
              NetworkLimits(maxRetries: 0),
            ),
          );
          final trace = VisibilityTrace(session.player);
          var seen = 0;
          Timer.periodic(const Duration(seconds: 1), (timer) {
            final records = trace.records;
            for (final record in records.skip(seen)) {
              stdout.writeln('${record.elapsedMs} ${record.event}');
            }
            seen = records.length;
            stdout.writeln(
              'sample=${timer.tick} positionMs=${trace.position?.inMilliseconds} '
              'audioSelected=${trace.hasAudio} decoded=${diagnostics.decodedFrames} '
              'texture=${diagnostics.textureFrames} starts=${feed.starts} '
              'ranges=${feed.ranges} generationChanged=${trace.changedGeneration} '
              'truncated=${trace.truncated}',
            );
            if (timer.tick >= 180 ||
                records.any((r) => r.event == 'player.closed')) {
              timer.cancel();
              unawaited(trace.close());
              unawaited(feed.close());
            }
          });
          return session;
        },
      ),
    ),
  );
}
