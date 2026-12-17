import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

const _actions = [
  null,
  'get_live_categories',
  'get_live_streams',
  'get_vod_categories',
  'get_vod_streams',
  'get_series_categories',
  'get_series',
];
const _user = 'synthetic+user&';
const _password = 'hidden ?&+ç';
const _title = 'private-marker';
const _passed =
    'Authentication passed\nLive catalogue passed\n'
    'Movie catalogue passed\nSeries catalogue passed\n';

void main() {
  late Directory sandbox;
  late HttpServer server;
  late Map<String, String> environment;
  late List<String?> history;
  late String redirect;
  late int forwarded;
  late bool valid, sawDatabase;
  late String mode;
  late Completer<void> hanging;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('provider_test_');
    addTearDown(() => sandbox.delete(recursive: true));
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final foreign = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => foreign.close(force: true));
    redirect = 'http://127.0.0.1:${foreign.port}/foreign';
    forwarded = 0;
    foreign.listen((request) {
      forwarded++;
      request.response.close();
    });
    environment = {
      'TMPDIR': sandbox.path,
      'XTREAM_BASE_URL': 'http://127.0.0.1:${server.port}/base/',
      'XTREAM_USERNAME': _user,
      'XTREAM_PASSWORD': _password,
    };
    mode = 'active';
    history = [];
    valid = true;
    sawDatabase = false;
    hanging = Completer<void>();
    server.listen((request) async {
      final query = request.uri.queryParameters;
      final action = query['action'];
      history.add(action);
      valid =
          valid &&
          request.method == 'GET' &&
          request.uri.path == '/base/player_api.php' &&
          query['username'] == _user &&
          query['password'] == _password &&
          query.length == (action == null ? 2 : 3) &&
          request.uri.queryParametersAll.values.every(
            (list) => list.length == 1,
          );
      final response = request.response;
      if (action == null) {
        if (mode == 'limit') {
          response.statusCode = 429;
        } else {
          response.write(
            jsonEncode({
              'user_info': {
                'auth': mode == 'denied' ? 0 : 1,
                'status': 'Active',
                'active_cons': switch (mode) {
                  'busy' => '1',
                  'numeric' => 1.0,
                  'decimal' => '1.0',
                  'invalid' => 'unavailable',
                  _ => 0,
                },
                'max_connections': '1',
              },
            }),
          );
        }
      } else if (action.endsWith('_categories')) {
        sawDatabase = sandbox
            .listSync(recursive: true)
            .any((file) => file.path.endsWith('catalogue.sqlite'));
        response.write('[{"category_id":1,"category_name":"$_title"}]');
      } else if (action == 'get_live_streams' && mode == 'cancel') {
        hanging.complete();
        return;
      } else if (action == 'get_live_streams' && mode == 'redirect') {
        response.statusCode = 302;
        response.headers.set('Location', redirect);
      } else if (mode == 'broken') {
        response.contentLength = 500;
        final socket = await response.detachSocket();
        socket.write('[$_title');
        await socket.flush();
        socket.destroy();
        return;
      } else if (mode == 'malformed') {
        response.write(
          '{"error":"$_title ${Uri.encodeQueryComponent(_password)}"}',
        );
      } else if (mode == 'empty') {
        response.write('[]');
      } else {
        final id = action == 'get_series' ? 'series_id' : 'stream_id';
        response.write(
          '[{"$id":1,"category_id":"1","name":"$_title // sample"}]',
        );
      }
      await response.close();
    });
  });

  Future<void> run(
    int status,
    String expected,
    int requests, {
    List<String> arguments = const [],
  }) async {
    final path = File('../../build/provider/bundle/bin/xtream_provider')
        .absolute
        .path;
    final process = await Process.start(
      path,
      arguments,
      workingDirectory: sandbox.path,
      environment: environment,
      includeParentEnvironment: false,
    );
    final output = process.stdout.transform(utf8.decoder).join();
    final errors = process.stderr.transform(utf8.decoder).join();
    if (mode == 'cancel') {
      await hanging.future.timeout(const Duration(seconds: 5));
      process.kill(ProcessSignal.sigterm);
    }
    final result = await process.exitCode.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        process.kill();
        fail('Provider check timed out');
      },
    );
    final out = await output;
    final err = await errors;
    // Never repeat leaked values in test failure diagnostics.
    for (final marker in [
      _user,
      _password,
      _title,
      '127.0.0.1',
      'player_api.php',
      'user_info',
      'http:',
    ]) {
      for (final value in [
        marker,
        Uri.encodeQueryComponent(marker),
        Uri.encodeComponent(marker),
      ]) {
        expect(
          (out + err).contains(value),
          isFalse,
          reason: 'Output leaked private data',
        );
      }
    }
    expect(err.isEmpty, isTrue);
    expect(out, expected);
    expect(result, status);
    expect(valid, isTrue);
    expect(history, _actions.take(requests));
    expect(forwarded, 0);
    expect(sawDatabase, requests > 1);
    expect(
      sandbox.listSync(recursive: true).isEmpty,
      isTrue,
      reason: 'Unexpected test artifacts',
    );
  }

  test(
    'trusted configuration automatically checks exactly seven metadata calls',
    () => run(0, _passed, 7),
  );
  test('valid empty snapshots are readable', () async {
    mode = 'empty';
    await run(0, _passed.replaceAll('catalogue passed', 'catalogue empty'), 7);
  });
  test('missing configuration skips without requests', () async {
    environment.clear();
    await run(
      77,
      'Provider not run (missing XTREAM_BASE_URL, XTREAM_USERNAME, XTREAM_PASSWORD)\n',
      0,
    );
  });
  test('partial configuration identifies only missing keys', () async {
    environment['XTREAM_PASSWORD'] = ' ';
    await run(77, 'Provider not run (missing XTREAM_PASSWORD)\n', 0);
  });
  for (final flag in ['CI', 'GITHUB_ACTIONS']) {
    test('refuses real validation under $flag', () async {
      environment[flag] = 'true';
      await run(64, 'Provider not run (refused)\n', 0);
    });
  }
  test(
    'refuses arguments',
    () => run(64, 'Provider not run (refused)\n', 0, arguments: ['unexpected']),
  );
  for (final entry in {
    'busy': 'stopped (busy)',
    'numeric': 'stopped (busy)',
    'decimal': 'stopped (busy)',
    'invalid': 'failed (malformed)',
    'limit': 'failed (unreachable)',
    'denied': 'failed (rejected)',
  }.entries) {
    test('stops after authentication on ${entry.key}', () async {
      mode = entry.key;
      await run(1, 'Authentication ${entry.value}\n', 1);
    });
  }
  for (final entry in {
    'redirect': 'blocked',
    'malformed': 'malformed',
    'broken': 'unreachable',
    'cancel': 'cancelled',
  }.entries) {
    test('redacts and cleans up on ${entry.key}', () async {
      mode = entry.key;
      await run(
        1,
        'Authentication passed\nLive catalogue failed (${entry.value})\n',
        3,
      );
    });
  }
}
