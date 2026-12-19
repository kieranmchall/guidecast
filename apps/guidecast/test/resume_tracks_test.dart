import 'dart:async';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:library_application/library_application.dart';
import 'package:library_data/library_data.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

Future<File> _movie(Directory directory, String name, List<int> order) async {
  final result = await Process.run('ffmpeg', [
    '-loglevel',
    'error',
    '-f',
    'lavfi',
    '-i',
    'testsrc2=size=qvga:rate=24:duration=14',
    for (final i in order) ...[
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=${330 * i}:duration=14',
    ],
    for (final i in order) ...['-i', '$i.srt'],
    '-map',
    '0:v',
    for (final (i, _) in order.indexed) ...['-map', '${i + 1}:a'],
    for (final (i, _) in order.indexed) ...[
      '-map',
      '${i + order.length + 1}:s',
    ],
    for (final kind in ['a', 's'])
      for (final (index, number) in order.indexed) ...[
        '-metadata:s:$kind:$index',
        'language=eng',
        '-metadata:s:$kind:$index',
        'title=private-fixture-$number',
      ],
    '-c:v',
    'mpeg4',
    '-c:a',
    'aac',
    '-c:s',
    'srt',
    '$name.mkv',
  ], workingDirectory: directory.path);
  expect(result.exitCode, 0, reason: 'Generate a duplicate-language fixture');
  return File('${directory.path}/$name.mkv');
}

void main() {
  test('libmpv and SQLite resume confirmed embedded choices after reordering, removal and Off', () async {
    final dir = await Directory.systemTemp.createTemp('resume_tracks_');
    addTearDown(() => dir.delete(recursive: true));
    for (var i = 1; i <= 3; i++) {
      await File('${dir.path}/$i.srt')
          .writeAsString('1\n00:00:00,000 --> 00:00:13,000\nCue $i\n');
    }
    final first = await _movie(dir, 'initial', [1, 2, 3]);
    final reordered = await _movie(dir, 'reordered', [1, 3, 2]);
    final missing = await _movie(dir, 'missing', [1, 3]);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var file = first;
    server.listen((request) async {
      final response = request.response;
      try {
        final current = file;
        final length = await current.length();
        final range = request.headers.value('range');
        final offset = range == null
            ? 0
            : int.parse(range.substring(6, range.length - 1));
        if (range != null) {
          response.statusCode = 206;
          response.headers.set(
            'content-range',
            'bytes $offset-${length - 1}/$length',
          );
        }
        response.headers.set('accept-ranges', 'bytes');
        response.contentLength = length - offset;
        await response.addStream(current.openRead(offset));
        await response.close();
      } on IOException {
        // Seek and stop can cancel a previous range.
      }
    });
    final origin = Uri.http('127.0.0.1:${server.port}', '');
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials(origin.toString(), 'test', 'synthetic'),
    );
    final policy = OriginPolicy(consentedHttp: [origin]);
    const item = OnDemandTarget('1', 'Movie', format: 'mkv');
    final key = ProgressKey.movie('1');
    final path = '${dir.path}/library.sqlite';
    final seed = openLocalDatabase(path);
    seed.beginSection(LibraryKind.movies)
      ..stage([ListingRow('1', 'Movie', format: 'mkv')])
      ..commit();
    seed.close();

    Future<void> launch(
      File source,
      int audio,
      int? subtitle, {
      bool choose = false,
      bool off = false,
    }) async {
      file = source;
      final db = openLocalDatabase(path);
      final history = ManageHistory(StoredHistory(db), DateTime.now);
      final engine = createMpvPlayer(policy, silent: true);
      final driver = <TracksChanged>[];
      final listener = engine.events
          .where((e) => e is TracksChanged)
          .cast<TracksChanged>()
          .listen(driver.add);
      final session = XtreamOnDemandSession(
        engine,
        db,
        vault,
        policy,
        beginHistory: (item) {
          final recorder = history.begin((
            listing: item.providerId,
            episode: null,
          ), restart: item.restart);
          return (
            resume: recorder.resume,
            tracks: recorder.tracks,
            rememberTracks: recorder.rememberTracks,
            observe: recorder.observe,
            flush: recorder.flush,
            finish: recorder.finish,
          );
        },
      );
      final saved = db.progress.read(key);
      final events = StreamIterator(session.play(item, () => true));
      Future<List<PlaybackTrack>> actual(int audio, int? subtitle) async {
        while (await events.moveNext().timeout(const Duration(seconds: 5))) {
          final event = events.current;
          expect(event.phase.terminal, isFalse);
          final choices = event.information?.tracks;
          if (choices == null ||
              event.position < (saved?.position ?? const Duration(seconds: 1)))
            continue;
          final wanted = [
            'Audio $audio · English',
            subtitle == null ? 'Subtitles off' : 'Subtitle $subtitle · English',
          ];
          final selected = choices.where((t) => t.selected).map((t) => t.label);
          if (!selected.contains(wanted.first) ||
              !selected.contains(wanted.last))
            continue;
          expect(selected, wanted);
          expect(driver.last.audio, audio);
          expect(driver.last.subtitle, subtitle);
          expect(
            driver.last.audioIdentities.values.toSet(),
            hasLength(driver.last.capabilities.audio.length),
          );
          expect(
            driver.last.subtitleIdentities.values.toSet(),
            hasLength(driver.last.capabilities.subtitles.length),
          );
          return choices;
        }
        fail('Playback ended before the expected selection');
      }

      try {
        var choices = await actual(audio, subtitle);
        void select(String label) {
          final track = choices.singleWhere((t) => t.label == label);
          expect(session.selectTrack(track), TrackResult.accepted);
        }

        if (choose) {
          select('Audio 2 · English');
          choices = await actual(2, null);
          select('Subtitle 2 · English');
          await actual(2, 2);
          expect(db.progress.read(key)!.tracks.subtitle, isNotNull);
        } else if (off) {
          select('Subtitles off');
          await actual(audio, null);
          expect(db.progress.read(key)!.tracks.subtitle, 'off');
        } else {
          expect(db.progress.read(key)!.tracks, saved!.tracks);
        }
      } finally {
        session.stop();
        await events.cancel();
        await listener.cancel();
        engine.dispose();
        db.close();
      }
    }

    await launch(first, 1, null, choose: true);
    await launch(reordered, 3, 3);
    await launch(missing, 1, null);
    await launch(first, 2, 2, off: true);
    await launch(reordered, 3, null);
  });
}
