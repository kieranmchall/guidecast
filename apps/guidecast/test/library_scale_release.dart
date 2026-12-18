import 'dart:async';
import 'dart:io';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:library_application/search.dart';
import 'package:library_data/search.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'library_scale_continuity.dart';
import 'library_scale_fixture.dart';

// Run only in the disposable directory described in LIBRARY_SCALE.md.
// The signed-in host gets an ephemeral account and an offline catalogue.
// The player can request a fixed synthetic clip from one loopback server.
final class _Source {
  late final HttpServer server;
  late final Uri base;
  int opens = 0, segments = 0, unexpected = 0;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.http('${server.address.address}:${server.port}', '/');
    server.listen((request) async {
      final path = request.uri.path;
      final response = request.response;
      try {
        if (path == '/live/test/synthetic/1.m3u8') {
          opens++;
          response.write(
            '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:2\n',
          );
          for (var i = 0; i < 90; i++) {
            response.write('#EXTINF:2.0,\n/p$i.ts\n');
          }
          response.write('#EXT-X-ENDLIST\n');
        } else if (RegExp(r'^/p[0-9]{1,2}\.ts$').hasMatch(path)) {
          segments++;
          final file = File('media$path');
          response.contentLength = file.lengthSync();
          await response.addStream(file.openRead());
        } else {
          unexpected++;
          response.statusCode = 404;
        }
        await response.close();
      } on IOException {
        // The player can cancel reads when this process exits.
      }
    });
  }
}

final _clock = Stopwatch()..start();
final _app = GcReleaseProbe();

final _samples = <({String label, int input, int frame})>[];

int _stamp() => DateTime.now().microsecondsSinceEpoch;
Never _fail(String stage) {
  stderr.writeln('Benchmark failed during $stage');
  exit(1);
}

