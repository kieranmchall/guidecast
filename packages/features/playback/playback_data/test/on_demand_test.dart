import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

/// Check synthetic routing at the engine boundary without retaining a URL.
final class _Probe extends SessionPlayer {
  int opens = 0;
  bool matched = false;
  final keys = <Object?>[];
  @override
  void load(Tune tune, MediaSource source) {
    opens++;
    keys.add(source.outputRetryKey);
    final path = source.uri.pathSegments;
    matched =
        tune.kind == MediaKind.onDemand &&
        source.format == StreamFormat.mkv &&
        path.length == 4 &&
        path.first == 'series' &&
        path.last == '102.mkv' &&
        source.permitsHandoff?.call(Uri.https('media.invalid', '/opaque')) ==
            true &&
        source.permitsHandoff?.call(
              Uri.https('media.invalid', '/SYNTHETIC-USER'),
            ) ==
            false;
    publish(PhaseChanged(tune.generation, PlaybackPhase.playing));
  }

  @override
  void release() {}
  @override
  void setPaused(bool value) {}
  @override
  void setPosition(Duration value) {}
  @override
  void setTrack(TrackKind kind, int? id) {}
}

final class _DelayedSeek extends SessionPlayer {
  late Tune tune;
  bool reject = false;
  final seeks = <Duration>[];
  void tracks(bool ready) => publish(
    TracksChanged(
      tune.generation,
      (
        seek: ready,
        hardwareDecoding: false,
        audio: const [1],
        subtitles: const [],
      ),
      1,
      null,
    ),
  );
  void sample(int seconds) =>
      publish(PositionChanged(tune.generation, Duration(seconds: seconds)));

  @override
  void load(Tune current, MediaSource source) {
    tune = current;
    tracks(false);
    publish(PhaseChanged(tune.generation, PlaybackPhase.playing));
    sample(1);
  }

  @override
  void release() {}
  @override
  void setPaused(bool value) {}
  @override
  void setPosition(Duration value) {
    if (reject) throw PlayerFailure.unsupported;
    seeks.add(value);
  }

  @override
  void setTrack(TrackKind kind, int? id) {}
}

