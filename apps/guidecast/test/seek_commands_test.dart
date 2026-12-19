import 'dart:async';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'media_fixture.dart';

void main() {
  for (final episode in [false, true]) {
    final format = episode ? 'mkv' : 'mp4';
    test('one $format tune reports 1:10 and 1:45 while paused', () async {
      final directory = await Directory.systemTemp.createTemp(
        'guidecast-clock-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/clock.$format');
      final generated = await Process.run('ffmpeg', [
        '-loglevel',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc2=size=160x90:rate=10:duration=120',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=330:duration=120',
        '-c:v',
        'mpeg4',
        '-g',
        '10',
        '-q:v',
        '8',
        '-c:a',
        'aac',
        if (!episode) ...['-movflags', '+faststart'],
        file.path,
      ]);
      expect(generated.exitCode, 0);
      final length = await file.length();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final base = Uri.http('127.0.0.1:${server.port}', '');
      final policy = OriginPolicy(consentedHttp: [base]);
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials(base.toString(), 'test', 'synthetic'),
      );
      final db = MemoryDatabase();
      addTearDown(db.close);
      db.beginSection(episode ? LibraryKind.series : LibraryKind.movies)
        ..stage([
          ListingRow('42', 'Screening', format: episode ? null : format),
        ])
        ..commit();
      if (episode) {
        db.cacheEpisodes('42', 'Screening', [
          EpisodeRow('2', 'Part', season: 1, format: format),
        ]);
      }
      final item = OnDemandTarget(
        '42',
        'Screening',
        format: format,
        episode: episode
            ? (id: '2', title: 'Part', season: 1, number: null)
            : null,
      );
      var starts = 0;
      server.listen((request) async {
        try {
          final response = request.response;
          response.headers.set('accept-ranges', 'bytes');
          var offset = 0;
          if (request.headers.value('range') case final range?) {
            offset = int.parse(range.substring(6, range.length - 1));
            response.statusCode = 206;
            response.headers.set(
              'content-range',
              'bytes $offset-${length - 1}/$length',
            );
          }
          if (offset == 0) starts++;
          response.contentLength = length - offset;
          await response.addStream(file.openRead(offset));
          await response.close();
        } on IOException {
          // A later seek may cancel an earlier read.
        }
      });

      await IOOverrides.runWithIOOverrides(() async {
        final engine = createMpvPlayer(policy, silent: true);
        addTearDown(engine.dispose);
        final generations = <int>{};
        final subscription = engine.events.listen(
          (e) => generations.add(e.generation),
        );
        addTearDown(subscription.cancel);
        Duration? observed, saved;
        final watch = WatchOnDemand(
          XtreamOnDemandSession(
            engine,
            db,
            vault,
            policy,
            beginHistory: (_) => (
              tracks: (audio: null, subtitle: null),
              rememberTracks: (_) {},
              resume: null,
              observe: (position, _) => observed = position,
              flush: () => saved = observed,
              finish: (_) {},
            ),
          ),
        );
        addTearDown(watch.stop);
        final events = StreamIterator(watch.start(item, () => true));
        addTearDown(events.cancel);
        late OnDemandProgress sample;
        Future<void> advance() async {
          expect(
            await events.moveNext().timeout(const Duration(seconds: 8)),
            isTrue,
          );
          sample = events.current;
          expect(sample.phase.terminal, isFalse);
        }

        do {
          await advance();
        } while (sample.seekLimit == null);
        watch.toggle(sample, paused: true);
        while (sample.phase != OnDemandPhase.paused) {
          await advance();
        }

        final commands = <Duration>[];
        final timeline = GcSeekController(
          step: WatchOnDemand.skip,
          onSeek: (position) {
            commands.add(position);
            watch.seek(sample, position);
          },
        );
        addTearDown(timeline.dispose);
        Future<void> landed(int seconds) async {
          final target = Duration(seconds: seconds);
          do {
            await advance();
            expect(sample.phase, OnDemandPhase.paused);
          } while ((sample.position - target).abs() >
              const Duration(milliseconds: 150));
          expect(saved!.inMilliseconds, closeTo(target.inMilliseconds, 150));
          timeline.report(position: sample.position, total: sample.seekLimit!);
        }

        watch.seek(sample, const Duration(minutes: 1));
        await landed(60);
        const keyboard = GcSeekSource.keyboard;
        timeline.begin(keyboard, true);
        expect(commands, isEmpty);
        timeline.end(keyboard, true);
        await landed(70);
        expect(commands, hasLength(1));

        watch.seek(sample, const Duration(seconds: 65));
        await landed(65);
        timeline.begin(keyboard, true);
        for (var i = 0; i < 3; i++) {
          timeline.repeatKey(true);
        }
        expect(commands, hasLength(1));
        timeline.end(keyboard, true);
        await landed(105);
        expect(commands, hasLength(2));
        watch.toggle(sample, paused: false);
        do {
          await advance();
        } while (sample.phase != OnDemandPhase.playing ||
            sample.position <= const Duration(seconds: 105, milliseconds: 300));
        expect(generations, hasLength(1));
        expect(starts, 1);
      }, FixtureOnly(base, fixtureDestination(server.port)));
    });
  }
}
