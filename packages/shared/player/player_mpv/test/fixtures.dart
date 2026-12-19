import 'dart:io';

import 'package:network_core/network_core.dart';
import 'package:player_core/player_core.dart';

/// Local synthetic media only. No captured provider traffic or credentials.
final class Fixtures {
  late final Directory directory;
  late final HttpServer server;
  final requests = <String>[];
  String rangeTag = '"initial"';
  final observedRanges = <String>[];
  Future<void> Function()? beforeExtendedRange;
  final timedReads = <({int offset, int length, bool ranged})>[];
  int _activeReads = 0, peakTimedReads = 0;
  final manifests = <String, String>{};
  final redirects = <String, String>{};

  Uri address(String path) => Uri.http('127.0.0.1:${server.port}', path);
  OriginPolicy get policy => OriginPolicy(consentedHttp: [address('/')]);
  ResolveSource source(String path, StreamFormat format) =>
      (_) async => MediaSource(address(path), format);

  Future<void> start() async {
    directory = await Directory.systemTemp.createTemp('guidecast_media_');
    await File('${directory.path}/captions.srt')
        .writeAsString('1\n00:00:00,100 --> 00:00:11,900\nFixture\n');
    for (final mkv in [false, true]) {
      await _generate([
        '-f',
        'srt',
        '-i',
        'captions.srt',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=660:duration=12',
        '-map',
        '0:v',
        '-map',
        '1:a',
        '-map',
        '3:a',
        '-map',
        '2:s',
        '-c:v',
        'mpeg4',
        '-c:a',
        'aac',
        '-metadata:s:a:0',
        'language=eng',
        '-metadata:s:a:1',
        'language=fra',
        '-metadata:s:s:0',
        'language=spa',
        '-c:s',
        mkv ? 'srt' : 'mov_text',
        if (!mkv) ...['-movflags', '+faststart'],
        mkv ? 'movie.mkv' : 'movie.mp4',
      ]);
    }
    await _generate(
      [
        '-c:v',
        'mpeg2video',
        '-g',
        '12',
        '-c:a',
        'mp2',
        '-f',
        'hls',
        '-hls_flags',
        'program_date_time',
        '-hls_time',
        '2',
        '-hls_list_size',
        '0',
        '-hls_segment_filename',
        'part%d.ts',
        'index.m3u8',
      ],
      width: 1280,
      height: 720,
      duration: 6,
    );
    await _generate(
      [
        '-c:v',
        'mpeg4',
        '-c:a',
        'aac',
        '-movflags',
        '+faststart',
        'classic.mp4',
      ],
      width: 640,
      height: 480,
      rate: '30000/1001',
      duration: 2,
    );
    await _listen();
  }

  // Scale one moving pattern before encoding so both files exercise real
  // source dimensions while keeping the synthetic CI workload bounded.
  Future<void> startMotion() async {
    directory = await Directory.systemTemp.createTemp('guidecast_motion_');
    try {
      for (final height in [1080, 2160]) {
        await _generate(
          [
            '-vf',
            'scale=-2:$height:flags=neighbor',
            '-c:v',
            'mpeg4',
            '-threads',
            '2',
            '-q:v',
            '5',
            '-c:a',
            'aac',
            '-af',
            'apad',
            '-t',
            '24',
            'motion-$height.ts',
          ],
          rate: '4',
          duration: 24,
        );
      }
      await _listen();
    } catch (_) {
      await directory.delete(recursive: true);
      rethrow;
    }
  }

  Future<void> _listen() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_serve);
  }

  Future<void> _generate(
    List<String> output, {
    int width = 384,
    int height = 216,
    int duration = 12,
    String rate = '24',
  }) async {
    final result = await Process.run('ffmpeg', [
      '-loglevel',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=${width}x$height:rate=$rate:duration=$duration',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=330:duration=12',
      ...output,
    ], workingDirectory: directory.path);
    if (result.exitCode != 0)
      throw StateError('Fixture generation failed: ${result.stderr}');
  }

  Future<void> _serve(HttpRequest request) async {
    final path = request.uri.path;
    final response = request.response;
    requests.add(path);
    final timed = path == '/timed.mp4';
    if (timed && ++_activeReads > peakTimedReads) peakTimedReads = _activeReads;
    try {
      if (redirects[path] case final target?) {
        response.statusCode = 302;
        response.headers.set('location', target);
      } else if (manifests[path] case final content?) {
        response.write(content);
      } else if (RegExp(
        r'^/(index\.m3u8|part\d+\.ts|classic\.mp4|extended\.mp4|timed\.mp4|motion-(1080|2160)\.ts|movie\.(mp4|mkv)|card-(square|wide)\.mkv)$',
      ).hasMatch(path)) {
        final file = File('${directory.path}$path');
        final length = await file.length();
        var offset = 0;
        response.headers.set('accept-ranges', 'bytes');
        if (request.headers.value('range') case final range?) {
          offset = int.parse(range.substring(6, range.length - 1));
          response.statusCode = 206;
          response.headers.set(
            'content-range',
            'bytes $offset-${length - 1}/$length',
          );
        }
        if (timed) {
          response.headers.set(HttpHeaders.etagHeader, '"timed-version"');
          timedReads.add((
            offset: offset,
            length: length,
            ranged: response.statusCode == 206,
          ));
        }
        response.contentLength = length - offset;
        final bytes = file.openRead(offset);
        if (path == '/extended.mp4') {
          if (offset > 0) {
            observedRanges.add(rangeTag);
            await beforeExtendedRange?.call();
          }
          response.headers.set(HttpHeaders.etagHeader, rangeTag);
          // Leave the end of the movie outside the initial read-ahead.
          await response.addStream(
            bytes.asyncMap((part) async {
              await Future<void>.delayed(const Duration(milliseconds: 28));
              return part;
            }),
          );
        } else {
          await response.addStream(bytes);
        }
      } else {
        response.statusCode = 404;
      }
      await response.close();
    } on IOException {
      // Switching tunes can cancel a response in flight.
    } finally {
      if (timed) _activeReads--;
    }
  }

  Future<void> close() async {
    await server.close(force: true);
    await directory.delete(recursive: true);
  }
}