Future<void> _until(String stage, bool Function() done) async {
  final start = _clock.elapsed;
  while (!done()) {
    if ((_clock.elapsed - start).inSeconds >= 8) _fail(stage);
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void _sample(String label, int input) {
  _samples.add((label: label, input: input, frame: _app.frameNumber));
}

Future<void> _home(int count) async {
  for (var i = 0; i < count; i++) {
    final prior = FocusManager.instance.primaryFocus;
    final begin = _stamp();
    if (i.isEven) {
      _app.right();
    } else {
      _app.left();
    }
    await Future<void>.delayed(Duration.zero);
    await _app.endOfFrame;
    final next = FocusManager.instance.primaryFocus;
    if (next == null || identical(prior, next)) _fail('Home focus');
    _sample('home', begin);
    await Future<void>.delayed(const Duration(milliseconds: 125));
  }
}

void _navigate(String label) => _app
    .find<GcNavigationItem>()
    .firstWhere((e) => e.label == label)
    .onPressed();

const _queries = [
  'Programme 000025',
  'Movie 100000',
  'Programme 1000000',
  'Series 020000',
  'Channel 019999',
];

// Navigating to the Search page disposes LiveBrowser and stops its tune.
// While playing, measure the same application use case up to first results
// without opening that route or claiming a simultaneous Search paint.
Future<void> _playingSearch(
  GuidecastSession session,
  bool Function() refreshing,
) async {
  SearchView? view;
  final search = SearchLibrary(StoredSearch(session.database))
    ..start((next) => view = next);
  try {
    for (final query in _queries) {
      final during = refreshing();
      final begin = _stamp();
      search.edit(query);
      await _until('search during playback', () {
        final result = view;
        if (result?.failure != null) _fail('playback search');
        return result?.query.text == query.toLowerCase() &&
            result?.rows.values.any(
                  (row) => row.hits.any((hit) => hit.title.startsWith(query)),
                ) ==
                true;
      });
      stdout.writeln(
        'playing_search_us=${_stamp() - begin} refreshing=$during',
      );
      await Future<void>.delayed(const Duration(milliseconds: 180));
    }
  } finally {
    await search.close();
  }
}

Future<void> _search() async {
  _navigate('Search');
  GcTextField? field() => _app
      .find<GcTextField>()
      .where((f) => f.label == 'Search your library')
      .firstOrNull;
  await _until('search field', () => field() != null);
  for (final query in _queries) {
    final input = field()!;
    final begin = _stamp();
    input.onChanged!(query);
    await _until(
      'search result',
      () =>
          _app.find<GcChannelCard>().any((t) => t.label.startsWith(query)) ||
          _app.find<GcTile>().any((t) => t.label.startsWith(query)) ||
          _app.find<GcPosterCard>().any((t) => t.label.startsWith(query)),
    );
    _sample('search', begin);
    await Future<void>.delayed(const Duration(milliseconds: 180));
  }
}

Future<bool> _live(
  GuidecastSession session,
  PlayerEngine player,
  _Source source,
  int count,
  bool search,
) async {
  final events = <ObservedEvent>[];
  _app.watching = true;
  final frames = _app.frames;
  player.events.listen((event) => events.add((at: _stamp(), event: event)));
  _navigate('Live TV');
  await _until('groups', () => _app.find<GcGroupsPane>().isNotEmpty);
  _app.find<GcGroupsPane>().first.select('g1');
  await _until('timeline', () => _app.find<GcTimeline>().isNotEmpty);
  GcTimeline grid() => _app.find<GcTimeline>().single;
  await Future<void>.delayed(const Duration(milliseconds: 300));
  grid().focusNode.requestFocus();
  await _app.endOfFrame;
  grid().activate();
  await _until('preview', () => frames.length > 15 && previewReady(events));
  final begin = _stamp();
  var finish = 0;
  final publish = populateScale(session.database, refresh: true).then((_) {
    finish = _stamp();
  });
  for (var i = 0; i < count; i++) {
    final id = (101 + 100 * i).toString().padLeft(6, '0');
    final action = _stamp();
    _app.down();
    await _until(
      'channel move',
      () => grid().description.contains('Channel $id'),
    );
    if (!grid().focusNode.hasPrimaryFocus) _fail('lost guide focus');
    _sample('guide', action);
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  if (search) await _playingSearch(session, () => finish == 0);
  await publish;
  await Future<void>.delayed(const Duration(milliseconds: 1200));
  if (!grid().focusNode.hasPrimaryFocus) _fail('final guide focus');
  _app.watching = false;
  final end = _stamp();
  final captured = events.toList();
  await _until('preview raster', () => _app.rasters.containsKey(frames.last));
  final evidence = Continuity(
    captured,
    [
      for (final id in frames)
        if (_app.rasters[id] case final int at) at,
    ],
    begin,
    finish,
    end,
  );
  final video = evidence.pictures, position = evidence.positions;
  stdout.writeln(
    'refresh_us=${finish - begin} concurrent_inputs=${_samples.where((p) => p.input < finish).length} '
    'frames=${video.count} largest_gap_us=${video.largest} leading_us=${video.leading} trailing_us=${video.trailing} '
    'progress_ms=${evidence.progress} position_gap_us=${position.largest} position_leading_us=${position.leading} position_trailing_us=${position.trailing} '
    'opens=${source.opens} segments=${source.segments} generations=${evidence.generations} '
    'phase_changes=${evidence.phaseChanges} audio=${evidence.audio}',
  );
  final continuous = source.opens == 1 && source.unexpected == 0 && evidence.ok;
  session.playback.stop();
  await source.server.close(force: true);
  return continuous;
}

Future<void> main() async {
  final database = scaleFixture(
    Directory.current,
    Platform.environment['BENCH_FIXTURE'],
  );
  if (database == null) _fail('unverified fixture');
  final start = int.parse(Platform.environment['BENCH_START']!);
  final tv = Platform.environment['BENCH_TV'] == '1';
  final count = int.parse(Platform.environment['BENCH_ACTIONS'] ?? '0');
  final live = Platform.environment['BENCH_LIVE'] == '1';
  final search = Platform.environment['BENCH_QUERY'] == 'yes';
  _app.attach(() => _fail('Flutter'));
  final source = _Source();
  if (live) await source.start();
  final policy = live
      ? OriginPolicy(consentedHttp: [source.base])
      : OriginPolicy();
  final vault = FakeVaultStore(), account = VaultAccount.generate();
  final login = vault.open(account);
  await login.replace(
    ProviderCredentials(
      live ? source.base.toString() : 'https://fixture.invalid',
      'test',
      'synthetic',
    ),
  );
  login.close();
  final network = FakeNetworkTransport((_, _) => throw NetworkFailure.offline);
  final fake = ScriptedPlayer();
  final player = live ? createMpvPlayer(policy, silent: true) : fake;
  late GuidecastSession session;
  runApp(
    GcApp(
      tv: tv,
      home: SignedInLibrary(
        now: () => scaleNow,
        video: live
            ? null
            : (_) => const GcStatus(message: 'Synthetic picture'),
        openSession: () => session = GuidecastSession(
          policy,
          account: account,
          databasePath: database.absolute.path,
          createPlayer: (_) => player,
          openVault: vault.open,
          connect: (policy) => ScopedNetworkClient(
            network,
            policy,
            NetworkLimits(maxRetries: 0),
          ),
        ),
      ),
    ),
  );
  await _until('focused Home raster', () => _app.homeFrame != null);
  final homeFrame = _app.homeFrame!;
  stdout.writeln('ready_us=${_app.rasters[homeFrame]! - start}');
  await Future<void>.delayed(const Duration(milliseconds: 350));
  var continuous = true;
  if (live) {
    continuous = await _live(session, player, source, count, search);
  } else {
    await _home(count);
    if (search) await _search();
  }
  await Future<void>.delayed(const Duration(milliseconds: 1300));
  // Preserve the numeric evidence even on a failed continuity check.
  var missingRaster = false;
  for (final point in _samples) {
    final raster = _app.rasters[point.frame];
    if (raster == null || raster < point.input) {
      missingRaster = true;
      continue;
    }
    stdout.writeln('${point.label}_us=${raster - point.input}');
  }
  stdout.writeln('peak_rss_bytes=${ProcessInfo.maxRss}');
  await stdout.flush();
  if (!continuous) _fail('continuous playback');
  if (missingRaster) _fail('missing raster');
  if (network.requests != 0 || fake.commands.isNotEmpty)
    _fail('unexpected transport');
  exit(0);
}
