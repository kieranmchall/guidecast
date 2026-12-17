import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

void main() {
  for (final mode in [
    'plain',
    'gzip',
    'broken',
    'redirect',
    'denied',
    'missing',
    'CI',
  ]) {
    test('bounded guide command, $mode', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      const name = 'test &+';
      const secret = 'fixture ?%';
      var requests = 0;
      var valid = true;
      final sandbox = await Directory.systemTemp.createTemp('guide_test_');
      addTearDown(() => sandbox.delete(recursive: true));
      server.listen((request) async {
        requests++;
        final query = request.uri.queryParameters;
        valid =
            valid &&
            request.method == 'GET' &&
            request.uri.path == '/base/xmltv.php' &&
            query.length == 2 &&
            query['username'] == name &&
            query['password'] == secret;
        final response = request.response;
        if (mode == 'redirect') {
          response.statusCode = 302;
          response.headers.set('Location', '/forbidden');
        } else if (mode == 'denied') {
          response.statusCode = 401;
        } else {
          const xml =
              '<tv><channel id="a"/><programme channel="a" start="20260101120000 +0000" stop="20260101130000 +0000"><title>Private marker</title></programme></tv>';
          final payload = utf8.encode(
            mode == 'broken' ? xml.substring(0, xml.length - 6) : xml,
          );
          response.add(mode == 'gzip' ? gzip.encode(payload) : payload);
        }
        await response.close();
      });
      final executable = File('../../build/guide/bundle/bin/provider_guide')
          .absolute
          .path;
      final result = await Process.run(
        executable,
        [],
        workingDirectory: sandbox.path,
        includeParentEnvironment: false,
        environment: {
          'TMPDIR': sandbox.path,
          'XTREAM_BASE_URL': 'http://127.0.0.1:${server.port}/base/',
          'XTREAM_USERNAME': name,
          if (mode != 'missing') 'XTREAM_PASSWORD': secret,
          if (mode == 'CI') 'CI': '1',
        },
      );
      final (code, out) = switch (mode) {
        'CI' => (64, 'Guide not run (refused)'),
        'missing' => (77, 'Guide not run (unconfigured)'),
        'redirect' => (1, 'Guide failed (unavailable)'),
        'denied' => (1, 'Guide failed (denied)'),
        'broken' => (1, 'Guide failed (document)'),
        _ => (0, 'Guide passed'),
      };
      expect(result.exitCode, code);
      expect(
        result.stderr == '' && result.stdout == '$out\n',
        isTrue,
        reason: 'unexpected diagnostic',
      );
      expect(requests, code == 64 || code == 77 ? 0 : 1);
      expect(valid, isTrue);
      expect(sandbox.listSync(), isEmpty);
    });
  }
}
