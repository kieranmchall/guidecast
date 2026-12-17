import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

void main() {
  late Directory home;
  late HttpServer server;
  late Map<String, String> env;
  late int hits, streams;
  late Completer<void> opened;
  late String mode;
  final executable = File('../../build/playback/bundle/bin/xtream_playback')
      .absolute
      .path;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('playback_check_');
    addTearDown(() => home.delete(recursive: true));
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    env = {
      'HOME': home.path,
      if (Platform.environment['LD_LIBRARY_PATH'] case final path?)
        'LD_LIBRARY_PATH': path,
      'XTREAM_BASE_URL': 'http://127.0.0.1:${server.port}',
      'XTREAM_USERNAME': 'example-user',
      'XTREAM_PASSWORD': 'example-secret',
    };
    hits = streams = 0;
    opened = Completer<void>();
    mode = 'normal';
    server.listen((request) async {
      hits++;
      final response = request.response;
      try {
        if (env.containsKey('http_proxy')) {
          expect(request.requestedUri.origin == env['XTREAM_BASE_URL'], isTrue);
        }
        if (request.uri.path == '/player_api.php') {
          final action = request.uri.queryParameters['action'];
          if (mode == 'connect' && action == 'get_live_streams') {
            // Complete metadata but stop accepting new connections.
            response.persistentConnection = false;
            unawaited(server.close());
          }
          response.write(switch (action) {
            null => jsonEncode({
              'user_info': {
                'status': 'Active',
                'auth': mode == 'reject' ? 0 : 1,
                if (mode != 'unknown') 'active_cons': mode == 'busy' ? 1 : 0,
              },
            }),
            'get_live_categories' => '[]',
            'get_live_streams' =>
              mode == 'malformed'
                  ? 'fixture-title'
                  : '[{"stream_id":7,"name":"fixture-title"}]',
            _ => throw StateError('Unexpected metadata request'),
          });
        } else {
          if (mode == 'hops' && request.uri.path.startsWith('/hop-')) {
            expect(request.uri.path == '/hop-${hits - 4}', isTrue);
            expect(request.uri.hasQuery, isFalse);
            response.statusCode = 302;
            response.headers.set(
              HttpHeaders.locationHeader,
              '/hop-${hits - 3}',
            );
            await response.close();
            return;
          }
          if (request.uri.path == '/approved' && mode == 'same') {
            response.statusCode = 429;
            await response.close();
            return;
          }
          streams++;
          expect(
            request.uri.path == '/live/example-user/example-secret/7.ts',
            isTrue,
          );
          if (!opened.isCompleted) opened.complete();
          if (mode == 'hold') return;
          if (mode == 'drop' || mode == 'truncated') {
            final socket = await response.detachSocket(writeHeaders: false);
            if (mode == 'truncated') {
              socket.write(
                'HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\nfixture-body',
              );
              await socket.flush();
            }
            socket.destroy();
            return;
          }
          if (mode == 'timeout' || mode == 'transport') {
            response.statusCode = mode == 'timeout' ? 408 : 503;
            response.write('fixture-body');
          } else if (mode == 'hops') {
            response.statusCode = 302;
            response.headers.set(HttpHeaders.locationHeader, '/hop-1');
          } else if (mode == 'capacity') {
            response.statusCode = 509;
          } else if (const [
            'missing',
            'empty',
            'invalid',
            'policy',
            'same',
          ].contains(mode)) {
            response.statusCode = 302;
            if (mode != 'missing')
              response.headers.set(HttpHeaders.locationHeader, switch (mode) {
                'empty' => '',
                'invalid' => '/fixture-body%zz',
                'policy' => '/fixture-body#blocked',
                _ => '/approved',
              });
          } else if (mode == 'external') {
            response.statusCode = 302;
            response.headers.set(
              HttpHeaders.locationHeader,
              'http://127.0.0.1:2/fixture-body',
            );
          } else if (mode == 'unavailable') {
            response.statusCode = 404;
          } else if (mode == 'redirect302' || mode == 'redirect307') {
            response.statusCode = mode == 'redirect302' ? 302 : 307;
            response.headers.set(HttpHeaders.locationHeader, request.uri.path);
            response.headers.set(HttpHeaders.retryAfterHeader, '30');
          } else if (mode == 'busyStream') {
            response.statusCode = 503;
            response.headers.set(HttpHeaders.retryAfterHeader, '30');
          } else if (mode == 'restricted') {
            response.statusCode = 451;
          } else if (mode == 'denied') {
            response.statusCode = 403;
          } else if (mode == 'limit') {
            response.statusCode = 429;
          } else {
            await response.addStream(
              File('${home.path}/fixture.ts').openRead(),
            );
          }
        }
        await response.close();
      } on IOException {
        // Cancellation closes the connection before the fixture finishes.
      }
    });
  });

  Future<Process> launch() => Process.start(
    executable,
    const [],
    workingDirectory: home.path,
    environment: env,
    includeParentEnvironment: false,
  );
  Future<void> verify(Process child, int code, String outcome) async {
    final log = child.stdout.transform(utf8.decoder).join();
    final errors = child.stderr.transform(utf8.decoder).join();
    final result = await child.exitCode.timeout(
      const Duration(seconds: 25),
      onTimeout: () {
        child.kill();
        fail('Playback did not stop');
      },
    );
    expect(
      await log == 'Playback $outcome\n',
      isTrue,
      reason: 'Unexpected playback output',
    );
    final err = await errors;
    for (final marker in [
      'example-user',
      'example-secret',
      '127.0.0.1',
      'fixture-title',
      'fixture-body',
      'player_api.php',
    ]) {
      expect(err.contains(marker), isFalse);
    }
    expect(result, code);
  }

  test('CI cannot start a live session', () async {
    env['CI'] = 'true';
    await verify(await launch(), 64, 'not run (refused)');
    expect(hits, 0);
  });
  for (final scenario in ['busy', 'unknown', 'reject']) {
    test('stops at authentication for $scenario', () async {
      mode = scenario;
      await verify(
        await launch(),
        mode == 'reject' ? 1 : 77,
        mode == 'reject' ? 'failed (rejected)' : 'not run (busy or unknown)',
      );
      expect(hits, 1);
      expect(streams, 0);
    });
  }
  test('an invalid catalogue never initiates playback', () async {
    mode = 'malformed';
    await verify(await launch(), 77, 'not run (catalogue)');
    expect(streams, 0);
  });
  test('connection failure after metadata cannot start a stream', () async {
    mode = 'connect';
    await verify(await launch(), 1, 'failed (connection)');
    expect(hits, 3);
    expect(streams, 0);
  });
  for (final entry in {
    'drop': 'headers',
    'timeout': 'response',
    'transport': 'response',
    'truncated': 'stream',
    'unavailable': 'format',
    'denied': 'rejected',
  }.entries) {
    test('one attempt reports only a safe ${entry.key} category', () async {
      mode = entry.key;
      await verify(await launch(), 1, 'failed (${entry.value})');
      expect(streams, 1);
    });
  }
  for (final entry in {
    'busyStream': 'backoff',
    'restricted': 'restricted',
    'redirect302': 'backoff',
    'redirect307': 'backoff',
    'capacity': 'rate limit',
    'missing': 'missing redirect',
    'empty': 'empty redirect',
    'invalid': 'invalid redirect',
    'policy': 'same-origin redirect policy',
    'external': 'cross-origin redirect',
    'same': 'rate limit',
    'hops': 'redirect limit',
  }.entries) {
    test(
      'a refusal ends one tune with a fixed category for ${entry.key}',
      () async {
        mode = entry.key;
        await verify(await launch(), 77, 'not run (refused ${entry.value})');
        expect(streams, 1);
        expect(hits, switch (mode) {
          'same' => 5,
          'hops' => 9,
          _ => 4,
        });
      },
    );
  }
  test('exclusive lock spans connection, signal and release', () async {
    mode = 'hold';
    final first = await launch();
    addTearDown(() => first.kill());
    await opened.future.timeout(const Duration(seconds: 10));
    await verify(await launch(), 77, 'not run (busy)');
    expect(hits, 4);
    first.kill(ProcessSignal.sigterm);
    await verify(first, 1, 'cancelled');
    mode = 'limit';
    await verify(await launch(), 77, 'not run (refused rate limit)');
    expect(hits, 8);
    expect(streams, 2);
  });
  Future<void> generateStream(int seconds) async {
    final fixture = await Process.run('ffmpeg', [
      '-loglevel',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=384x216:rate=25:duration=$seconds',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:duration=$seconds',
      '-c:v',
      'mpeg2video',
      '-c:a',
      'mp2',
      '-f',
      'mpegts',
      'fixture.ts',
    ], workingDirectory: home.path);
    expect(fixture.exitCode, 0);
  }

  // The loopback server acts as the proxy. Nothing listens at the
  // synthetic origin, so a direct connection cannot pass either check.
  void useProxy() {
    env['http_proxy'] = env['XTREAM_BASE_URL']!;
    env['XTREAM_BASE_URL'] = 'http://127.0.0.1:1';
  }

  test('trusted routing reaches metadata and a single media stream', () async {
    useProxy();
    await generateStream(6);
    await verify(await launch(), 0, 'passed');
    expect(hits, 4);
    expect(streams, 1);
  });
  test('a proxy cannot redirect playback to a different origin', () async {
    useProxy();
    mode = 'external';
    await verify(await launch(), 77, 'not run (refused cross-origin redirect)');
    expect(hits, 4);
    expect(streams, 1);
  });
  test('a managed refusal never falls back to the reachable origin', () async {
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => origin.close(force: true));
    var direct = 0;
    origin.listen((request) {
      direct++;
      request.response.statusCode = 403;
      unawaited(request.response.close());
    });
    useProxy();
    env['XTREAM_BASE_URL'] = 'http://127.0.0.1:${origin.port}';
    mode = 'restricted';
    await verify(await launch(), 77, 'not run (refused restricted)');
    expect(hits, 4);
    expect(streams, 1);
    expect(direct, 0);
  });
  test('the managed bypass list applies to both clients', () async {
    env['http_proxy'] = 'http://127.0.0.1:1';
    env['no_proxy'] = '127.0.0.1';
    mode = 'limit';
    await verify(await launch(), 77, 'not run (refused rate limit)');
    expect(hits, 4);
    expect(streams, 1);
  });
  test('a short feed ending before the target is not a pass', () async {
    await generateStream(1);
    await verify(await launch(), 1, 'failed (ended)');
    expect(streams, 1);
  });
  test('one generated stream advances through the standalone player', () async {
    await generateStream(6);
    await verify(await launch(), 0, 'passed');
    expect(hits, 4);
    expect(streams, 1);
  });
}
