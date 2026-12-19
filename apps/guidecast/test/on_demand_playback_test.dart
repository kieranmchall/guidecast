import 'dart:async';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'media_fixture.dart';

enum _Route { direct, delegated, ignoredSeek, changedTotal }

void main() {
  late Directory directory;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('guidecast-demand-');
    addTearDown(() => directory.delete(recursive: true));
    for (final ext in ['mp4', 'mkv']) {
      final generated = await Process.run('ffmpeg', [
        '-loglevel',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc2=size=512x288:rate=24:duration=18',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=330:duration=18',
        '-c:v',
        'mpeg4',
        '-q:v',
        '4',
        '-c:a',
        'aac',
        if (ext == 'mp4') ...['-movflags', '+faststart'],
        'fixture.$ext',
      ], workingDirectory: directory.path);
      expect(generated.exitCode, 0);
    }
  });

  test(
    'server, policy, access and format failures end the tune without retry',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final base = Uri.http('127.0.0.1:${server.port}', '');
      final target = fixtureDestination(server.port);
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials(base.toString(), 'test', 'synthetic'),
      );
      final db = MemoryDatabase();
      addTearDown(db.close);
      db.beginSection(LibraryKind.movies)
        ..stage([ListingRow('42', 'Item', format: 'mp4')])
        ..commit();
      const item = OnDemandTarget('42', 'Item', format: 'mp4');
      final only = FixtureOnly(base, target);
      var code = 401, calls = 0;
      String? redirect;
      final held = Completer<HttpRequest>();
      server.listen((request) async {
        calls++;
        final response = request.response;
        if (code == 0) {
          held.complete(request);
          return;
        }
        if (redirect != null && request.headers.host == base.host) {
          response.statusCode = 302;
          response.headers.set('location', redirect!);
        } else {
          response.statusCode = code;
        }
        await response.close();
      });
      await IOOverrides.runWithIOOverrides(() async {
        final policy = OriginPolicy(consentedHttp: [base]);
        final engine = createMpvPlayer(policy, silent: true);
        addTearDown(engine.dispose);
        final session = XtreamOnDemandSession(engine, db, vault, policy);
        addTearDown(session.stop);
        Future<void> check(OnDemandPhase outcome, {int requests = 1}) async {
          final before = calls;
          final last = await session.play(item, () => true).last;
          expect(last.phase, outcome);
          expect(last.information, isNull);
          expect(calls - before, requests);
        }

        expect(
          (await session.play(item, () => false).single).phase,
          OnDemandPhase.denied,
        );
        expect(
          (await session
                  .play(
                    const OnDemandTarget('42', 'Item', format: 'other'),
                    () => true,
                  )
                  .single)
              .phase,
          OnDemandPhase.unsupported,
        );
        expect(calls, 0);
        await check(OnDemandPhase.rejected);
        for (final status in [403, 404, 429, 503]) {
          code = status;
          await check(OnDemandPhase.refused);
        }
        code = 415;
        await check(OnDemandPhase.unsupported);
        code = 401;
        for (final location in [
          '$target/test',
          '$target/SYNTHETIC',
          '$target/%73ynthetic',
          '$target/../part',
          '$target?ticket=value',
          target.replace(host: '127.0.0.2').toString(),
        ]) {
          redirect = location;
          await check(OnDemandPhase.redirectBlocked);
        }
        expect(only.pinned, 0);
        redirect = target.toString();
        await check(OnDemandPhase.refused, requests: 2);
        expect(only.pinned, 1);

        code = 0;
        final stopped = session.play(item, () => true).last;
        final request = await held.future;
        session.stop();
        expect((await stopped).phase, OnDemandPhase.cancelled);
        request.response.statusCode = 302;
        request.response.headers.set('location', target.toString());
        await request.response.close();
        expect(only.pinned, 1);
      }, only);
    },
  );

  for (final episode in [false, true]) {
    for (final ext in ['mp4', 'mkv']) {
      for (final route in [
        _Route.direct,
        _Route.delegated,
        if (!episode && ext == 'mp4') ...[
          _Route.ignoredSeek,
          _Route.changedTotal,
        ],
      ]) {
        final kind = episode ? 'series' : 'movie';
        final delegated = route != _Route.direct;
        final invalid =
            route == _Route.ignoredSeek || route == _Route.changedTotal;
        test(
          '$kind $ext checks seek with provider-only consent (${route.name})',
          () async {
            final server = await HttpServer.bind(
              InternetAddress.loopbackIPv4,
              0,
            );
            addTearDown(() => server.close(force: true));
            final base = Uri.http('127.0.0.1:${server.port}', '');
            final target = fixtureDestination(server.port);
            final policy = OriginPolicy(consentedHttp: [base]);
            final vault = FakeVaultStore().open(VaultAccount.generate());
            addTearDown(vault.close);
            await vault.replace(
              ProviderCredentials(base.toString(), 'test', 'synthetic'),
            );
            final db = MemoryDatabase();
            addTearDown(db.close);
            final section = episode ? LibraryKind.series : LibraryKind.movies;
            db.beginSection(section)
              ..stage([
                GroupRow('a', 'Group'),
                ListingRow(
                  '42',
                  'Item',
                  groups: ['a'],
                  format: episode ? null : ext,
                ),
              ])
              ..commit();
            if (episode)
              db.cacheEpisodes('42', 'Item', [
                EpisodeRow('102', 'Part', season: 1, format: ext),
              ]);
            final item = OnDemandTarget(
              '42',
              'Item',
              format: ext,
              episode: episode
                  ? (id: '102', title: 'Part', season: 1, number: null)
                  : null,
            );
            final only = FixtureOnly(base, target);
            final file = File('${directory.path}/fixture.$ext');
            final length = await file.length();
            var starts = 0, ranges = 0, redirects = 0;
            final seekSent = Completer<void>();
            final rangeRequested = Completer<void>();
            addTearDown(() {
              if (!seekSent.isCompleted) seekSent.complete();
            });
            server.listen((request) async {
              final response = request.response;
              try {
                if (request.headers.host == base.host) {
                  expect(
                    request.uri.path ==
                        '/$kind/test/synthetic/${item.streamId}.$ext',
                    isTrue,
                  );
                  if (delegated) {
                    redirects++;
                    response.statusCode = 302;
                    response.headers.set('location', target.toString());
                    response.headers.set('set-cookie', 'fixture=private');
                    await response.close();
                    return;
                  }
                } else {
                  expect(delegated, isTrue);
                  expect(
                    request.uri.path == target.path && !request.uri.hasQuery,
                    isTrue,
                  );
                  for (final header in ['authorization', 'cookie', 'referer']) {
                    expect(request.headers[header] == null, isTrue);
                  }
                }
                // The delegated host honours ranges but never advertises
                // them. Only the direct response advertises mixed-case bytes.
                if (!delegated) response.headers.set('accept-ranges', 'Bytes');
                final range = request.headers.value('range');
                var offset = 0;
                if (range != null) {
                  offset = int.parse(range.substring(6, range.length - 1));
                  response.statusCode = 206;
                  response.headers.set(
                    'content-range',
                    'Bytes $offset-${length - 1}/$length',
                  );
                }
                if (offset == 0) {
                  starts++;
                } else {
                  ranges++;
                  if (seekSent.isCompleted && !rangeRequested.isCompleted) {
                    rangeRequested.complete();
                  }
                  if (invalid) {
                    if (route == _Route.ignoredSeek) {
                      response.statusCode = 200;
                      response.headers.removeAll('content-range');
                    } else {
                      response.headers.set(
                        'content-range',
                        'bytes $offset-$length/${length + 1}',
                      );
                    }
                    await response.close();
                    return;
                  }
                }
                // A chunked 206 still declares the total in Content-Range.
                if (!delegated || episode)
                  response.contentLength = length - offset;
                // Prime playback without letting a slow start buffer either
                // target. Release on command so an in-flight sequential read
                // can finish before the player asks for the new byte offset.
                var sent = 0;
                await response.addStream(
                  file.openRead(offset).asyncMap((part) async {
                    sent += part.length;
                    if (offset == 0 && sent > length ~/ 3) {
                      await seekSent.future;
                    }
                    await Future<void>.delayed(
                      const Duration(milliseconds: 24),
                    );
                    return part;
                  }),
                );
                await response.close();
              } on IOException {
                // A seek or stop cancels the previous response.
              }
            });

            await IOOverrides.runWithIOOverrides(() async {
              final diagnostics = MpvDiagnostics();
              final engine = createMpvPlayer(
                policy,
                silent: true,
                diagnostics: diagnostics,
              );
              addTearDown(engine.dispose);
              final generations = <int>{};
              var opening = 0;
              final listener = engine.events.listen((event) {
                generations.add(event.generation);
                if (event is PhaseChanged &&
                    event.phase == PlaybackPhase.opening)
                  opening++;
              });
              addTearDown(listener.cancel);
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
              final pending = StreamIterator(watch.start(item, () => true));
              addTearDown(pending.cancel);
              const timeout = Duration(seconds: 8);
              Future<OnDemandProgress> next() async {
                while (await pending.moveNext().timeout(timeout)) {
                  final current = pending.current;
                  if (current.phase != OnDemandPhase.loading &&
                      current.phase != OnDemandPhase.buffering)
                    return current;
                }
                throw StateError('Playback stopped');
              }

              var first = await next();
              expect(first.phase, OnDemandPhase.playing);
              expect(first.seek, isTrue);
              while (first.duration == null) {
                first = await next();
                expect(first.phase, OnDemandPhase.playing);
              }
              expect(first.seekLimit!.inMilliseconds, closeTo(18000, 100));
              final prior = ranges;
              if (delegated) {
                watch.jump(first, true);
              } else {
                watch.seek(first, first.seekLimit! * .75);
              }
              seekSent.complete();
              // mpv can announce the target clock before it requests bytes.
              // Require a new positive range and a fresh picture from the seek.
              await rangeRequested.future.timeout(timeout);
              expect(ranges, greaterThan(prior));
              if (invalid) {
                OnDemandPhase? failure;
                while (await pending.moveNext().timeout(timeout)) {
                  failure = pending.current.phase;
                }
                expect(failure, OnDemandPhase.failed);
                expect(starts, 1);
                expect(ranges, 1);
                expect(opening, 1);
                return;
              }
              final frames = diagnostics.decodedFrames;
              var event = await next();
              while (event.position.inMilliseconds <=
                  (delegated ? 10200 : 13250)) {
                expect(event.phase, OnDemandPhase.playing);
                event = await next();
              }
              expect(event.phase, OnDemandPhase.playing);
              if (!delegated) {
                expect(event.position.inMilliseconds, closeTo(13500, 500));
                expect(saved!.inMilliseconds, closeTo(13500, 500));
              }
              while (diagnostics.decodedFrames <= frames ||
                  diagnostics.delegatedRange == null ||
                  event.position.inMilliseconds <=
                      (delegated ? 10200 : 13700)) {
                event = await next();
                expect(event.phase, OnDemandPhase.playing);
              }
              expect(diagnostics.delegatedRange, delegated);
              if (!delegated) {
                watch.toggle(event);
                while (event.phase == OnDemandPhase.playing) {
                  event = await next();
                }
                expect(event.phase, OnDemandPhase.paused);
                const rewind = Duration(seconds: 4);
                watch.seek(event, rewind);
                do {
                  event = await next();
                  expect(event.phase, OnDemandPhase.paused);
                } while ((event.position - rewind).abs() >
                    const Duration(milliseconds: 250));
                expect(saved!.inMilliseconds, closeTo(4000, 250));
                watch.toggle(event);
                while (event.phase == OnDemandPhase.paused ||
                    event.position <= const Duration(milliseconds: 4250)) {
                  event = await next();
                  expect(event.phase.terminal, isFalse);
                }
                expect(event.phase, OnDemandPhase.playing);
              }
              expect(generations, hasLength(1));
              expect(starts, 1);
              expect(redirects, delegated ? starts + ranges : 0);
              expect(only.pinned, delegated ? greaterThan(0) : equals(0));
              expect(policy.allows(target), isFalse);
              db.setProtected(LibraryKey(section, 'a'), enabled: true);
              OnDemandPhase? terminal;
              while (await pending.moveNext()) {
                terminal = pending.current.phase;
              }
              expect(terminal, OnDemandPhase.denied);
              expect(opening, 1);
              expect(
                (await watch.start(item, () => true).single).phase,
                OnDemandPhase.denied,
              );
              expect(generations, hasLength(1));
            }, only);
          },
        );
      }
    }
  }
}
