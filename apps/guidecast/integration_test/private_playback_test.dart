import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:test/test.dart';

import 'private_playback.dart';
import 'private_playback_fixture.dart' show alternateHost, simulatedHost;

const _head = '0000000000000000000000000000000000000000';

void main() {
  test('audio focus failures preserve the fixed verifier vocabulary', () {
    final causes = PlayerFailure.values.where(
      (cause) => cause.name.startsWith('focus'),
    );
    expect(causes, hasLength(8));
    for (final cause in causes) {
      expect(playbackFailure(cause, false), Outcome.failed);
      expect(playbackFailure(cause, null), Outcome.failed);
    }
  });
  test('output failure categories remain distinct and contain no raw text', () {
    final causes = PlayerFailure.values.where(
      (cause) =>
          cause.name.startsWith('video') &&
          cause != PlayerFailure.videoConversion,
    );
    expect(causes, hasLength(7));
    for (final seek in [null, false, true]) {
      expect(
        playbackFailure(PlayerFailure.videoConversion, seek),
        Outcome.videoOutput,
      );
    }
    for (final cause in causes) {
      expect(playbackFailure(cause, false).name, cause.name);
      expect(playbackFailure(cause, null).name, cause.name);
    }
    expect(playbackFailure(PlayerFailure.decode, false), Outcome.seekCommand);
  });
  final executable = File(
    '../../build/private-fixture/bundle/bin/private_playback_fixture',
  ).absolute.path;
  late Directory home;
  late Map<String, String> env;
  late HttpServer server;
  late String mode;
  const mediaFailures = {
    'limit': (status: 429, exit: 1, result: Outcome.backoff),
    'unauthenticated': (
      status: 401,
      exit: 1,
      result: Outcome.playerAuthentication,
    ),
    'denied': (status: 403, exit: 64, result: Outcome.refused),
    'failure': (status: 503, exit: 1, result: Outcome.transport),
  };
  const seriesActions = [
    'get_series_categories',
    'get_series',
    'get_series_info',
  ];
  final denials = {
    for (final (name, fields) in [
      ('deniedStatus', {'status': ' DENIED '}),
      ('scalarCode', {'errors': 403}),
      ('scalarStringCode', {'errors': '401'}),
      (
        'arrayCode',
        {
          'errors': [401],
        },
      ),
      (
        'arrayStringCode',
        {
          'errors': ['403'],
        },
      ),
      ('unauthorized', {'status': ' Unauthorized '}),
      ('forbidden', {'status': ' fOrBiDdEn '}),
      (
        'falseAuth',
        {
          'user_info': {'auth': ' FaLsE '},
        },
      ),
      (
        'errorArray',
        {
          'errors': [
            {'code': 500},
            {'code': 403},
          ],
        },
      ),
      (
        'errorMap',
        {
          'errors': {'code': ' 403 '},
        },
      ),
    ]) ...{
      '${name}Empty': {...fields, 'episodes': <Object?>[]},
      '${name}Usable': {
        ...fields,
        'episodes': [
          {'id': 10, 'container_extension': 'mkv'},
        ],
      },
    },
  };
  const changes = {'changeHost', 'changePort', 'changeScheme'};
  const secondSeries = {'selectSecond', 'delegatedSecond', 'rotateSecond'};
  const rotation = {'rotateMovie', 'rotateSecond', 'rotateOnward'};
  var rotatedReads = 0;
  final requests = <String>[];
  final seriesLookups = <String?>[];
  (String, String)? metadataError;
  late int auth, hits, streams, ranges, initialRanges;
  late Map<String, Object?> Function(int attempt) activity;
  late Completer<void> opened;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('playback_fixture_');
    addTearDown(() => home.delete(recursive: true));
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    env = {
      'HOME': home.path,
      if (Platform.environment['LD_LIBRARY_PATH'] case final path?)
        'LD_LIBRARY_PATH': path,
      'GUIDECAST_PLAYBACK_CASE': 'liveTs',
      'GUIDECAST_REVIEW_HEAD': _head,
      'XTREAM_BASE_URL': 'http://127.0.0.1:${server.port}',
      'XTREAM_USERNAME': 'example-user',
      'XTREAM_PASSWORD': 'example-secret',
    };
    mode = 'normal';
    requests.clear();
    rotatedReads = 0;
    seriesLookups.clear();
    metadataError = null;
    auth = hits = streams = ranges = initialRanges = 0;
    opened = Completer<void>();
    activity = (_) => {'active_cons': 0};
    server.listen((request) async {
      hits++;
      final reply = request.response;
      try {
        final path = request.uri.path;
        if (path == '/player_api.php') {
          final action = request.uri.queryParameters['action'];
          if (action == null) {
            auth++;
            if (mode == 'unreachable') reply.statusCode = 503;
            if (mode == 'loginRedirect' ||
                mode == 'preTuneRedirect' && auth == 2) {
              reply.statusCode = 302;
              reply.headers.set('location', '/fixture-redirect');
            }
            if (mode == 'preTuneDenied' && auth == 2) reply.statusCode = 401;
          }
          if (action != null) {
            requests.add(action);
            if (action == seriesActions.last) {
              seriesLookups.add(request.uri.queryParameters['series_id']);
            }
            if (metadataError case (final failedAction, final failure)
                when action == failedAction) {
              switch (failure) {
                case 'denied':
                  reply.statusCode = 403;
                case 'blocked':
                  reply.statusCode = 302;
                  reply.headers.set('location', '/fixture-blocked');
                case 'unavailable':
                  reply.statusCode = 503;
              }
              reply.write(switch (failure) {
                'oversized' =>
                  '{"episodes":[],"fixture-pad":"${'x' * (512 * 1024)}"}',
                'mismatch' => '{"series_id":999,"episodes":[]}',
                'falseSuccess' => '{"success":" fALSe ","episodes":[]}',
                _ when denials.containsKey(failure) => jsonEncode(
                  denials[failure],
                ),
                'falseStatus' => '{"status":false,"episodes":[]}',
                'falseStringStatus' => '{"status":" False ","episodes":[]}',
                'zeroStatus' => '{"status":0,"episodes":[]}',
                'statusDenied' => '{"status":403,"episodes":[]}',
                'serverError' => '{"code":500,"episodes":[]}',
                'reportedErrors' =>
                  '{"errors":["fixture-error"],"episodes":{}}',
                'absent' => '{"info":{"plot":"fixture-show"}}',
                'null' => '{"episodes":null}',
                'string' => '{"episodes":"fixture-invalid"}',
                'invalidRow' => '{"episodes":[{"title":"fixture-invalid"}]}',
                'unknown' => '{"message":"fixture-unknown"}',
                'errorEnvelope' => '{"error":"fixture-unavailable"}',
                'errorWithEmpty' =>
                  '{"error":{"message":"fixture-error"},"episodes":[]}',
                'unsuccessful' => '{"success":false,"episodes":{}}',
                'denialWithEmpty' =>
                  '{"user_info":{"auth":0},"error":true,"episodes":[]}',
                'denialCode' => '{"error":{"code":403},"episodes":{}}',
                _ => 'fixture-invalid-data',
              });
              await reply.close();
              return;
            }
          }
          reply.write(switch (action) {
            null
                when mode == 'malformed' ||
                    mode == 'preTuneMalformed' && auth == 2 =>
              'fixture-invalid-body',
            null
                when mode == 'underflow' ||
                    mode == 'preTuneUnderflow' && auth == 2 =>
              '{"user_info":{"auth":1,"status":"Active","active_cons":1e-500}}',
            null => jsonEncode({
              'message': 'fixture-auth-message',
              'user_info': {
                'auth': mode == 'reject' || mode == 'preTuneReject' && auth == 2
                    ? 0
                    : 1,
                'status': mode == 'expired' ? 'Expired' : 'Active',
                ...activity(auth),
              },
            }),
            'get_live_streams' =>
              mode == 'empty'
                  ? '[]'
                  : '[{"stream_id":7,"name":"fixture-title"}]',
            'get_vod_streams' => '[{"stream_id":8,"name":"fixture-film","container_extension":"mp4"}]',
            'get_series'
                when metadataError != null ||
                    secondSeries.contains(mode) ||
                    mode == 'emptyList' ||
                    mode == 'emptyMap' =>
              jsonEncode([
                for (var i = 1; i <= 6; i++)
                  {'series_id': i, 'name': 'fixture-show-$i'},
              ]),
            'get_series' => '[{"series_id":9,"name":"fixture-show"}]',
            'get_series_info'
                when seriesLookups.last == '1' && secondSeries.contains(mode) =>
              '{"info":{"plot":"fixture-unavailable"}}',
            'get_series_info' when mode == 'emptyList' =>
              '{"episodes":[],"errors":[]}',
            'get_series_info' when mode == 'emptyMap' => '{"episodes":{}}',
            'get_series_info' => '{"episodes":[{"id":10,"title":"fixture-episode","container_extension":"mkv"}]}',
            'get_live_categories' ||
            'get_vod_categories' ||
            'get_series_categories' => '[]',
            _ => throw StateError('Unexpected metadata request'),
          });
        } else {
          expect(auth, 2);
          streams++;
          expect(request.headers.value('cookie') == null, isTrue);
          expect(request.headers.value('authorization') == null, isTrue);
          expect(request.headers.value('referer') == null, isTrue);
          expect(
            request.headers.value('accept-encoding') == 'identity',
            isTrue,
          );
          if (!opened.isCompleted) opened.complete();
          if (mode == 'hold') return;
          final rangeRedirect =
              request.headers.value('range') != null && path != '/ticket';
          if (rangeRedirect && rotation.contains(mode)) {
            reply.statusCode = 302;
            reply.headers.set(
              'location',
              Uri(
                scheme: 'http',
                host: alternateHost,
                port: server.port,
                path: '/ticket',
              ).toString(),
            );
          } else if (rangeRedirect &&
              mode == 'changeHost' &&
              path != '/fixture-hop') {
            // Even a same-origin intermediate response cannot change hosts.
            reply.statusCode = 302;
            reply.headers.set('location', '/fixture-hop');
          } else if (rangeRedirect && changes.contains(mode) ||
              mode == 'onward' && path == '/ticket') {
            // Still a syntactically valid public candidate, but a different
            // origin. The loopback fixture also forbids dialing another port.
            reply.statusCode = 302;
            reply.headers.set(
              'location',
              Uri(
                scheme: mode == 'changeScheme' ? 'https' : 'http',
                host: mode == 'changeHost' ? alternateHost : simulatedHost,
                port: mode == 'onward' || mode == 'changePort'
                    ? 1
                    : server.port,
                path: '/fixture-refused',
              ).toString(),
            );
          } else if ((mode == 'delegated' ||
                  changes.contains(mode) ||
                  rotation.contains(mode) ||
                  mode == 'onward' ||
                  mode == 'delegatedSecond' ||
                  mode == 'denyRange' ||
                  mode == 'directRange' &&
                      request.headers.value('range') == null) &&
              path != '/ticket') {
            reply.statusCode = 302;
            reply.headers.set(
              'location',
              Uri(
                scheme: 'http',
                host: simulatedHost,
                port: server.port,
                path: '/ticket',
              ).toString(),
            );
          } else if (mode == 'malformedRedirect' ||
              mode == 'unsafe' ||
              mode == 'missingLocation' ||
              mode == 'emptyLocation' ||
              mode == 'loop') {
            reply.statusCode = 302;
            if (mode != 'missingLocation') {
              reply.headers.set('location', switch (mode) {
                'malformedRedirect' => '/fixture-bad%ZZ',
                'unsafe' => '/fixture-private?hidden',
                'loop' => '/fixture-again',
                _ => '',
              });
            }
          } else if (mode == 'redirect') {
            reply.statusCode = 302;
            reply.headers.set('location', 'http://127.0.0.1:1/forbidden');
          } else if (mediaFailures[mode] case final failure?) {
            reply.statusCode = failure.status;
            reply.write('fixture-body');
          } else if (mode == 'live404' || mode == 'live415') {
            reply.statusCode = mode == 'live404' ? 404 : 415;
            reply.write('fixture-private');
          } else if (mode == 'emptyTs') {
            reply.contentLength = 0;
          } else if (mode == 'badHeader') {
            reply.write('fixture-private');
          } else if (mode == 'tooLarge') {
            reply.write('x' * (1024 * 1024 + 1));
          } else if (mode == 'master' || mode == 'feature') {
            reply.write('#EXTM3U\n');
            reply.write(
              mode == 'master'
                  ? '#EXT-X-STREAM-INF:fixture-private\n'
                  : '#EXT-X-FIXTURE:fixture-private\n',
            );
          } else if (path.endsWith('7.m3u8')) {
            reply.write(
              '#EXTM3U\n#EXT-X-TARGETDURATION:8\n#EXTINF:8,\n/part.ts\n#EXT-X-ENDLIST\n',
            );
          } else {
            if (path == '/ticket' && rotation.contains(mode)) {
              final range = request.headers.value('range');
              expect(range, isNotNull);
              final opening = range == 'bytes=0-';
              expect(
                request.headers.host ==
                    (opening ? simulatedHost : alternateHost),
                isTrue,
              );
              expect(request.uri.hasQuery, isFalse);
              expect(request.headers.value('authorization') == null, isTrue);
              expect(request.headers.value('cookie') == null, isTrue);
              if (!opening) rotatedReads++;
              if (!opening && mode == 'rotateOnward') {
                // Even the opening host cannot be reselected by another
                // media server. Only the provider can authorise a handoff.
                reply.statusCode = 302;
                reply.headers.set(
                  'location',
                  Uri(
                    scheme: 'http',
                    host: simulatedHost,
                    port: server.port,
                    path: '/ticket',
                  ).toString(),
                );
                await reply.close();
                return;
              }
            }
            final name = switch (path) {
              '/ticket' =>
                env['GUIDECAST_PLAYBACK_CASE']!.startsWith('movie')
                    ? 'fixture.mp4'
                    : 'fixture.mkv',
              '/part.ts' ||
              '/live/example-user/example-secret/7.ts' => 'fixture.ts',
              '/movie/example-user/example-secret/8.mp4' => 'fixture.mp4',
              '/series/example-user/example-secret/10.mkv' => 'fixture.mkv',
              _ => throw StateError('Unexpected media request'),
            };
            final file = File('${home.path}/$name');
            final length = await file.length();
            var start = 0;
            if (request.headers.value('range') case final range?) {
              start = int.parse(range.substring(6, range.length - 1));
              if (start == 0) {
                initialRanges++;
              } else {
                ranges++;
                if (mode == 'denyRange') {
                  reply.statusCode = 403;
                  await reply.close();
                  return;
                }
              }
              reply.statusCode = 206;
              reply.headers.set(
                'content-range',
                'bytes $start-${length - 1}/$length',
              );
            }
            reply.contentLength = length - start;
            // Delegated targets prove range support through the response.
            if (path != '/ticket') reply.headers.set('accept-ranges', 'bytes');
            await for (final bytes in file.openRead(start)) {
              reply.add(bytes);
              await reply.flush();
              if (!name.endsWith('ts')) {
                await Future<void>.delayed(const Duration(milliseconds: 80));
              }
            }
          }
        }
        await reply.close();
      } on IOException {
        // A cancelled stream can close while the fixture is still sending.
      }
    });
  });
  Future<Process> start() => Process.start(
    executable,
    const [],
    workingDirectory: home.path,
    environment: env,
    includeParentEnvironment: false,
  );
  Future<void> verify(
    Process process,
    int status,
    Outcome expected, {
    String? redirect,
    String? unsupported,
  }) async {
    final raw = process.stdout.transform(utf8.decoder).join();
    final errors = process.stderr.transform(utf8.decoder).join();
    final code = await process.exitCode.timeout(
      const Duration(seconds: 24),
      onTimeout: () {
        process.kill();
        fail('Did not stop in time');
      },
    );
    final line = await raw;
    final stderr = await errors;
    for (final marker in [
      'example-user',
      'example-secret',
      'fixture-',
      simulatedHost,
      alternateHost,
      '/ticket',
      '127.0.0.1',
      'player_api',
      'user_info',
      'active_cons',
      'SignInFailure',
      'FormatException',
      'ImportFailure',
      'get_series',
      'series_id',
    ]) {
      expect(line.contains(marker) || stderr.contains(marker), isFalse);
    }
    final data = jsonDecode(line) as Map<String, dynamic>;
    expect(
      data.keys,
      unorderedEquals([
        'revision',
        'case',
        'decoded',
        'advanced',
        'audio',
        'cleanup',
        'result',
      ]),
    );
    expect(data['revision'], _head);
    expect(data['case'], env['GUIDECAST_PLAYBACK_CASE']);
    if (redirect != null) expect(expected, Outcome.blockedRedirect);
    if (unsupported != null) expect(expected, Outcome.unsupported);
    expect(data['result'], unsupported ?? redirect ?? expected.name);
    expect(data['cleanup'], isTrue);
    for (final key in ['decoded', 'advanced', 'audio']) {
      expect(data[key], isA<bool>());
      if (expected == Outcome.passed) expect(data[key], isTrue);
      if (streams == 0) expect(data[key], isFalse);
    }
    if (changes.contains(mode) || mode == 'rotateOnward') {
      expect(data['audio'], isTrue);
      expect(data['decoded'], isFalse);
      expect(data['advanced'], isFalse);
    }
    expect(code, status);
  }

  for (final scenario in [
    'CI',
    'GITHUB_ACTIONS',
    'stale',
    'missing',
    'invalid',
    'http_proxy',
    'HTTPS_PROXY',
  ]) {
    test('refuses $scenario before networking', () async {
      if (scenario == 'stale') {
        env['GUIDECAST_REVIEW_HEAD'] = '1' * 40;
      } else if (scenario == 'missing') {
        env.remove('XTREAM_PASSWORD');
      } else if (scenario == 'invalid') {
        env['XTREAM_BASE_URL'] = "${env['XTREAM_BASE_URL']}?fixture-invalid";
      } else {
        env[scenario] = 'true';
      }
      final (code, reason) = switch (scenario) {
        'stale' => (64, Outcome.stale),
        'missing' => (77, Outcome.configuration),
        'invalid' => (77, Outcome.invalidConfiguration),
        'http_proxy' || 'HTTPS_PROXY' => (77, Outcome.routing),
        _ => (64, Outcome.refused),
      };
      await verify(await start(), code, reason);
      expect(hits, 0);
    });
  }
  for (final (scenario, attempts, reason) in [
    ('reject', 1, Outcome.initialLoginRejected),
    ('expired', 1, Outcome.initialLoginExpired),
    ('malformed', 1, Outcome.initialLoginMalformed),
    ('unreachable', 1, Outcome.initialLoginUnreachable),
    ('loginRedirect', 1, Outcome.initialLoginRedirect),
    ('preTuneRedirect', 2, Outcome.preTuneLoginRedirect),
    ('preTuneReject', 2, Outcome.preTuneLoginRejected),
    ('preTuneDenied', 2, Outcome.preTuneLoginRejected),
    ('preTuneMalformed', 2, Outcome.preTuneLoginMalformed),
  ]) {
    test('stops at the failed login on $scenario', () async {
      mode = scenario;
      await verify(await start(), 1, reason);
      expect(auth, attempts);
      if (attempts == 1) expect(hits, 1);
      expect(streams, 0);
    });
  }
  test(
    'catalogue setup and publication errors stay separate from requests',
    () {
      expect(
        catalogueFailure(null, ImportFailure.denied),
        Outcome.catalogueSetup,
      );
      for (final stage in CatalogueStage.values) {
        expect(
          catalogueFailure(stage, ImportFailure.storage),
          Outcome.catalogueStorage,
        );
      }
      expect(
        catalogueFailure(
          CatalogueStage.publication,
          ImportFailure.unexpectedEmpty,
        ),
        Outcome.catalogueUnexpectedEmpty,
      );
      expect(
        catalogueFailure(CatalogueStage.publication, ImportFailure.malformed),
        Outcome.cataloguePublication,
      );
    },
  );

  for (final (scenario, reasons) in [
    (
      'denied',
      [
        Outcome.groupsDenied,
        Outcome.listingsDenied,
        Outcome.episodeMetadataDenied,
      ],
    ),
    (
      'blocked',
      [
        Outcome.groupsBlocked,
        Outcome.listingsBlocked,
        Outcome.episodeMetadataBlocked,
      ],
    ),
    (
      'unavailable',
      [
        Outcome.groupsUnreachable,
        Outcome.listingsUnreachable,
        Outcome.episodeMetadataUnreachable,
      ],
    ),
    (
      'malformed',
      [
        Outcome.groupsMalformed,
        Outcome.listingsMalformed,
        Outcome.episodeMetadataMalformed,
      ],
    ),
    for (final invalid in [
      'oversized',
      'mismatch',
      'absent',
      'null',
      'string',
      'invalidRow',
      'unknown',
    ])
      (invalid, [null, null, Outcome.episodeMetadataMalformed]),
    for (final error in [
      'errorEnvelope',
      'serverError',
      'reportedErrors',
      'errorWithEmpty',
      'unsuccessful',
      'falseSuccess',
      'falseStatus',
      'falseStringStatus',
      'zeroStatus',
    ])
      (error, [null, null, Outcome.episodeMetadataUnreachable]),
    for (final denial in [
      'denialWithEmpty',
      'denialCode',
      'statusDenied',
      ...denials.keys,
    ])
      (denial, [null, null, Outcome.episodeMetadataDenied]),
  ]) {
    for (final (index, reason) in reasons.indexed) {
      if (reason == null) continue;
      test('episodeHandoff stops on ${reason.name} ($scenario)', () async {
        env['GUIDECAST_PLAYBACK_CASE'] = 'episodeHandoff';
        metadataError = (seriesActions[index], scenario);
        await verify(await start(), 1, reason);
        expect(requests, seriesActions.take(index + 1));
        expect(seriesLookups, index == 2 ? ['1'] : <String>[]);
        expect(hits, index + 2);
        expect(auth, 1);
        expect(streams, 0);
      });
    }
  }

  for (final shape in ['emptyList', 'emptyMap']) {
    test('valid $shape respects the five-title bound', () async {
      env['GUIDECAST_PLAYBACK_CASE'] = 'episodeHandoff';
      mode = shape;
      await verify(await start(), 77, Outcome.missingMedia);
      expect(requests, [
        ...seriesActions.take(2),
        ...List.filled(5, seriesActions.last),
      ]);
      expect(seriesLookups, ['1', '2', '3', '4', '5']);
      expect(hits, 8);
      expect(auth, 1);
      expect(streams, 0);
    });
  }

  for (final (which, selector) in [
    for (final value in ['', '0', '2', '01', '1 ', 'fixture-title'])
      ('episode', value),
    for (final other in [
      'liveTs',
      'liveHls',
      'movie',
      'movieHandoff',
      'movieMp4',
      'movieMkv',
    ])
      (other, '1'),
  ]) {
    test('reject selector "$selector" for $which before networking', () async {
      env['GUIDECAST_PLAYBACK_CASE'] = which;
      env['GUIDECAST_TEST_SECOND_SERIES'] = selector;
      await verify(await start(), 64, Outcome.refused);
      expect(hits, 0);
    });
  }
  test(
    'default stops on absent first details even if the second is usable',
    () async {
      env['GUIDECAST_PLAYBACK_CASE'] = 'episodeHandoff';
      mode = 'selectSecond';
      await verify(await start(), 1, Outcome.episodeMetadataMalformed);
      expect(seriesLookups, ['1']);
      expect(hits, 4);
      expect(auth, 1);
      expect(streams, 0);
    },
  );
  for (final which in [
    'episode',
    'episodeHandoff',
    'episodeMp4',
    'episodeMkv',
  ]) {
    test('$which selected second never falls back after denial', () async {
      env['GUIDECAST_PLAYBACK_CASE'] = which;
      env['GUIDECAST_TEST_SECOND_SERIES'] = '1';
      metadataError = (seriesActions.last, 'denialWithEmpty');
      await verify(await start(), 1, Outcome.episodeMetadataDenied);
      expect(seriesLookups, ['2']);
      expect(requests, seriesActions);
      expect(hits, 4);
      expect(auth, 1);
      expect(streams, 0);
    });
  }
  for (final scenario in ['normal', 'emptyList', 'selectSecond']) {
    test('absent, empty or unsupported second stops on $scenario', () async {
      env['GUIDECAST_PLAYBACK_CASE'] = 'episodeMp4';
      env['GUIDECAST_TEST_SECOND_SERIES'] = '1';
      mode = scenario;
      await verify(await start(), 77, Outcome.missingMedia);
      expect(seriesLookups, scenario == 'normal' ? <String>[] : ['2']);
      expect(hits, scenario == 'normal' ? 3 : 4);
      expect(auth, 1);
      expect(streams, 0);
    });
  }

  test('no stream on empty catalogue', () async {
    mode = 'empty';
    await verify(await start(), 77, Outcome.missingMedia);
    expect(streams, 0);
    expect(auth, 1);
  });

  test('unavailable lock fails before sign-in', () async {
    await Directory('${home.path}/.guidecast-playback.lock').create();
    await verify(await start(), 77, Outcome.localLockUnavailable);
    expect(hits, 0);
  });

  for (final preTune in [false, true]) {
    final stage = preTune ? 'preTune' : 'initial';
    final attempt = preTune ? 2 : 1;
    final invalid = preTune
        ? Outcome.preTuneActivityInvalid
        : Outcome.initialActivityInvalid;
    test('$stage rejects JSON numeric underflow before streaming', () async {
      mode = preTune ? 'preTuneUnderflow' : 'underflow';
      await verify(await start(), 77, invalid);
      expect(auth, attempt);
      expect(streams, 0);
    });
    for (final (label, value, expected) in <(String, Object?, Outcome)>[
      (
        'absent',
        null,
        preTune
            ? Outcome.preTuneActivityMissing
            : Outcome.initialActivityMissing,
      ),
      ('null', null, invalid),
      ('negative', -1, invalid),
      ('fraction', 0.25, invalid),
      ('nonnumeric', 'fixture-private', invalid),
      ('underflow', '1e-500', invalid),
      ('hex', '0x0', invalid),
      ('wrong type', false, invalid),
      (
        'another active client',
        '1.0',
        preTune ? Outcome.preTuneActivityActive : Outcome.initialActivityActive,
      ),
    ]) {
      test('$stage activity stops without retry on $label', () async {
        activity = (number) => number < attempt
            ? {'active_cons': '0.0'}
            : {if (label != 'absent') 'active_cons': value};
        await verify(await start(), 77, expected);
        expect(streams, 0);
        expect(auth, attempt);
        if (!preTune) expect(hits, 1);
      });
    }
  }
  test('redirect diagnostics require consistent fixed categories', () {
    for (final (stage, reason) in [
      (null, MediaRefusal.invalidRedirect),
      (MediaStage.response, null),
      (MediaStage.response, MediaRefusal.tls),
      (MediaStage.connection, MediaRefusal.crossOrigin),
      (MediaStage.response, MediaRefusal.backoff),
      (MediaStage.stream, MediaRefusal.localPolicy),
    ]) {
      expect(
        redirectResult(
          MediaOperation.open,
          stage,
          reason,
          delegatedResponse: false,
        ),
        'blockedRedirect',
      );
    }
    expect(
      redirectResult(
        MediaOperation.read,
        MediaStage.response,
        MediaRefusal.crossOrigin,
        delegatedResponse: null,
      ),
      'blockedRedirect',
    );
    expect(
      redirectResult(
        MediaOperation.seekRead,
        MediaStage.response,
        MediaRefusal.crossOrigin,
        delegatedResponse: true,
        detail: RedirectDetail.providerHostChange,
      ),
      'blockedRedirect',
    );
    expect(
      redirectResult(
        MediaOperation.reposition,
        MediaStage.response,
        MediaRefusal.crossOrigin,
        delegatedResponse: false,
      ),
      'blockedRedirect.reposition.response.provider.crossOrigin',
    );
    expect(
      redirectResult(
        MediaOperation.read,
        MediaStage.response,
        MediaRefusal.invalidRedirect,
        delegatedResponse: true,
      ),
      'blockedRedirect.read.response.delegated.invalidRedirect',
    );
  });
  for (final (scenario, category, count) in [
    ('redirect', 'response.provider.crossOrigin', 1),
    ('malformedRedirect', 'response.provider.invalidRedirect', 1),
    ('unsafe', 'response.provider.sameOriginPolicy.unsafeReference', 1),
    ('missingLocation', 'response.provider.missingRedirect', 1),
    ('emptyLocation', 'response.provider.emptyRedirect', 1),
    ('loop', 'response.provider.redirectLimit', 6),
    ('onward', 'response.delegated.crossOrigin.onwardRedirect', 2),
  ]) {
    test('stop at blocked redirect on $scenario', () async {
      mode = scenario;
      await verify(
        await start(),
        1,
        Outcome.blockedRedirect,
        redirect: 'blockedRedirect.open.$category',
      );
      expect(auth, 2);
      expect(streams, count);
    });
  }
  for (final (scenario, code) in [
    ('live404', 'response.http404'),
    ('live415', 'response.http415'),
    ('badHeader', 'manifest.invalidHeader'),
    ('tooLarge', 'manifest.oversized'),
    ('master', 'manifest.masterPlaylist'),
    ('feature', 'manifest.unknownFeature'),
  ]) {
    test('isolated HLS single request and fixed result $scenario', () async {
      mode = scenario;
      env['GUIDECAST_PLAYBACK_CASE'] = 'liveHls';
      await verify(
        await start(),
        1,
        Outcome.unsupported,
        unsupported: 'unsupported.hls.open.$code',
      );
      expect(auth, 2);
      expect(streams, 1);
    });
  }
  test(
    'isolated TS empty input preserves the fixed result and cleanup',
    () async {
      mode = 'emptyTs';
      await verify(
        await start(),
        1,
        Outcome.unsupported,
        unsupported: 'unsupported.ts.open.startup.emptyInput',
      );
      expect(auth, 2);
      expect(streams, 1);
    },
  );
  for (final entry in mediaFailures.entries) {
    test('one attempt on ${entry.key}', () async {
      mode = entry.key;
      await verify(await start(), entry.value.exit, entry.value.result);
      expect(auth, 2);
      expect(streams, 1);
    });
  }
  test('exclusive lock spans cancellation and cleanup', () async {
    mode = 'hold';
    final first = await start();
    addTearDown(() => first.kill());
    await opened.future.timeout(const Duration(seconds: 8));
    final before = hits;
    await verify(await start(), 77, Outcome.localLockBusy);
    expect(hits, before);
    expect(streams, 1);
    first.kill(ProcessSignal.sigterm);
    await verify(first, 1, Outcome.cancelled);
    mode = 'limit';
    auth = 0;
    await verify(await start(), 1, Outcome.backoff);
    expect(streams, 2);
  });
  test('no frames, stalled time, absent audio and seek jumps cannot pass', () {
    final result = Observation();
    result.sample(Duration.zero, 0);
    result.sample(const Duration(seconds: 3), 0);
    expect(result.result, Outcome.noFrames);
    result.sample(const Duration(seconds: 3), 2);
    result.sample(const Duration(seconds: 3), 4);
    expect(result.result, Outcome.stalled);
    result.sample(const Duration(seconds: 90), 8);
    expect(result.result, Outcome.stalled);
    result.sample(const Duration(seconds: 91), 9);
    result.sample(const Duration(seconds: 92), 10);
    expect(result.result, Outcome.noAudio);
    result.audio = true;
    expect(result.result, Outcome.passed);
    result.reset(10);
    result.sample(const Duration(seconds: 95), 10);
    expect(result.result, Outcome.noFrames);
  });
  group('seek evidence', () {
    late Observation evidence;
    late SeekCheck check;
    late List<Duration> commands;

    Outcome? sample(
      int seconds, {
      bool seekable = true,
      bool? range,
      bool? accepted = true,
      bool reject = false,
      int? frames,
    }) => check.sample(
      Duration(seconds: seconds),
      frames ?? seconds + 2,
      seekable: seekable,
      delegatedOpen: true,
      delegatedRange: range,
      seekAccepted: accepted,
      seek: (position) {
        commands.add(position);
        if (reject) throw StateError('Synthetic command failure');
      },
    );

    setUp(() {
      commands = [];
      evidence = Observation()..audio = true;
      check = SeekCheck(evidence, requiresHandoff: true);
      expect(check.timeout(null, true), Outcome.noFrames);
      expect(sample(0), isNull);
      expect(sample(1), isNull);
      expect(check.timeout(null, true), Outcome.stalled);
      expect(commands, isEmpty);
    });

    test('unreported capability waits without issuing a command', () {
      expect(sample(2, seekable: false), isNull);
      expect(sample(3, seekable: false), isNull);
      expect(commands, isEmpty);
      expect(evidence.result, Outcome.passed);
      expect(check.timeout(null, true), Outcome.seekUnavailable);
    });

    test('a rejected seek command has its own fixed result', () {
      expect(sample(2, reject: true), Outcome.seekCommand);
      expect(commands, [const Duration(seconds: 90)]);
      expect(evidence.result, Outcome.noFrames);
    });

    test('a queued seek needs a successful native command reply', () {
      expect(sample(2), isNull);
      for (var i = 90; i <= 93; i++) {
        expect(sample(i, range: true, accepted: null), isNull);
      }
      expect(evidence.result, Outcome.noFrames);
      expect(check.timeout(true, null), Outcome.seekCommand);
      expect(sample(94, range: true, accepted: false), Outcome.seekCommand);
      expect(check.timeout(true, false), Outcome.seekCommand);
      expect(commands, [const Duration(seconds: 90)]);
    });

    test('initial ranges and unconfirmed seeks cannot prove a range', () {
      expect(sample(2, range: true), isNull);
      for (var i = 90; i <= 93; i++) {
        expect(sample(i), isNull);
      }
      expect(check.timeout(null, true), Outcome.missingRange);
      expect(evidence.result, Outcome.noFrames);
      expect(sample(94, range: false), Outcome.missingRange);
      expect(check.timeout(false, true), Outcome.missingRange);
      expect(commands, [const Duration(seconds: 90)]);
    });

    test('late capability requires fresh frames, advancement and audio', () {
      expect(sample(2, seekable: false), isNull);
      expect(sample(3), isNull);
      expect(sample(4, range: true), isNull);
      expect(sample(90, range: true, frames: 5), isNull);
      expect(evidence.result, Outcome.noFrames);
      expect(check.timeout(true, true), Outcome.postSeekTimeout);
      expect(sample(91, range: true), isNull);
      expect(sample(92, range: true), isNull);
      expect(evidence.result, Outcome.stalled);
      expect(check.timeout(true, true), Outcome.postSeekTimeout);
      evidence.audio = false;
      expect(sample(93, range: true), isNull);
      expect(evidence.result, Outcome.noAudio);
      expect(check.timeout(true, true), Outcome.postSeekTimeout);
      evidence.audio = true;
      expect(sample(94, range: true), Outcome.passed);
      expect(commands, [const Duration(seconds: 90)]);
    });
  });
  final cases = <(String, String)>[
    for (final which in ['liveHls', 'liveTs', 'movie', 'episode'])
      (which, 'normal'),
    ('liveTs', 'delayedCounter'),
    ('episodeMkv', 'selectSecond'),
    for (final which in ['movieHandoff', 'episodeHandoff'])
      (which, 'directOnly'),
    // Additional compatibility checks on a candidate containing #101.
    if (Platform.environment['GUIDECAST_TEST_HANDOFF'] == '1') ...[
      ('movieHandoff', 'delegated'),
      ('episodeHandoff', 'delegated'),
      ('episodeHandoff', 'delegatedSecond'),
      ('episodeHandoff', 'rotateSecond'),
      ('movieHandoff', 'rotateMovie'),
      ('episodeHandoff', 'rotateOnward'),
      ('movieHandoff', 'directRange'),
      ('movieHandoff', 'denyRange'),
      ('movieHandoff', 'changePort'),
      ('movieHandoff', 'changeScheme'),
      ('episodeHandoff', 'changeHost'),
      ('episodeHandoff', 'onward'),
      ('episodeHandoff', 'malformedRedirect'),
    ],
  ];
  for (final (which, scenario) in cases) {
    test('synthetic playback $which $scenario', () async {
      mode = scenario;
      env['GUIDECAST_PLAYBACK_CASE'] = which;
      final second = secondSeries.contains(scenario);
      if (second) env['GUIDECAST_TEST_SECOND_SERIES'] = '1';
      final live = which.startsWith('live');
      final duration = live ? 8 : 100;
      final fixture = await Process.run('ffmpeg', [
        '-loglevel',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc2=size=320x180:rate=15:duration=$duration',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=330:duration=$duration',
        '-c:v',
        live ? 'mpeg2video' : 'mpeg4',
        '-c:a',
        live ? 'mp2' : 'aac',
        if (live) ...[
          '-f',
          'mpegts',
          'fixture.ts',
        ] else if (which.startsWith('movie')) ...[
          '-movflags',
          '+faststart',
          'fixture.mp4',
        ] else
          'fixture.mkv',
      ], workingDirectory: home.path);
      expect(fixture.exitCode, 0);
      final expected = switch (scenario) {
        'directOnly' => Outcome.missingHandoff,
        'directRange' => Outcome.missingRange,
        'denyRange' => Outcome.refused,
        _ when changes.contains(scenario) => Outcome.blockedRedirect,
        'rotateOnward' ||
        'onward' ||
        'malformedRedirect' => Outcome.blockedRedirect,
        _ => Outcome.passed,
      };
      final status = switch (expected) {
        Outcome.passed => 0,
        Outcome.refused => 64,
        _ => 1,
      };
      await verify(
        await start(),
        status,
        expected,
        redirect: switch (scenario) {
          'changePort' => 'blockedRedirect.seekRead.response.provider.crossOrigin.providerPortChange',
          'changeHost' => 'blockedRedirect.seekRead.response.provider.crossOrigin.providerHostChange',
          'changeScheme' => 'blockedRedirect.seekRead.response.provider.crossOrigin.providerSchemeChange',
          'rotateOnward' => 'blockedRedirect.seekRead.response.delegated.crossOrigin.onwardRedirect',
          'onward' => 'blockedRedirect.open.response.delegated.crossOrigin.onwardRedirect',
          'malformedRedirect' =>
            'blockedRedirect.open.response.provider.invalidRedirect',
          _ => null,
        },
      );
      if (scenario == 'delayedCounter') {
        // The first process passed and released the lock. Model a count
        // update that has yet to reach the next process at sign-in.
        expect(auth, 2);
        expect(streams, 1);
        final propagated = Completer<void>();
        activity = (_) => {'active_cons': propagated.isCompleted ? 0 : 1};
        await verify(await start(), 77, Outcome.initialActivityActive);
        expect(auth, 3);
        expect(streams, 1);
        propagated.complete();
        return;
      }
      if (expected == Outcome.blockedRedirect) {
        expect(auth, 2);
        expect(streams, switch (scenario) {
          'changeHost' || 'rotateOnward' => 4,
          _ when changes.contains(scenario) => 3,
          'onward' => 2,
          _ => 1,
        });
        expect(
          initialRanges,
          changes.contains(scenario) || scenario == 'rotateOnward' ? 1 : 0,
        );
        expect(rotatedReads, scenario == 'rotateOnward' ? 1 : 0);
        expect(ranges, 0);
        return;
      }
      if (second) {
        expect(seriesLookups, ['2']);
        expect(requests, seriesActions);
        expect(auth, 2);
      }
      if (rotation.contains(scenario)) {
        expect(auth, 2);
        expect(initialRanges, 1);
        expect(rotatedReads, greaterThan(0));
        expect(rotatedReads, ranges);
        expect(streams, 2 * (1 + rotatedReads));
      }
      if (scenario == 'directOnly') return;
      if (which.endsWith('Handoff')) expect(initialRanges, greaterThan(0));
      if (scenario == 'denyRange') expect(ranges, 1);
      if (live) {
        expect(streams, which == 'liveHls' ? 2 : 1);
      } else {
        expect(ranges, greaterThan(0));
      }
    });
  }
}