void main() {
  test(
    'software retry follows Start over and Replay only for this selection',
    () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      final film = ListingRow('1', 'Film', format: 'mp4');
      db.beginSection(LibraryKind.movies)
        ..stage([film])
        ..commit();
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials('https://example.invalid', 'synthetic', 'fixture'),
      );
      final driver = _Probe();
      addTearDown(driver.dispose);
      final session = XtreamOnDemandSession(driver, db, vault, OriginPolicy());
      addTearDown(session.stop);
      // Separate selections of the same film must have distinct identity.
      OnDemandTarget select() =>
          OnDemandTarget(film.id, film.title, format: film.format);
      final item = select();
      for (final target in [
        item.fromStart(),
        item,
        item.fromStart(),
        select(),
      ]) {
        await session
            .play(target, () => true)
            .firstWhere((event) => event.phase == OnDemandPhase.playing);
        session.stop();
      }
      expect(item.restart, isFalse);
      expect(driver.keys, hasLength(4));
      expect(driver.keys.first, isNotNull);
      expect(driver.keys[1], same(driver.keys.first));
      expect(driver.keys[2], same(driver.keys.first));
      expect(driver.keys.last, isNot(same(driver.keys.first)));
    },
  );

  for (final (reason, code) in [
    (PlayerFailure.videoDraw, 'VIDEO-DRAW'),
    (PlayerFailure.videoConversion, 'VIDEO-CONVERSION'),
  ])
    test('an output failure $code cannot report a completed movie', () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      db.beginSection(LibraryKind.movies)
        ..stage([ListingRow('1', 'Film')])
        ..commit();
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials('https://example.invalid', 'synthetic', 'fixture'),
      );
      final driver = ScriptedPlayer();
      addTearDown(driver.dispose);
      final session = XtreamOnDemandSession(driver, db, vault, OriginPolicy());
      addTearDown(session.stop);
      final phases = session.play(
        const OnDemandTarget('1', 'Film', format: 'mp4'),
        () => true,
      );
      final result = await phases.map((p) {
        if (p.phase == OnDemandPhase.playing) driver.interrupt(reason);
        return p.phase;
      }).toList();
      expect(result.last.videoProblem?.code, code);
      expect(result, isNot(contains(OnDemandPhase.ended)));
      expect(driver.commands, ['open', 'stop']);
    });

  test(
    'a failed resume keeps the checkpoint and clears its code on a fresh tune',
    () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      db.beginSection(LibraryKind.movies)
        ..stage([ListingRow('1', 'Film')])
        ..commit();
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials('https://example.invalid', 'synthetic', 'fixture'),
      );
      final driver = _DelayedSeek();
      addTearDown(driver.dispose);
      final finished = <bool>[];
      const saved = Duration(seconds: 50);
      final session = XtreamOnDemandSession(
        driver,
        db,
        vault,
        OriginPolicy(),
        beginHistory: (_) => (
          resume: saved,
          tracks: (audio: null, subtitle: null),
          rememberTracks: (_) {},
          observe: (_, _) => fail('No confirmed position'),
          flush: () => fail('No confirmed position'),
          finish: finished.add,
        ),
      );
      addTearDown(session.stop);
      for (final (failure, cause, code) in [
        (PlayerFailure.redirectBlocked, InputCause.missingRedirect, 'N6303'),
        (PlayerFailure.transport, InputCause.representation, 'N6323'),
        (PlayerFailure.providerLimit, InputCause.rateLimit, 'N6310'),
        (PlayerFailure.serverRejected, InputCause.denied, 'N6311'),
        (PlayerFailure.serverRejected, InputCause.interrupted, 'N6324'),
        (PlayerFailure.serverRejected, InputCause.unsatisfiedRange, 'N6326'),
        (PlayerFailure.transport, InputCause.missingValidator, 'N6325'),
        (PlayerFailure.providerLimit, InputCause.backoff, 'N6309'),
      ]) {
        final result = session
            .play(const OnDemandTarget('1', 'Film', format: 'mp4'), () => true)
            .last;
        expect(session.streamProblem, isNull);
        await Future<void>.delayed(Duration.zero);
        driver.tracks(true);
        await Future<void>.delayed(Duration.zero);
        expect(driver.seeks.last, saved);
        driver.fail(
          driver.tune,
          failure,
          inputProblem: (
            operation: InputOperation.range,
            stage: InputStage.response,
            cause: cause,
          ),
        );
        final event = await result;
        expect(event.information, isNull);
        expect(session.streamProblem?.code, code);
        expect(driver.tune.active, isFalse);
      }
      expect(driver.seeks, List.filled(8, saved));
      expect(finished, List.filled(8, false));
    },
  );

  test(
    'resume failures preserve the checkpoint and release the tune',
    () async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      db.beginSection(LibraryKind.movies)
        ..stage([ListingRow('1', 'Item')])
        ..commit();
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials('https://example.invalid', 'synthetic', 'fixture'),
      );
      const item = OnDemandTarget('1', 'Item', format: 'mp4');
      for (final (failure, phase) in [
        (PlayerFailure.subtitleOff, OnDemandPhase.subtitleOff),
        (PlayerFailure.subtitleTimeout, OnDemandPhase.subtitleTimeout),
        (
          PlayerFailure.subtitleOffUnconfirmed,
          OnDemandPhase.subtitleOffUnconfirmed,
        ),
      ]) {
        final driver = _DelayedSeek();
        addTearDown(driver.dispose);
        final session = XtreamOnDemandSession(
          driver,
          db,
          vault,
          OriginPolicy(),
          beginHistory: (_) => (
            tracks: (audio: null, subtitle: null),
            rememberTracks: (_) {},
            resume: const Duration(seconds: 50),
            observe: (_, _) => fail('No confirmed position'),
            flush: () => fail('No confirmed position'),
            finish: (ended) => expect(ended, isFalse),
          ),
        );
        addTearDown(session.stop);
        final result = session.play(item, () => true).last;
        await Future<void>.delayed(Duration.zero);
        driver.tracks(true);
        await Future<void>.delayed(Duration.zero);
        expect(driver.seeks, [const Duration(seconds: 50)]);
        driver.fail(driver.tune, failure);
        final event = await result;
        expect(event.phase, phase);
        expect(event.resumeFailure, isNull);
        expect(event.information, isNull);
        expect(driver.tune.active, isFalse);
      }
      Future<void> check(ResumeStep step, String code) async {
        final driver = _DelayedSeek();
        addTearDown(driver.dispose);
        final finished = <bool>[];
        final session = XtreamOnDemandSession(
          driver,
          db,
          vault,
          OriginPolicy(),
          beginHistory: (_) {
            if (step == ResumeStep.read)
              throw const ResumeFailure(ResumeStep.read, ProgressCause.storage);
            if (step == ResumeStep.open) throw StateError('sensitive-fixture');
            if (step == ResumeStep.restart)
              throw const ResumeFailure(ResumeStep.restart, ProgressCause.busy);
            return (
              tracks: (audio: null, subtitle: null),
              rememberTracks: (_) {},
              resume: const Duration(seconds: 50),
              observe: (_, _) => fail('No confirmed position'),
              flush: () => fail('No confirmed position'),
              finish: finished.add,
            );
          },
        );
        addTearDown(session.stop);
        final result = session.play(item, () => true).last;
        await Future<void>.delayed(Duration.zero);
        if (step != ResumeStep.read &&
            step != ResumeStep.open &&
            step != ResumeStep.restart) {
          if (step != ResumeStep.unavailable) driver.tracks(true);
          await Future<void>.delayed(Duration.zero);
          if (step == ResumeStep.ended) driver.ended(driver.tune);
          if (step == ResumeStep.interrupted || step == ResumeStep.rejected) {
            expect(driver.seeks, [const Duration(seconds: 50)]);
            driver.fail(
              driver.tune,
              PlayerFailure.decode,
              seekFailure: step == ResumeStep.rejected
                  ? SeekFailure.rejected
                  : null,
            );
          }
        }
        final event = await result;
        expect(event.phase, OnDemandPhase.failed);
        expect(event.resumeFailure?.step, step);
        expect(event.resumeFailure?.code, code);
        expect(event.information, isNull);
        expect(event.toString(), isNot(contains('sensitive-fixture')));
        if (finished.isNotEmpty) {
          expect(finished, [false]);
          expect(driver.tune.active, isFalse);
        }
      }

      for (final (step, code) in [
        (ResumeStep.read, 'W105'),
        (ResumeStep.open, 'W400'),
        (ResumeStep.restart, 'W502'),
        (ResumeStep.rejected, 'R103'),
        (ResumeStep.ended, 'R104'),
        (ResumeStep.interrupted, 'R105'),
      ]) {
        await check(step, code);
      }
      await Future.wait([
        check(ResumeStep.timeout, 'R102'),
        check(ResumeStep.unavailable, 'R101'),
      ]);
    },
  );
  group('manual seek and player ownership', () {
    const item = OnDemandTarget('1', 'Item', format: 'mp4');
    late _DelayedSeek driver;
    late XtreamOnDemandSession session;
    late List<Duration> stored, flushed, reported;
    late List<bool> completed;
    Future<void> settle() => Future<void>.delayed(Duration.zero);
    setUp(() async {
      final db = MemoryDatabase();
      addTearDown(db.close);
      db.beginSection(LibraryKind.movies)
        ..stage([ListingRow('1', 'Item')])
        ..commit();
      final vault = FakeVaultStore().open(VaultAccount.generate());
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials(
          'https://example.invalid',
          'synthetic-user',
          'synthetic-password',
        ),
      );
      driver = _DelayedSeek();
      addTearDown(driver.dispose);
      stored = [];
      flushed = [];
      reported = [];
      completed = [];
      session = XtreamOnDemandSession(
        driver,
        db,
        vault,
        OriginPolicy(),
        beginHistory: (_) => (
          tracks: (audio: null, subtitle: null),
          rememberTracks: (_) {},
          resume: null,
          observe: (position, _) => stored.add(position),
          flush: () => flushed.add(stored.last),
          finish: completed.add,
        ),
      );
      addTearDown(session.stop);
      final subscription = session
          .play(item, () => true)
          .listen((event) => reported.add(event.position));
      addTearDown(subscription.cancel);
      await settle();
      driver.tracks(true);
      await settle();
    });

    test('coarse seek and unconfirmed rewind continue to report observed positions', () async {
      session.seek(const Duration(seconds: 20));
      driver.sample(22);
      await settle();
      expect(flushed.last, const Duration(seconds: 22));
      session.seek(const Duration(seconds: 12));
      driver.sample(23);
      driver.sample(24);
      await settle();
      expect(reported.last, const Duration(seconds: 24));
      expect(stored.last, reported.last);
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      expect(flushed.last, reported.last);
      driver.sample(25);
      await settle();
      expect(stored.last, const Duration(seconds: 25));
    });

    test(
      'queued stop and stale commands leave a replacement tune active',
      () async {
        final previous = driver.tune;
        final next = driver.open(
          MediaKind.live,
          (_) async => MediaSource(
            Uri.https('example.invalid', '/fixture'),
            StreamFormat.hls,
          ),
        );
        session.pause(true);
        session.seek(const Duration(seconds: 8));
        final generation = await next;
        await settle();
        expect(previous.active, isFalse);
        expect(driver.tune.generation, generation);
        expect(driver.tune.active, isTrue);
        expect(driver.seeks, isEmpty);
        expect(completed, [false]);
        session.stop();
        expect(driver.tune.active, isTrue);
      },
    );
  });

  for (final (start, reject, relock) in [
    (5, false, false),
    (73, false, false),
    (73, true, false),
    (73, false, true),
  ]) {
    test(
      'late seek waits for observed position and protects the old checkpoint at ${start}s, reject=$reject, relock=$relock',
      () async {
        final db = MemoryDatabase();
        addTearDown(db.close);
        db.beginSection(LibraryKind.movies)
          ..stage([ListingRow('1', 'Item')])
          ..commit();
        final vault = FakeVaultStore().open(VaultAccount.generate());
        addTearDown(vault.close);
        await vault.replace(
          ProviderCredentials(
            'https://example.invalid',
            'synthetic-user',
            'synthetic-password',
          ),
        );
        final driver = _DelayedSeek()..reject = reject;
        addTearDown(driver.dispose);
        final stored = <Duration>[], ended = <bool>[];
        final saved = Duration(seconds: start);
        final session = XtreamOnDemandSession(
          driver,
          db,
          vault,
          OriginPolicy(),
          beginHistory: (_) => (
            tracks: (audio: null, subtitle: null),
            rememberTracks: (_) {},
            resume: saved,
            observe: (position, duration) => stored.add(position),
            flush: () {},
            finish: ended.add,
          ),
        );
        addTearDown(session.stop);
        final phases = <OnDemandPhase>[];
        final problems = <String>[];
        var allowed = true;
        final subscription = session
            .play(
              const OnDemandTarget('1', 'Item', format: 'mp4'),
              () => allowed,
            )
            .listen((value) {
              phases.add(value.phase);
              if (value.resumeFailure case final failure?)
                problems.add(failure.code);
            });
        addTearDown(subscription.cancel);
        await Future<void>.delayed(Duration.zero);
        expect(phases, isNot(contains(OnDemandPhase.playing)));
        expect(driver.seeks, isEmpty);
        expect(stored, isEmpty);
        if (relock) {
          allowed = false;
          driver.tracks(true);
          await Future<void>.delayed(Duration.zero);
          expect(driver.seeks, isEmpty);
          expect(driver.tune.active, isFalse);
          expect(phases.last, OnDemandPhase.denied);
          expect(ended, [false]);
          return;
        }
        driver.tracks(true);
        driver.tracks(true);
        driver.sample(2);
        await Future<void>.delayed(Duration.zero);
        expect(stored, isEmpty);
        expect(phases, isNot(contains(OnDemandPhase.playing)));
        if (reject) {
          expect(phases.last, OnDemandPhase.failed);
          expect(problems, ['R103']);
        } else {
          expect(driver.seeks, [saved]);
          driver.sample(start + 2);
          await Future<void>.delayed(Duration.zero);
          expect(stored, [Duration(seconds: start + 2)]);
          expect(phases.last, OnDemandPhase.playing);
          driver.stop();
          await Future<void>.delayed(Duration.zero);
          expect(phases.last, OnDemandPhase.cancelled);
        }
        expect(ended, [false]);
      },
    );
  }

  test('episode identity survives duplicate titles and missing numbers, and fails closed on replacement', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials(
        'https://example.invalid',
        'synthetic-user',
        'synthetic-password',
      ),
    );
    db.beginSection(LibraryKind.series)
      ..stage([
        GroupRow('a', 'Series'),
        ListingRow('show_A', 'Show', groups: ['a']),
      ])
      ..commit();
    final first = EpisodeRow('101', 'Same', season: 0, format: 'mp4');
    final second = EpisodeRow('102', 'Same', season: 0, format: 'mkv');
    db.cacheEpisodes('show_A', 'Show', [first, second]);
    final driver = _Probe();
    addTearDown(driver.dispose);
    final session = XtreamOnDemandSession(driver, db, vault, OriginPolicy());
    addTearDown(session.stop);
    const target = OnDemandTarget(
      'show_A',
      'Show',
      format: 'mkv',
      episode: (id: '102', title: 'Same', season: 0, number: null),
    );
    expect(
      (await session
              .play(target, () => true)
              .firstWhere((event) => event.phase != OnDemandPhase.loading))
          .phase,
      OnDemandPhase.playing,
    );
    expect(driver.matched, isTrue);
    session.stop();
    db.cacheEpisodes('show_A', 'Show', [first]);
    expect(
      (await session.play(target, () => true).single).phase,
      OnDemandPhase.denied,
    );
    db.cacheEpisodes('show_A', 'Show', [second]);
    final pending = session.play(target, () => true).last;
    db.setProtected(LibraryKey(LibraryKind.series, 'a'), enabled: true);
    expect((await pending).phase, OnDemandPhase.denied);
    expect(driver.opens, 1);
  });
  test('episode changes invalidate choices while pause, position and picture updates preserve them', () async {
    final db = MemoryDatabase();
    addTearDown(db.close);
    final vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://example.invalid', 'synthetic', 'fixture'),
    );
    db.beginSection(LibraryKind.series)
      ..stage([
        GroupRow('a', 'Local'),
        ListingRow('show', 'Series', groups: ['a']),
      ])
      ..commit();
    db.cacheEpisodes('show', 'Series', [
      for (final id in ['1', '2'])
        EpisodeRow(id, 'Episode', season: 1, format: 'mp4'),
    ]);
    final player = ScriptedPlayer();
    addTearDown(player.dispose);
    final saved = <String, ResumeTracks>{};
    final session = XtreamOnDemandSession(
      player,
      db,
      vault,
      OriginPolicy(),
      beginHistory: (item) {
        final id = item.episode!.id;
        return (
          resume: saved.containsKey(id) ? const Duration(seconds: 12) : null,
          tracks: saved[id] ?? (audio: null, subtitle: null),
          rememberTracks: (tracks) => saved[id] = tracks,
          observe: (_, _) {},
          flush: () {},
          finish: (_) {},
        );
      },
    );
    addTearDown(session.stop);
    final progress = <OnDemandProgress>[];
    var allowed = true;
    Future<void> open(String id) async {
      final item = OnDemandTarget(
        'show',
        'Series',
        format: 'mp4',
        episode: (id: id, title: 'Episode', season: 1, number: null),
      );
      final subscription = session
          .play(item, () => allowed)
          .listen(progress.add);
      addTearDown(subscription.cancel);
      await Future<void>.delayed(Duration.zero);
      expect(progress.last.phase, OnDemandPhase.playing);
    }

    List<PlaybackTrack> tracks() => progress.last.information!.tracks!;
    await open('1');
    final audio = tracks()[1];
    session.pause(true);
    const position = Duration(seconds: 12);
    session.seek(position);
    player.video((
      width: 1280,
      height: 720,
      fps: 25,
      codec: VideoEncoding.h264,
    ));
    await Future<void>.delayed(Duration.zero);
    expect(tracks()[1], same(audio));
    expect(session.selectTrack(audio), TrackResult.accepted);
    await Future<void>.delayed(Duration.zero);
    expect(tracks()[1].selected, isTrue);
    expect(session.selectTrack(tracks().last), TrackResult.accepted);
    await Future<void>.delayed(Duration.zero);
    expect(tracks().last.selected, isTrue);
    expect(session.selectTrack(tracks()[2]), TrackResult.accepted);
    await Future<void>.delayed(Duration.zero);
    expect(tracks()[2].selected, isTrue);
    expect(tracks()[1].selected, isTrue);
    expect(progress.last.phase, OnDemandPhase.paused);
    expect(progress.last.position, position);
    expect(player.commands, ['open']);
    final stale = tracks().last;
    await open('2');
    expect(session.selectTrack(stale), TrackResult.stale);
    expect(tracks().first.selected, isTrue);
    expect(tracks().last.selected, isFalse);
    allowed = false;
    expect(session.selectTrack(tracks().last), TrackResult.denied);
    expect(player.commands, ['open', 'stop', 'open']);
    expect(saved.keys, ['1']);
    expect(saved['1']!.subtitle, 'off');
    allowed = true;
    await open('1');
    expect(tracks()[1].selected, isTrue);
    expect(tracks()[2].selected, isTrue);
    expect(progress.last.position, position);
  });

  for (final format in ['mp4', 'mkv']) {
    test(
      'movie session plays $format, rejects access changes and stops on relock',
      () async {
        final db = MemoryDatabase();
        addTearDown(db.close);
        final vault = FakeVaultStore().open(VaultAccount.generate());
        addTearDown(vault.close);
        await vault.replace(
          ProviderCredentials(
            'https://example.invalid',
            'synthetic-user',
            'synthetic-password',
          ),
        );
        db.beginSection(LibraryKind.movies)
          ..stage([
            GroupRow('a', 'Films'),
            ListingRow('42', 'Same', groups: ['a'], format: format),
          ])
          ..commit();
        final driver = ScriptedPlayer();
        addTearDown(driver.dispose);
        final session = XtreamOnDemandSession(
          driver,
          db,
          vault,
          OriginPolicy(),
        );
        addTearDown(session.stop);
        final item = OnDemandTarget('42', 'Same', format: format);
        expect(
          (await session.play(item, () => false).single).phase,
          OnDemandPhase.denied,
        );
        expect(driver.commands, isEmpty);
        final playing = Completer<void>();
        final events = session.play(item, () => true).map((event) {
          if (event.phase == OnDemandPhase.playing && !playing.isCompleted)
            playing.complete();
          return event;
        }).toList();
        await playing.future;
        driver.video((
          codec: VideoEncoding.hevc,
          width: 1920,
          height: 1080,
          fps: 60000 / 1001,
        ));
        session.pause(true);
        session.seek(const Duration(seconds: 4));
        await Future<void>.delayed(Duration.zero);
        db.setProtected(LibraryKey(LibraryKind.movies, 'a'), enabled: true);
        final result = await events;
        expect(result.last.phase, OnDemandPhase.denied);
        expect(result.last.information, isNull);
        final selected = result
            .where((event) => event.phase == OnDemandPhase.paused)
            .last
            .information!;
        expect(selected.identity, 'Same');
        expect(selected.format, 'HEVC · 1920 × 1080 · 59.94 fps');
        expect(
          result
              .firstWhere((event) => event.phase == OnDemandPhase.playing)
              .information!
              .format,
          'H.264 · 1280 × 720 · 59.94 fps',
        );
        expect(
          result.where(
            (event) =>
                event.phase == OnDemandPhase.paused &&
                event.position.inSeconds == 4,
          ),
          isNotEmpty,
        );
        expect(driver.commands, ['open', 'stop']);
        expect(
          (await session.play(item, () => true).single).phase,
          OnDemandPhase.denied,
        );
        expect(driver.commands, ['open', 'stop']);
      },
    );
  }
}
