import 'dart:async';
import 'dart:io';

import 'package:network_core/network_core.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/protected_media.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';

void main() {
  late ScriptedPlayer engine;
  late HttpServer server;
  late Uri root;
  late Tune tune;
  late OriginPolicy policy;
  late MediaSource source;
  late void Function(HttpRequest request) respond;
  late List<String> paths;

  setUp(() async {
    engine = ScriptedPlayer();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    root = Uri.parse('http://127.0.0.1:${server.port}/private-marker');
    policy = OriginPolicy(consentedHttp: [root]);
    paths = [];
    server.listen((request) {
      paths.add(request.uri.path);
      respond(request);
    });
    addTearDown(() => server.close(force: true));
    addTearDown(engine.dispose);
  });

  Future<void> resolve(StreamFormat format) async {
    final kind = switch (format) {
      StreamFormat.hls || StreamFormat.transportStream => MediaKind.live,
      _ => MediaKind.onDemand,
    };
    await engine.open(kind, (active) async {
      tune = active;
      return source = MediaSource(root, format, permitsHandoff: (_) => false);
    });
  }

  ProtectedMedia cursor() => ProtectedMedia(tune, policy, source);

  test('refuses unapproved HTTP and stale tunes before dispatch', () async {
    await resolve(StreamFormat.transportStream);
    expect(
      () => ProtectedMedia(tune, OriginPolicy(), source),
      throwsA(PlayerFailure.refused),
    );
    engine.stop();
    expect(cursor, throwsA(PlayerFailure.cancelled));
    expect(paths, isEmpty);
  });

  test('one cursor and one request until a validated file seek', () async {
    final ranges = <String?>[];
    respond = (request) {
      final range = request.headers.value(HttpHeaders.rangeHeader);
      ranges.add(range);
      final reply = request.response;
      if (range == null) {
        reply.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        reply.contentLength = 6;
        reply.add([0, 1, 2, 3, 4, 5]);
      } else {
        reply.statusCode = HttpStatus.partialContent;
        reply.headers.set(HttpHeaders.contentRangeHeader, 'bytes 4-5/6');
        reply.add([4, 5]);
      }
      unawaited(reply.close());
    };
    await resolve(StreamFormat.mp4);
    final input = cursor();
    expect(cursor, throwsA(PlayerFailure.unavailable));
    await expectLater(input.read(0, 1), throwsA(PlayerFailure.unavailable));
    expect(await input.start(), 6);
    await expectLater(input.start(), throwsA(PlayerFailure.unavailable));
    for (final (offset, count) in [(-1, 1), (7, 1), (1, 0), (1, 65537)]) {
      await expectLater(
        input.read(offset, count),
        throwsA(PlayerFailure.unsupported),
      );
    }
    final head = await input.read(0, 1);
    expect(head, [0]);
    expect(head!.buffer.lengthInBytes, 1);
    expect(await input.read(1, 1), [1]);
    expect(await input.read(4, 65536), [4, 5]);
    expect(await input.read(6, 1), isNull);
    expect(ranges, [null, 'bytes=4-']);
    input.close();
    input.close();
    expect(cursor, throwsA(PlayerFailure.unavailable));
    await expectLater(input.read(0, 1), throwsA(PlayerFailure.cancelled));
  });

  test('an ignored range is terminal and keeps the typed cause', () async {
    respond = (request) {
      request.response
        ..contentLength = 3
        ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..add([1, 2, 3]);
      unawaited(request.response.close());
    };
    await resolve(StreamFormat.mkv);
    final input = cursor();
    expect(await input.start(), 3);
    await expectLater(input.read(1, 2), throwsA(PlayerFailure.transport));
    expect(input.inputProblem, (
      operation: InputOperation.range,
      stage: InputStage.response,
      cause: InputCause.range,
    ));
    await expectLater(input.read(0, 1), throwsA(PlayerFailure.cancelled));
    expect(paths, hasLength(2));
  });

  test('only media bytes follow the validated HLS redirect', () async {
    respond = (request) {
      final reply = request.response;
      switch (request.uri.path) {
        case '/private-marker':
          reply.statusCode = HttpStatus.found;
          reply.headers.set(HttpHeaders.locationHeader, '/next/index.m3u8');
        case '/next/index.m3u8':
          reply.write(
            '#EXTM3U\n#EXTINF:2,private-marker\na.ts\n'
            '#EXTINF:2,\nb.ts\n#EXT-X-ENDLIST\n',
          );
        case '/next/a.ts':
          reply.add([1]);
        case '/next/b.ts':
          reply.add([2]);
        default:
          fail('unexpected request');
      }
      unawaited(reply.close());
    };
    await resolve(StreamFormat.hls);
    final input = cursor();
    expect(await input.start(), -1);
    await expectLater(input.read(1, 3), throwsA(PlayerFailure.unsupported));
    expect(await input.read(0, 3), [1]);
    expect(await input.read(1, 3), [2]);
    expect(await input.read(2, 3), isNull);
    expect(paths, [
      '/private-marker',
      '/next/index.m3u8',
      '/next/a.ts',
      '/next/b.ts',
    ]);
  });

  for (final redirect in [true, false]) {
    test(
      'foreign ${redirect ? "redirect" : "segment"} never gets traffic',
      () async {
        final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => other.close(force: true));
        other.listen((_) => fail('foreign request'));
        final target = root.replace(port: other.port);
        respond = (request) {
          final reply = request.response;
          if (redirect) {
            reply.statusCode = HttpStatus.found;
            reply.headers.set(HttpHeaders.locationHeader, target.toString());
          } else {
            reply.write('#EXTM3U\n#EXTINF:1,\nlocal.ts\n#EXTINF:1,\n$target\n');
          }
          unawaited(reply.close());
        };
        await resolve(StreamFormat.hls);
        final input = cursor();
        await expectLater(
          input.start(),
          throwsA(
            redirect ? PlayerFailure.redirectBlocked : PlayerFailure.refused,
          ),
        );
        expect(
          input.inputProblem?.cause,
          redirect ? InputCause.address : InputCause.segment,
        );
        expect(
          '${input.inputProblem} $input',
          isNot(contains('private-marker')),
        );
        expect(paths, ['/private-marker']);
      },
    );
  }

  test('unsupported playlist does not expose key data or fall back', () async {
    respond = (request) {
      request.response.write(
        '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="private-marker"\n',
      );
      unawaited(request.response.close());
    };
    await resolve(StreamFormat.hls);
    final input = cursor();
    await expectLater(input.start(), throwsA(PlayerFailure.unsupported));
    expect(input.unsupported?.cause, UnsupportedCause.key);
    expect(paths, ['/private-marker']);
  });

  for (final opening in [true, false]) {
    test(
      'replacement cancels a blocked ${opening ? "open" : "pull"}',
      () async {
        final requested = Completer<HttpResponse>();
        respond = (request) => requested.complete(request.response);
        await resolve(StreamFormat.transportStream);
        final input = cursor();
        final openingResult = input.start();
        final reply = await requested.future;
        Future<Object?> pending = openingResult;
        if (!opening) {
          reply.bufferOutput = false;
          reply.add([1]);
          await reply.flush();
          expect(await openingResult, -1);
          expect(await input.read(0, 1), [1]);
          pending = input.read(1, 1);
        }
        await expectLater(input.read(0, 1), throwsA(PlayerFailure.unavailable));
        final cancelled = expectLater(
          pending.timeout(const Duration(seconds: 2)),
          throwsA(PlayerFailure.cancelled),
        );
        await resolve(StreamFormat.transportStream);
        await cancelled;
        expect(input.inputProblem, isNull);
        expect(paths, hasLength(1));
      },
    );
  }
}
