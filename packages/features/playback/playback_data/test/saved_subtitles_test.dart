import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_data/open_subtitles_search.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_domain/subtitle_matching.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final class _DelayedGrant implements CredentialVault {
  _DelayedGrant(this.vault);
  final CredentialVault vault;
  Completer<void>? next;
  int? denyAt;
  int reads = 0;

  @override
  Future<T> read<T extends VaultSecret>(VaultKey<T> key) async {
    if (key == VaultKey.openSubtitles && ++reads == denyAt) {
      throw VaultFailure.denied;
    }
    final result = await vault.read(key);
    if (key == VaultKey.openSubtitles && next != null) {
      final pending = next!;
      next = null;
      await pending.future;
    }
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => fail('Unexpected vault call');
}

final class _Archive implements SubtitleArchive {
  final files = <String, List<int>>{};
  int reads = 0;
  List<int>? legacy;
  bool interrupted = false;
  void Function()? onRead, onWrite, onClear;

  @override
  List<int>? read(String slot) {
    reads++;
    final bytes = legacy ?? files[slot];
    onRead?.call();
    return bytes;
  }

  @override
  void write(String slot, List<int> bytes) {
    files[slot] = bytes;
    onWrite?.call();
    if (interrupted) throw StateError('private-marker');
  }

  @override
  void remove(String slot) {
    if (interrupted) throw StateError('private-marker');
    files.remove(slot);
  }

  @override
  void clear() {
    onClear?.call();
    if (interrupted) throw StateError('private-marker');
    files.clear();
  }
}

final class _Faults implements LocalDatabase {
  Object? readError, saveError, archiveError;
  void Function() revoke = () => fail('Unexpected archive revocation');
  SubtitleBinding? sample;
  SubtitleChoice choice = const SubtitleChoice.none();
  bool denied = false;
  int reads = 0, writes = 0;
  @override
  Stream<DatabaseChange> get changes => const Stream.empty();
  @override
  bool visibleMovie(String id, String title) => true;
  @override
  late final subtitleChoices = SubtitleChoices(
    revokeArchive: () => revoke(),
    archiveSample: () =>
        sample ??
        (throw archiveError ?? StateError('Unexpected archive access')),
    read: (key) {
      reads++;
      if (readError case final error?) throw error;
      return denied ? null : choice;
    },
    save: (key, choice) {
      writes++;
      if (saveError case final error?) throw error;
      return !denied;
    },
  );
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('Unexpected storage call');
}

/// Explicit control over command acknowledgement and initially unknown sid.
final class _Delayed extends SessionPlayer
    implements SubtitleAttachment, SubtitleIdentity {
  _Delayed(this.video, this.digest);
  final String video, digest;
  late Tune tune;
  int requests = 0;
  Object? failure;
  final seeks = <Duration>[];

  @override
  void load(Tune tune, MediaSource source) {
    this.tune = tune;
    tracks(known: false);
    publish(PhaseChanged(tune.generation, PlaybackPhase.playing));
  }

  void tracks({
    bool known = true,
    int audio = 1,
    int? id = 1,
    SubtitleSwitchFailure? issue,
    DeferredPauseFailure? pauseIssue,
  }) => publish(
    TracksChanged(
      tune.generation,
      (
        seek: true,
        hardwareDecoding: false,
        audio: const [1, 2],
        subtitles: const [1, 2],
      ),
      audio,
      id,
      subtitleKnown: known,
      subtitleSwitchFailure: issue,
      deferredPauseFailure: pauseIssue,
      videoFingerprint: video,
      attachedSubtitles: {2: digest},
    ),
  );

  @override
  void setPosition(Duration position) => seeks.add(position);
  @override
  void setTrack(TrackKind kind, int? id) {
    if (failure case final error?) throw error;
    requests++;
  }

  @override
  String subtitleFileDigest(SubtitleDocument file) => digest;
  @override
  void attachSubtitle(
    SubtitleDocument file, {
    required TracksChanged expected,
  }) {
    requests++;
  }

  @override
  void release() {}
  @override
  void setPaused(bool value) {}
}

void main() {
  const movie = OnDemandTarget('1', 'Movie', format: 'mp4');
  OnDemandTarget episode(String id) => OnDemandTarget(
    '1',
    'Movie',
    format: 'mkv',
    episode: (id: id, title: 'Part', season: null, number: null),
  );
  final video = 'a' * 64, first = 'b' * 64, second = 'c' * 64;
  final key = (item: ProgressKey.movie('1'), fingerprint: video);
  List<int> bytes(String text) =>
      utf8.encode('1\n00:00:01,000 --> 00:00:02,000\n$text\n');
  final files = {first: bytes('First'), second: bytes('Second')};
  late MemoryDatabase db;
  late CredentialVault vault;
  late ScriptedPlayer player;
  late XtreamOnDemandSession session;
  late List<OnDemandProgress> events;
  late List<String> reads;
  late bool allowed;
  late OnDemandTarget target;
  late List<int>? Function(String) resolve;

  void refresh([String title = 'Movie']) {
    for (final kind in [LibraryKind.movies, LibraryKind.series]) {
      db.beginSection(kind)
        ..stage([ListingRow('1', title)])
        ..commit();
    }
    db.cacheEpisodes('1', title, [
      for (final id in ['1', '2']) EpisodeRow(id, 'Part', format: 'mkv'),
    ]);
  }

  setUp(() async {
    db = MemoryDatabase();
    addTearDown(db.close);
    refresh();
    vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://fixture.invalid', 'test', 'synthetic'),
    );
    reads = [];
    resolve = (digest) => files[digest];
    allowed = true;
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);
  Future<void> play([OnDemandTarget item = movie]) async {
    target = item;
    events = [];
    final subscription = session.play(item, () => allowed).listen(events.add);
    addTearDown(subscription.cancel);
    await settle();
  }

  Future<void> start({
    PlaybackHistory Function(OnDemandTarget)? history,
    String? fingerprint,
    bool weak = false,
    bool enabled = true,
    LocalDatabase? database,
    CredentialVault? reader,
    void Function(List<int>)? inspect,
    int? initial = 1,
    String Function(SubtitleDocument)? fileDigest,
  }) async {
    player = ScriptedPlayer(
      initialSubtitle: initial,
      videoFingerprint: weak ? null : fingerprint ?? video,
      fileDigest:
          fileDigest ??
          (file) {
            inspect?.call(file.bytes);
            return utf8.decode(file.bytes).contains('First') ? first : second;
          },
    );
    addTearDown(player.dispose);
    session = XtreamOnDemandSession(
      player,
      database ?? db,
      reader ?? vault,
      OriginPolicy(),
      beginHistory: history,
      resolveSubtitle: enabled
          ? (digest) {
              reads.add(digest);
              return resolve(digest);
            }
          : null,
    );
    addTearDown(session.stop);
    await play();
  }

  PlaybackInformation info() => events.last.information!;
  PlaybackTrack track(String name) =>
      info().tracks!.singleWhere((t) => t.label == name);
  String selected() =>
      info().tracks!.singleWhere((t) => t.subtitle && t.selected).label;
  Future<void> select(String name) async {
    expect(session.selectTrack(track(name)), TrackResult.accepted);
    await settle();
  }

  void choose(String digest, {List<int>? Function()? retrieve}) {
    session.preparedSubtitles(
      (_) => retrieve == null ? files[digest] : retrieve(),
    )(
      SubtitleFile(
        const SubtitleMetadata(SubtitleMedia.movie, 'Movie', language: 'en'),
      ),
      selection: target.selectionToken,
      generation: info().generation,
      current: () => true,
    );
  }

  late ResumeTracks checkpoint;
  _Delayed delayed({Duration? resume, bool enabled = true}) {
    checkpoint = (audio: null, subtitle: null);
    final driver = _Delayed(video, first);
    addTearDown(driver.dispose);
    session = XtreamOnDemandSession(
      driver,
      db,
      vault,
      OriginPolicy(),
      beginHistory: (_) => (
        resume: resume,
        tracks: checkpoint,
        rememberTracks: (tracks) => checkpoint = tracks,
        observe: (_, _) {},
        flush: () {},
        finish: (_) {},
      ),
      resolveSubtitle: !enabled
          ? null
          : (digest) {
              reads.add(digest);
              return files[digest];
            },
    );
    addTearDown(session.stop);
    return driver;
  }

  PlaybackHistory history(OnDemandTarget item) => (
    resume: item.restart || checkpoint.audio == null
        ? null
        : const Duration(seconds: 12),
    tracks: checkpoint,
    rememberTracks: (tracks) => checkpoint = tracks,
    observe: (_, _) {},
    flush: () {},
    finish: (_) {},
  );

  for (final (enabled, weak) in [(true, false), (false, false), (true, true)]) {
    test(
      'Off across video versions with history, resolver=$enabled weak=$weak',
      () async {
        checkpoint = (audio: null, subtitle: null);
        await start(history: history, enabled: enabled, weak: weak);
        await select('Audio 2');
        await select('Subtitle 1');
        await select('Subtitles off');
        session.stop();
        final scoped = enabled && !weak;
        await start(
          history: history,
          fingerprint: 'd' * 64,
          enabled: enabled,
          weak: weak,
        );
        expect(selected(), scoped ? 'Subtitle 1' : 'Subtitles off');
        expect(track('Audio 2').selected, isTrue);
        expect(checkpoint.subtitle, scoped ? isNull : 'off');
        session.stop();
        await start(history: history, enabled: enabled, weak: weak);
        expect(selected(), 'Subtitles off');
        expect(track('Audio 2').selected, isTrue);
        expect(reads, isEmpty);
      },
    );
  }

  test('recovering audio keeps the missing subtitle notice', () async {
    const position = Duration(seconds: 12);
    final driver = delayed(resume: position);
    checkpoint = (audio: '-1:2:2', subtitle: null);
    final missing = 'e' * 64;
    db.subtitleChoices.save(key, SubtitleChoice.file(missing));
    driver.failure = PlayerFailure.unsupported;
    await play();
    driver.tracks(id: null);
    driver.publish(PositionChanged(driver.tune.generation, position));
    await settle();
    expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileMissing);
    expect(info().restoreFailures, (
      audio: TrackResult.unsupported,
      subtitle: null,
    ));
    expect(track('Audio 1').selected, isTrue);
    driver.failure = null;
    await select('Audio 1');
    expect(info().restoreFailures, isNull);
    expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileMissing);
    expect(db.subtitleChoices.read(key)?.digest, missing);
    expect(reads, [missing]);
  });

  for (final (issue, result) in [
    (SubtitleSwitchFailure.rejected, TrackResult.subtitleRejected),
    (SubtitleSwitchFailure.unconfirmed, TrackResult.subtitleUnconfirmed),
  ]) {
    test(
      'automatic embedded reply stays in picker until confirmed, $issue',
      () async {
        const position = Duration(seconds: 12);
        final driver = delayed(resume: position);
        checkpoint = (audio: null, subtitle: '-1');
        await play();
        driver.tracks(id: null);
        driver.publish(PositionChanged(driver.tune.generation, position));
        await settle();
        expect(driver.requests, 1);
        driver.tracks(
          id: null,
          issue: issue,
          pauseIssue: DeferredPauseFailure.pause,
        );
        await settle();
        expect(info().trackProblem, isNull);
        expect(info().pauseProblem, TrackResult.pauseRejected);
        expect(info().restoreFailures, (audio: null, subtitle: result));
        expect(selected(), 'Subtitles off');
        driver.tracks(id: null, audio: 2);
        await settle();
        expect(info().restoreFailures, (audio: null, subtitle: result));
        expect(info().pauseProblem, isNull);
        expect(checkpoint.subtitle, '-1');
        expect(driver.requests, 1);
        await select('Subtitle 1');
        expect(info().restoreFailures, (audio: null, subtitle: result));
        driver.tracks(id: 1, audio: 2);
        await settle();
        expect(info().restoreFailures, isNull);
        expect(selected(), 'Subtitle 1');
        expect(driver.requests, 2);
      },
    );
  }

  test(
    'external captions replace the embedded checkpoint without changing audio',
    () async {
      checkpoint = (audio: null, subtitle: null);
      await start(history: history, initial: null);
      await select('Audio 2');
      await select('Subtitle 1');
      final embedded = checkpoint;
      expect(embedded.audio, isNotNull);
      expect(embedded.subtitle, isNotNull);
      choose(first);
      await settle();
      expect(checkpoint, (audio: embedded.audio, subtitle: null));
      await select('Subtitles off');
      expect(checkpoint.subtitle, isNull);
      expect(db.subtitleChoices.read(key)?.selected, isTrue);
      await select('Subtitle 2');
      expect(checkpoint, (audio: embedded.audio, subtitle: null));
      await play();
      expect(track('Audio 2').selected, isTrue);
      expect(selected(), 'Subtitle 2');
      expect(reads, [first]);
      await select('Subtitle 1');
      expect(checkpoint, embedded);
      expect(db.subtitleChoices.read(key)?.selected, isFalse);
      await play();
      expect(track('Audio 2').selected, isTrue);
      expect(selected(), 'Subtitle 1');
      await select('Subtitles off');
      expect(checkpoint.subtitle, isNull);
      expect(db.subtitleChoices.read(key)?.selected, isTrue);
      await start(history: history);
      expect(track('Audio 2').selected, isTrue);
      expect(selected(), 'Subtitles off');
      expect(info().savedSubtitleProblem, isNull);
      await play(movie.fromStart());
      expect(selected(), 'Subtitles off');
      expect(reads, [first]);
    },
  );

  for (final off in [true, false]) {
    test(
      'exact saved choice takes priority over a stale embedded checkpoint, off=$off',
      () async {
        checkpoint = (audio: '-1:2:2', subtitle: '-1');
        db.subtitleChoices.save(
          key,
          off ? const SubtitleChoice.off() : SubtitleChoice.file(first),
        );
        await start(
          history: (_) => (
            resume: const Duration(seconds: 12),
            tracks: checkpoint,
            rememberTracks: (_) =>
                fail('A restore never changes the checkpoint'),
            observe: (_, _) {},
            flush: () {},
            finish: (_) {},
          ),
        );
        expect(track('Audio 2').selected, isTrue);
        expect(selected(), off ? 'Subtitles off' : 'Subtitle 2');
        expect(reads, off ? isEmpty : [first]);
        expect(info().savedSubtitleProblem, isNull);
      },
    );
  }

  test(
    'a rejected switch cannot become a checkpoint on a later automatic change',
    () async {
      final driver = delayed();
      await play();
      driver.tracks(id: 2);
      await settle();
      await select('Subtitle 1');
      driver.tracks(id: 1, issue: SubtitleSwitchFailure.rejected);
      await settle();
      expect(checkpoint.subtitle, isNull);
      driver.tracks(id: 1);
      await settle();
      expect(checkpoint.subtitle, isNull);
      await select('Subtitles off');
      driver.tracks(id: 1);
      await settle();
      driver.tracks(id: null);
      await settle();
      expect(checkpoint.subtitle, isNull);
    },
  );

  test('wait for resume and known tracks, then confirm actual selection before changing the preference', () async {
    const position = Duration(seconds: 30);
    final driver = delayed(resume: position);
    db.subtitleChoices.save(key, SubtitleChoice.file(first));
    await play();
    expect(driver.seeks, [position]);
    expect(reads, isEmpty);
    driver.publish(PositionChanged(driver.tune.generation, position));
    await settle();
    expect(reads, isEmpty);
    driver.tracks();
    await settle();
    expect(reads, [first]);
    expect(driver.requests, 1);
    driver.tracks(id: 2);
    await settle();
    expect(selected(), 'Subtitle 2');
    await select('Subtitles off');
    expect(db.subtitleChoices.read(key)?.digest, first);
    driver.tracks(id: 1);
    await settle();
    expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileUnconfirmed);
    expect(db.subtitleChoices.read(key)?.digest, first);
    driver.tracks(id: null);
    await settle();
    expect(db.subtitleChoices.read(key)?.digest, first);
    expect(reads, [first]);
  });

  test('failed Off restoration has a specific code without interrupting the picture', () async {
    final driver = delayed();
    db.subtitleChoices.save(key, const SubtitleChoice.off());
    for (final (failure, expected) in [
      (PlayerFailure.subtitleOff, SubtitleSearchProblem.restoreOff),
      (
        PlayerFailure.subtitleOffUnconfirmed,
        SubtitleSearchProblem.restoreOffUnconfirmed,
      ),
      (PlayerFailure.cancelled, SubtitleSearchProblem.fileStale),
      (SubtitleTimingFailure.rejected, SubtitleSearchProblem.fileDelay),
    ]) {
      driver.failure = failure;
      await play();
      driver.tracks();
      await settle();
      expect(info().savedSubtitleProblem, expected);
      expect(events.last.phase, OnDemandPhase.playing);
      expect(selected(), 'Subtitle 1');
      expect(reads, isEmpty);
      expect(db.subtitleChoices.read(key)?.selected, isTrue);
    }
  });

  test('only explicit confirmation persists, including replacement, Off and embedded', () async {
    await start();
    expect(selected(), 'Subtitle 1');
    expect(db.subtitleChoices.read(key)?.selected, isFalse);
    final old = track('Subtitles off');
    choose(first);
    expect(db.subtitleChoices.read(key)?.selected, isFalse);
    await settle();
    expect(selected(), 'Subtitle 2');
    expect(db.subtitleChoices.read(key)?.digest, first);
    expect(session.selectTrack(old), TrackResult.stale);
    choose(second);
    await settle();
    expect(selected(), 'Subtitle 3');
    expect(db.subtitleChoices.read(key)?.digest, second);
    await select('Subtitle 2');
    expect(db.subtitleChoices.read(key)?.digest, first);
    await select('Audio 2');
    player.tracks(subtitle: null);
    await settle();
    expect(db.subtitleChoices.read(key)?.digest, first);
    await play(movie.fromStart());
    expect(selected(), 'Subtitle 2');
    expect(reads, [first]);
    await select('Subtitles off');
    expect(db.subtitleChoices.read(key)?.digest, isNull);
    expect(db.subtitleChoices.read(key)?.selected, isTrue);
    await play();
    expect(selected(), 'Subtitles off');
    expect(reads, [first]);
    await select('Subtitle 1');
    expect(db.subtitleChoices.read(key)?.selected, isFalse);
    await play();
    expect(selected(), 'Subtitle 1');
    expect(reads, [first]);
  });

  test('new sessions, renamed movie, individual episodes and changed video identities are isolated', () async {
    await start();
    choose(first);
    await settle();
    await play(episode('1'));
    expect(selected(), 'Subtitle 1');
    choose(second);
    await settle();
    await play(episode('2'));
    expect(selected(), 'Subtitle 1');
    session.stop();
    refresh();
    await start(fingerprint: 'd' * 64);
    expect(selected(), 'Subtitle 1');
    session.stop();
    await start(weak: true);
    choose(second);
    await settle();
    await select('Subtitles off');
    expect(reads, isEmpty);
    expect(db.subtitleChoices.read(key)?.digest, first);
    session.stop();
    await start(initial: null);
    expect(selected(), 'Subtitle 2');
    await play(episode('1'));
    expect(selected(), 'Subtitle 2');
    session.stop();
    refresh('Renamed');
    await play(const OnDemandTarget('1', 'Renamed', format: 'mp4'));
    expect(selected(), 'Subtitle 2');
    expect(reads, [first, second, first]);
  });

  test(
    'a missing resolver does not read, clear, or replace remembered choices',
    () async {
      final faults = _Faults();
      await start(enabled: false, database: faults);
      choose(first);
      await settle();
      await select('Subtitles off');
      await select('Subtitle 1');
      await play();
      expect(faults.reads, 0);
      expect(faults.writes, 0);
      expect(reads, isEmpty);
    },
  );

  test('missing, replaced, invalid or inaccessible bytes leave the player running and the preference intact', () async {
    await start();
    choose(first);
    await settle();
    for (final (supply, issue)
        in <(List<int>? Function(String), SubtitleSearchProblem)>[
          ((_) => null, SubtitleSearchProblem.fileMissing),
          (
            (_) => throw SubtitleSearchProblem.lookupRevoked,
            SubtitleSearchProblem.lookupRevoked,
          ),
          (
            (_) => throw SubtitleSearchProblem.sourceRetired,
            SubtitleSearchProblem.sourceRetired,
          ),
          (
            (_) => throw SubtitleSearchProblem.quota,
            SubtitleSearchProblem.fileRead,
          ),
          ((_) => files[second], SubtitleSearchProblem.fileChanged),
          ((_) => [255], SubtitleSearchProblem.fileEncoding),
          (
            (_) => utf8.encode('private-marker'),
            SubtitleSearchProblem.fileSyntax,
          ),
          (
            (_) => throw StateError('private-marker'),
            SubtitleSearchProblem.fileRead,
          ),
        ]) {
      resolve = supply;
      reads.clear();
      await play();
      player.advance(const Duration(seconds: 16));
      player.tracks(subtitle: 1);
      await settle();
      expect(events.last.phase, OnDemandPhase.playing);
      expect(events.last.position, const Duration(seconds: 16));
      expect(info().savedSubtitleProblem, issue);
      expect(
        info().savedSubtitleProblem.toString(),
        isNot(contains('private-marker')),
      );
      expect(selected(), 'Subtitle 1');
      expect(reads, [first]);
      expect(db.subtitleChoices.read(key)?.digest, first);
    }
    choose(second);
    await settle();
    expect(info().savedSubtitleProblem, isNull);
    expect(selected(), 'Subtitle 2');
    expect(db.subtitleChoices.read(key)?.digest, second);
  });

  test('a stopped tune, changed native track or revoked access during lookup prevents attachment', () async {
    db.subtitleChoices.save(key, SubtitleChoice.file(first));
    resolve = (digest) {
      session.stop();
      return files[digest];
    };
    await start();
    expect(events.last.phase, OnDemandPhase.cancelled);
    resolve = (digest) {
      player.tracks(subtitle: null);
      return files[digest];
    };
    await play();
    expect(selected(), 'Subtitles off');
    expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileStale);
    expect(info().tracks!.any((track) => track.label == 'Subtitle 2'), isFalse);
    resolve = (digest) {
      allowed = false;
      return files[digest];
    };
    await play();
    expect(events.last.phase, OnDemandPhase.denied);
    expect(db.subtitleChoices.read(key)?.digest, first);
  });

  test(
    'a later deliberate action wins over a nested lookup and stale commands',
    () async {
      await start();
      choose(first);
      await settle();
      final stale = track('Subtitle 1');
      expect(
        () => choose(
          second,
          retrieve: () {
            session.selectTrack(track('Subtitles off'));
            return files[second];
          },
        ),
        throwsA(SubtitleSearchProblem.fileStale),
      );
      await settle();
      expect(session.selectTrack(stale), TrackResult.stale);
      await play();
      expect(selected(), 'Subtitles off');
      expect(reads, isEmpty);
    },
  );

  for (final enabled in [false, true]) {
    test(
      'rejected and unconfirmed embedded switches preserve preferences, resolver=$enabled',
      () async {
        final driver = delayed(enabled: enabled);
        db.subtitleChoices.save(key, SubtitleChoice.file(first));
        await play();
        driver.tracks(id: 2);
        await settle();
        driver.failure = SubtitleSwitchFailure.submission;
        expect(
          session.selectTrack(track('Subtitle 1')),
          TrackResult.subtitleSubmission,
        );
        driver.failure = null;
        driver.tracks(id: 2, issue: SubtitleSwitchFailure.submission);
        await settle();
        expect(info().trackProblem?.code, 'OS829');
        expect(db.subtitleChoices.read(key)?.digest, first);
        for (final (issue, result) in [
          (SubtitleSwitchFailure.rejected, TrackResult.subtitleRejected),
          (SubtitleSwitchFailure.unconfirmed, TrackResult.subtitleUnconfirmed),
        ]) {
          await select('Subtitle 1');
          driver.tracks(
            id: 1,
            issue: issue,
            pauseIssue: DeferredPauseFailure.pause,
          );
          await settle();
          expect(info().trackProblem, result);
          expect(info().pauseProblem?.code, 'OS830');
          driver.tracks(
            id: 1,
            issue: issue,
            pauseIssue: DeferredPauseFailure.resume,
          );
          await settle();
          expect(info().trackProblem, result);
          expect(info().pauseProblem?.code, 'OS831');
          expect(db.subtitleChoices.read(key)?.digest, first);
          expect(events.last.phase, OnDemandPhase.playing);
          driver.tracks(id: 2);
          await settle();
          expect(info().trackProblem, isNull);
          expect(info().pauseProblem, isNull);
        }
      },
    );
  }

  test('an exception cannot mask a relock during file recovery', () async {
    db.subtitleChoices.save(key, SubtitleChoice.file(first));
    resolve = (_) {
      allowed = false;
      throw StateError('private-marker');
    };
    await start();
    expect(events.last.phase, OnDemandPhase.denied);
    expect(events.last.information, isNull);
    expect(db.subtitleChoices.read(key)?.digest, first);
  });

  test('database causes retain operation, remain redacted and do not block playback', () async {
    final faults = _Faults();
    await start(database: faults);
    for (final (cause, suffix) in <(Object?, int)>[
      (StateError('private-marker'), 0),
      (DatabaseFailure.invalid, 1),
      (DatabaseFailure.busy, 2),
      (DatabaseFailure.closed, 3),
      (DatabaseFailure.finished, 4),
      (DatabaseFailure.storage, 5),
      (DatabaseFailure.migration, 6),
      (null, 7),
    ]) {
      faults.denied = cause == null;
      faults.readError = cause;
      faults.saveError = cause;
      await play();
      expect(info().savedSubtitleProblem?.code, 'OS90$suffix');
      choose(first);
      await settle();
      expect(info().savedSubtitleProblem?.code, 'OS91$suffix');
      expect(
        info().savedSubtitleProblem.toString(),
        isNot(contains('private-marker')),
      );
      expect(selected(), 'Subtitle 2');
      expect(events.last.phase, OnDemandPhase.playing);
      faults.denied = false;
      faults.saveError = null;
      choose(first);
      await settle();
      expect(info().savedSubtitleProblem, isNull);
    }
  });

  group('library download reuse', () {
    const query = SubtitleMetadata(
      SubtitleMedia.movie,
      'Movie',
      language: 'en',
    );
    final expiry = DateTime.utc(2031);
    final grant = OpenSubtitlesSession('synthetic', expiry);
    late DateTime now;
    late List<int> payload;
    late int transfers;
    String? expiredBy;
    late SessionSubtitleDirectory directory;
    late _DelayedGrant reader;
    final inspected = <List<int>>[];

    void connect({
      bool reuse = true,
      SubtitleArchive? archive,
      void Function()? clearInactiveArchive,
      VaultAccount? account,
    }) {
      directory = SessionSubtitleDirectory(
        session,
        () => now,
        (_, query, {required cancelled}) async {
          if (expiredBy == 'search') throw SubtitleSearchProblem.expired;
          return [SubtitleFile(query)];
        },
        delivery: (_, _, {required cancelled}) {
          transfers++;
          if (expiredBy == 'delivery') throw SubtitleFetchFailure.expired;
          return Stream.value(payload);
        },
        reuseDownloads: reuse,
        archive: archive,
        clearInactiveArchive: clearInactiveArchive,
        account: account,
      );
      addTearDown(directory.close);
    }

    Future<void> download({Future<void> Function()? beforeDelivery}) async {
      final stop = Completer<void>();
      final offer = (await directory.search(
        query,
        cancelled: stop.future,
      )).single;
      if (beforeDelivery != null) await beforeDelivery();
      final attach = await directory.downloadSubtitle!(
        offer,
        selection: target.selectionToken,
        generation: info().generation,
        current: () => true,
        cancelled: stop.future,
      );
      attach();
      await settle();
    }

    setUp(() async {
      now = DateTime.utc(2030);
      transfers = 0;
      expiredBy = null;
      payload = bytes('First');
      inspected.clear();
      await vault.replace(grant);
      reader = _DelayedGrant(vault);
      await start(enabled: false, reader: reader, inspect: inspected.add);
      connect();
      await play();
    });

    test(
      'cancelling a prepared delivery prevents attachment and reuse',
      () async {
        final stop = Completer<void>.sync();
        final offer = (await directory.search(
          query,
          cancelled: Completer<void>().future,
        )).single;
        final attach = await directory.downloadSubtitle!(
          offer,
          selection: target.selectionToken,
          generation: info().generation,
          current: () => true,
          cancelled: stop.future,
        );
        expect(transfers, 1);
        final original = selected();
        stop.complete();
        expect(attach, throwsA(SubtitleSearchProblem.stale));
        await settle();
        expect(inspected, isEmpty);
        expect(selected(), original);
        expect(db.subtitleChoices.read(key)?.selected, isFalse);
        await play();
        expect(inspected, isEmpty);
        expect(transfers, 1);
        await download();
        expect(transfers, 2);
        expect(inspected, isNotEmpty);
      },
    );

    test(
      'a failed stop signal retires an issued file before dispatch',
      () async {
        final offer = (await directory.search(
          query,
          cancelled: Completer<void>().future,
        )).single;
        final stop = Completer<void>.sync();
        final pending = directory.downloadSubtitle!(
          offer,
          selection: target.selectionToken,
          generation: info().generation,
          current: () => true,
          cancelled: stop.future,
        );
        final retired = expectLater(
          pending,
          throwsA(SubtitleSearchProblem.stale),
        );
        stop.completeError(StateError('private fixture'));
        directory.revokeAccess();
        await retired;
        await settle();
        expect(transfers, 0);
        expect(inspected, isEmpty);
      },
    );

    test(
      'only the exact selected file reaches delivery after mapping',
      () async {
        final mapper = OpenSubtitlesSearchMapper();
        final response = utf8.encode("""
          {"data":[{"type":"subtitle","attributes":{
            "feature_details":{"feature_type":"Movie","title":"Movie"},
            "language":"en","files":[{"file_id":3},{"file_id":4}]
          }}]}
        """);
        final selected = <int>[];
        final mapped = SessionSubtitleDirectory(
          session,
          () => now,
          (grant, query, {required cancelled}) async => mapper.decode(
            200,
            response,
            query: query,
            echoes: SecretEchoCheck([grant.token]),
          ),
          delivery: (_, file, {required cancelled}) {
            selected.add(mapper.fileId(file));
            return Stream.value(payload);
          },
        );
        addTearDown(mapped.close);
        final stop = Completer<void>();
        final offers = await mapped.search(query, cancelled: stop.future);
        expect(selected, isEmpty);
        expect(
          () => mapper.fileId(offers.last),
          throwsA(SubtitleSearchProblem.stale),
        );
        final attach = await mapped.downloadSubtitle!(
          offers.last,
          selection: target.selectionToken,
          generation: info().generation,
          current: () => true,
          cancelled: stop.future,
        );
        expect(selected, [4]);
        attach();
        await settle();
        expect(inspected, isNotEmpty);
      },
    );

    test(
      'service failures survive the directory and the final grant read',
      () async {
        final mapper = OpenSubtitlesSearchMapper();
        var status = 403;
        final mapped = SessionSubtitleDirectory(
          session,
          () => now,
          (grant, query, {required cancelled}) async => mapper.decode(
            status,
            const [],
            query: query,
            echoes: SecretEchoCheck([grant.token]),
          ),
        );
        addTearDown(mapped.close);
        for (final (code, cause) in [
          (403, SubtitleSearchProblem.forbidden),
          (503, SubtitleSearchProblem.server),
          (302, SubtitleSearchProblem.redirect),
          (418, SubtitleSearchProblem.unknown),
        ]) {
          status = code;
          await expectLater(
            mapped.search(query, cancelled: Completer<void>().future),
            throwsA(cause),
          );
        }
      },
    );

    test(
      'search without delivery checks the exact metadata it returns',
      () async {
        final original = SubtitleFile(query);
        final results = [original];
        final searchOnly = SessionSubtitleDirectory(
          session,
          () => now,
          (_, _, {required cancelled}) async => results,
        );
        addTearDown(searchOnly.close);
        Future<List<SubtitleFile>> search() =>
            searchOnly.search(query, cancelled: Completer<void>().future);
        final clean = await search();
        for (final item in [
          SubtitleMetadata(
            SubtitleMedia.movie,
            query.title,
            language: 'en',
            release: 'Cut %73ynthetic',
          ),
          SubtitleMetadata(
            SubtitleMedia.movie,
            query.title,
            language: 'en',
            movieId: SubtitleId(SubtitleSource.imdb, grant.token),
          ),
          SubtitleMetadata(
            SubtitleMedia.episode,
            query.title,
            language: 'en',
            episodeTitle: grant.token,
          ),
        ]) {
          results[0] = SubtitleFile(item);
          await expectLater(
            search(),
            throwsA(SubtitleSearchProblem.searchPrivate),
          );
        }
        expect(clean.single, same(original));
        expect(transfers, 0);
      },
    );

    test(
      'short grants ignore cue numbering, timestamps and parts of words',
      () async {
        await vault.replace(OpenSubtitlesSession('1', expiry));
        payload = bytes('First A1B');
        await download();
        expect(inspected, isNotEmpty);
        inspected.clear();
        payload = bytes('Second 1');
        await expectLater(
          download(),
          throwsA(SubtitleSearchProblem.downloadPrivate),
        );
        payload = bytes('<i>1</i>');
        await expectLater(download(), throwsA(SubtitleSearchProblem.fileText));
        expect(inspected, isEmpty);
        expect(db.subtitleChoices.read(key)?.digest, first);
      },
    );

    test(
      'search preserves the cause of an archive permission check failure',
      () async {
        directory.close();
        session.stop();
        final faults = _Faults();
        await start(enabled: false, database: faults);
        connect(archive: _Archive());
        await play();
        for (final (cause, code) in <(Object, String)>[
          (DatabaseFailure.invalid, 'OS631'),
          (DatabaseFailure.busy, 'OS632'),
          (DatabaseFailure.closed, 'OS633'),
          (DatabaseFailure.finished, 'OS634'),
          (DatabaseFailure.storage, 'OS635'),
          (DatabaseFailure.migration, 'OS636'),
          (StateError('private-marker'), 'OS630'),
        ]) {
          faults.archiveError = cause;
          await expectLater(
            download(),
            throwsA(
              isA<SubtitleSearchProblem>()
                  .having((error) => error.code, 'archive check', code)
                  .having(
                    (error) => error.toString(),
                    'safe output',
                    isNot(contains('private-marker')),
                  ),
            ),
          );
        }
        expect(transfers, 0);
        expect(events.last.phase, OnDemandPhase.playing);
      },
    );

    group('approved restart archive', () {
      late _Archive archive;
      final account = VaultAccount.generate();
      final digest = sha256.convert(bytes('First')).toString();

      Future<void> reopen({
        VaultAccount? owner,
        bool staleDigest = false,
        LocalDatabase? database,
        void Function()? onDigest,
        bool supplyArchive = true,
        void Function()? clearInactiveArchive,
        bool reuse = true,
      }) async {
        directory.close();
        session.stop();
        await start(
          enabled: false,
          reader: reader,
          database: database,
          fileDigest: (file) {
            onDigest?.call();
            return staleDigest ? digest : sha256.convert(file.bytes).toString();
          },
        );
        connect(
          archive: supplyArchive ? archive : null,
          clearInactiveArchive: clearInactiveArchive,
          account: owner ?? account,
          reuse: reuse,
        );
        await play();
      }

      setUp(() async {
        archive = _Archive();
        await reopen();
        await download();
        expect(archive.files.values.single, payload);
        expect(db.subtitleChoices.read(key)?.binding, isNotNull);
      });

      for (final off in [false, true]) {
        for (final restored in [false, true]) {
          test(
            'reselect A after ${off ? "Off" : "B"}, restored=$restored',
            () async {
              if (restored) await reopen();
              final original = archive.files.keys.single;
              if (off) {
                await select('Subtitles off');
              } else {
                payload = bytes('Second');
                await download();
              }
              expect(archive.files.containsKey(original), isFalse);
              await select('Subtitle 2');
              expect(selected(), 'Subtitle 2');
              await reopen();
              expect(selected(), 'Subtitle 2');
              expect(info().savedSubtitleProblem, isNull);
              expect(archive.files.keys.single, isNot(original));
              expect(archive.files.values.single, bytes('First'));
              expect(transfers, off ? 1 : 2);
            },
          );
        }
      }

      test('same-grant revocation cannot republish a listed file', () async {
        await select('Subtitles off');
        directory.accountChanging(true);
        directory.accountChanging(false);
        await select('Subtitle 2');
        expect(archive.files, isEmpty);
        await reopen();
        expect(selected(), 'Subtitles off');
      });

      test(
        'vault rotation before reselect cannot publish the old file',
        () async {
          await select('Subtitles off');
          await vault.replace(OpenSubtitlesSession('changed', expiry));
          await select('Subtitle 2');
          expect(archive.files, isEmpty);
          await vault.replace(grant);
          await reopen();
          expect(selected(), 'Subtitles off');
        },
      );

      test('a stop from clear cannot publish on a closed controller', () async {
        archive.onClear = session.stop;
        allowed = false;
        expect(session.canSearchSubtitles(info().generation), isFalse);
        await settle();
        expect(events.last.phase, OnDemandPhase.cancelled);
      });

      test('a write that stops playback cannot rebind an old track', () async {
        final stale = track('Subtitles off');
        archive.onWrite = session.stop;
        payload = bytes('Second');
        await download();
        expect(events.last.phase, OnDemandPhase.cancelled);
        expect(session.selectTrack(stale), TrackResult.stale);
      });

      for (final relock in [true, false]) {
        test(
          '${relock ? "relock" : "shutdown"} retries a failed revocation after lost grant access',
          () async {
            directory.close();
            session.stop();
            var attempts = 0;
            final faults = _Faults()
              ..revoke = () {
                if (++attempts == 1) throw DatabaseFailure.busy;
                db.subtitleChoices.revokeArchive();
              };
            await start(enabled: false, database: faults, reader: reader);
            connect(reuse: false, account: account);
            await play();
            reader.denyAt = reader.reads + 1;
            await expectLater(
              directory.search(query, cancelled: Completer<void>().future),
              throwsA(SubtitleSearchProblem.sessionDenied),
            );
            expect(attempts, 1);
            expect(db.subtitleChoices.read(key)?.binding, isNotNull);
            session.stop();
            if (relock) {
              directory.revokeAccess();
            } else {
              directory.close();
            }
            expect(attempts, 2);
            expect(db.subtitleChoices.read(key)?.binding, isNull);
            await reopen();
            expect(archive.reads, 0);
            expect(selected(), 'Subtitle 1');
            expect(attempts, 2);
          },
        );
      }

      test('a failed rotation check prevents service dispatch', () async {
        directory.close();
        session.stop();
        final faults = _Faults()
          ..sample = db.subtitleChoices.archiveSample()
          ..revoke = () => throw DatabaseFailure.busy;
        await start(enabled: false, database: faults, reader: reader);
        await vault.replace(OpenSubtitlesSession('rotated', expiry));
        var calls = 0;
        directory = SessionSubtitleDirectory(session, () => now, (
          _,
          _, {
          required cancelled,
        }) async {
          calls++;
          return [];
        }, account: account);
        addTearDown(directory.close);
        await expectLater(
          directory.search(query, cancelled: Completer<void>().future),
          throwsA(SubtitleSearchProblem.archiveCheckBusy),
        );
        expect(calls, 0);
        // Returning the original grant must not revive the old permission.
        await vault.replace(grant);
        await expectLater(
          directory.search(query, cancelled: Completer<void>().future),
          throwsA(SubtitleSearchProblem.archiveCheckBusy),
        );
        expect(calls, 0);
        faults.revoke = db.subtitleChoices.revokeArchive;
        await directory.search(query, cancelled: Completer<void>().future);
        expect(db.subtitleChoices.archiveSample(), isNull);
        expect(calls, 1);
        expect(events.last.phase, OnDemandPhase.playing);
      });

      test('relock without reuse revokes existing permissions', () async {
        await reopen(reuse: false);
        session.stop();
        directory.revokeAccess();
        await reopen();
        expect(selected(), 'Subtitle 1');
        expect(archive.reads, 0);
      });

      test('a failed cleanup-only callback cannot revive the link', () async {
        var calls = 0;
        SubtitleBinding? atClear;
        await reopen(
          reuse: false,
          supplyArchive: false,
          clearInactiveArchive: () {
            calls++;
            atClear = db.subtitleChoices.read(key)?.binding;
            throw StateError('private-marker');
          },
        );
        expect(calls, 0);
        expect(db.subtitleChoices.read(key)?.binding, isNotNull);
        await vault.delete(VaultKey.openSubtitles);
        await expectLater(
          directory.search(query, cancelled: Completer<void>().future),
          throwsA(SubtitleSearchProblem.notConnected),
        );
        expect(calls, 1);
        expect(atClear, isNull);
        expect(archive.files.values.single, payload);
        await vault.replace(grant);
        await reopen();
        expect(archive.reads, 0);
        expect(selected(), 'Subtitle 1');
      });

      // Neither launch can use the private archive. A later authorized
      // launch receives the original snapshot, even after invalidation.
      for (final memoryOnly in [false, true]) {
        group(memoryOnly ? 'memory only' : 'reuse disabled', () {
          setUp(() => reopen(reuse: memoryOnly, supplyArchive: !memoryOnly));

          Future<void> checkRevoked() async {
            expect(events.last.phase, OnDemandPhase.playing);
            expect(archive.files.values.single, payload);
            expect(db.subtitleChoices.archiveSample(), isNull);
            expiredBy = null;
            now = DateTime.utc(2030);
            await vault.replace(grant);
            await reopen();
            expect(archive.reads, 0);
            expect(selected(), 'Subtitle 1');
          }

          Future<void> search() async {
            await directory.search(query, cancelled: Completer<void>().future);
          }

          test('a healthy search and shutdown preserve the link', () async {
            await search();
            expect(archive.reads, 0);
            await reopen();
            expect(selected(), 'Subtitle 2');
            expect(transfers, 1);
          });

          for (final (stage, problem) in [
            ('search', SubtitleSearchProblem.expired),
            ('delivery', SubtitleSearchProblem.downloadExpired),
          ]) {
            test('early expiry during $stage revokes the link', () async {
              expiredBy = stage;
              await expectLater(download(), throwsA(problem));
              await checkRevoked();
            });
          }

          test(
            'a changed grant on the first search revokes the link',
            () async {
              await vault.replace(OpenSubtitlesSession('changed', expiry));
              await search();
              await checkRevoked();
            },
          );

          test('a missing grant revokes the link', () async {
            await vault.delete(VaultKey.openSubtitles);
            await expectLater(
              search(),
              throwsA(SubtitleSearchProblem.notConnected),
            );
            await checkRevoked();
          });

          test('an elapsed grant revokes the link', () async {
            now = expiry;
            await expectLater(search(), throwsA(SubtitleSearchProblem.expired));
            await checkRevoked();
          });

          test('expiry between search and delivery revokes the link', () async {
            await expectLater(
              download(
                beforeDelivery: () async {
                  now = expiry;
                },
              ),
              throwsA(SubtitleSearchProblem.downloadExpired),
            );
            await checkRevoked();
          });

          test('a changed grant before delivery revokes the link', () async {
            await expectLater(
              download(
                beforeDelivery: () =>
                    vault.replace(OpenSubtitlesSession('changed', expiry)),
              ),
              throwsA(SubtitleSearchProblem.sessionChanged),
            );
            await checkRevoked();
          });

          // Each step checks the grant before dispatch and on reply.
          for (var index = 1; index <= 4; index++) {
            test(
              'a denied vault read at step $index revokes the link',
              () async {
                reader.denyAt = reader.reads + index;
                await expectLater(
                  download(),
                  throwsA(SubtitleSearchProblem.sessionDenied),
                );
                await checkRevoked();
              },
            );
          }
        });
      }

      test('an interrupted Off cleanup still revokes the old file', () async {
        await reopen();
        expect(selected(), 'Subtitle 2');
        expect(transfers, 1);
        archive.interrupted = true;
        await select('Subtitles off');
        expect(archive.files, hasLength(1));
        expect(
          info().savedSubtitleProblem,
          SubtitleSearchProblem.archiveCleanup,
        );
        await reopen();
        expect(selected(), 'Subtitles off');
        expect(archive.reads, 1);
      });

      test(
        'a replacement gets its own slot and never reuses stale bytes',
        () async {
          final old = archive.files.keys.single;
          payload = bytes('Second');
          await download();
          expect(archive.files.keys.single, isNot(old));
          expect(archive.files.values.single, payload);
          await reopen();
          expect(selected(), 'Subtitle 2');
          expect(transfers, 2);
          await select('Subtitle 1');
          expect(archive.files, isEmpty);
          await reopen();
          expect(selected(), 'Subtitle 1');
        },
      );

      test(
        'legacy archive echoes fail even with a valid grant and digest',
        () async {
          final link = db.subtitleChoices.read(key)!.binding!;
          final legacy = bytes('First ${grant.token}');
          archive.legacy = legacy;
          final choice = SubtitleChoice.file(
            sha256.convert(legacy).toString(),
            binding: link,
          );
          expect(db.subtitleChoices.save(key, choice), isTrue);
          await reopen();
          expect(
            info().savedSubtitleProblem,
            SubtitleSearchProblem.restorePrivate,
          );
          expect(selected(), 'Subtitle 1');
          expect(events.last.phase, OnDemandPhase.playing);
          expect(transfers, 1);
        },
      );

      test('an echoed grant cannot replace the confirmed archive', () async {
        final saved = archive.files.keys.single;
        for (final text in [grant.token, '%73ynthetic']) {
          payload = bytes('Second $text');
          await expectLater(
            download(),
            throwsA(SubtitleSearchProblem.downloadPrivate),
          );
        }
        expect(archive.files.keys.single, saved);
        expect(archive.files.values.single, bytes('First'));
        expect(db.subtitleChoices.read(key)?.digest, digest);
        expect(selected(), 'Subtitle 2');
        expect(events.last.phase, OnDemandPhase.playing);
      });

      test('damaged bytes fail even when a stale driver reports the expected digest', () async {
        archive.files[archive.files.keys.single] = bytes('Other');
        await reopen(staleDigest: true);
        expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileChanged);
        expect(selected(), 'Subtitle 1');
        archive.onRead = () => throw StateError('private-marker');
        await reopen();
        expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileRead);
        expect(events.last.phase, OnDemandPhase.playing);
        expect(transfers, 1);
      });

      test('an interrupted write cannot publish the stored bytes', () async {
        await select('Subtitles off');
        archive.interrupted = true;
        await download();
        expect(info().savedSubtitleProblem, SubtitleSearchProblem.archiveWrite);
        expect(archive.files, hasLength(1));
        expect(db.subtitleChoices.archiveSample(), isNull);
        await reopen();
        expect(selected(), 'Subtitle 1');
        expect(archive.reads, 0);
      });

      for (final (failure, code) in [
        (DatabaseFailure.busy, 'OS902'),
        (DatabaseFailure.storage, 'OS905'),
        (StateError('private-marker'), 'OS900'),
      ]) {
        test(
          'binding read after native identification preserves $code',
          () async {
            final saved = db.subtitleChoices.read(key)!;
            final faults = _Faults()
              ..choice = saved
              ..sample = saved.binding;
            await reopen(
              database: faults,
              onDigest: () => faults.readError = failure,
            );
            expect(archive.reads, 1);
            expect(faults.readError, same(failure));
            expect(info().savedSubtitleProblem?.code, code);
            expect(
              info().savedSubtitleProblem.toString(),
              isNot(contains('private-marker')),
            );
            expect(selected(), 'Subtitle 1');
            expect(events.last.phase, OnDemandPhase.playing);
            expect(faults.writes, 0);
            await reopen();
            expect(selected(), 'Subtitle 2');
            expect(info().savedSubtitleProblem, isNull);
            expect(transfers, 1);
          },
        );
      }

      test(
        'revocation during native identification prevents attachment',
        () async {
          await reopen(onDigest: db.subtitleChoices.revokeArchive);
          expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileStale);
          expect(selected(), 'Subtitle 1');
          expect(events.last.phase, OnDemandPhase.playing);
          expect(transfers, 1);
        },
      );

      test(
        'revocation during the second vault read prevents attachment',
        () async {
          final gate = Completer<void>();
          archive.onRead = () => reader.next = gate;
          await reopen();
          expect(archive.reads, 1);
          expect(reader.next, isNull);
          db.subtitleChoices.revokeArchive();
          gate.complete();
          await settle();
          expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileStale);
          expect(selected(), 'Subtitle 1');
          expect(events.last.phase, OnDemandPhase.playing);
          expect(transfers, 1);
        },
      );

      for (final (name, content) in [
        ('valid', bytes('First')),
        ('malformed', [255]),
        ('private', bytes(grant.token)),
      ]) {
        test(
          'expiry during the second read wins over $name captions',
          () async {
            archive.files[archive.files.keys.single] = content;
            final gate = Completer<void>();
            archive.onRead = () => reader.next = gate;
            await reopen();
            expect(archive.reads, 1);
            expect(reader.next, isNull);
            now = expiry;
            gate.complete();
            await settle();
            expect(info().savedSubtitleProblem?.code, 'OS608');
            expect(db.subtitleChoices.archiveSample(), isNull);
            expect(archive.files, isEmpty);
            expect(
              info().tracks!.where((track) => track.label == 'Subtitle 2'),
              isEmpty,
            );
            expect(selected(), 'Subtitle 1');
            expect(events.last.phase, OnDemandPhase.playing);
            expect(transfers, 1);
          },
        );
      }

      test(
        'a different vault handle rotating during file recovery wins',
        () async {
          archive.onRead = () {
            unawaited(vault.replace(OpenSubtitlesSession('rotated', expiry)));
          };
          await reopen();
          expect(selected(), 'Subtitle 1');
          expect(
            info().savedSubtitleProblem,
            SubtitleSearchProblem.sessionChanged,
          );
          expect(db.subtitleChoices.archiveSample(), isNull);
        },
      );

      test('protection changes between tunes retire the archive', () async {
        session.stop();
        directory.revokeAccess();
        await reopen();
        expect(selected(), 'Subtitle 1');
        expect(archive.reads, 0);
        expect(archive.files, isEmpty);
      });

      test(
        'a nested revocation prevents attachment after a valid lookup',
        () async {
          archive.onRead = () {
            directory.accountChanging(true);
            directory.accountChanging(false);
          };
          await reopen();
          expect(
            info().savedSubtitleProblem,
            SubtitleSearchProblem.lookupRevoked,
          );
          expect(selected(), 'Subtitle 1');
          expect(db.subtitleChoices.archiveSample(), isNull);
        },
      );

      test(
        'Off during a pending fresh grant read wins and retires the link',
        () async {
          final gate = reader.next = Completer<void>();
          await reopen();
          expect(reader.next, isNull);
          await select('Subtitles off');
          gate.complete();
          await settle();
          await reopen();
          expect(selected(), 'Subtitles off');
          expect(archive.reads, 0);
        },
      );

      test(
        'a host without permission neither reads nor writes the archive',
        () async {
          await reopen(reuse: false);
          expect(selected(), 'Subtitle 1');
          await download();
          expect(archive.files, hasLength(1));
          expect(archive.reads, 0);
        },
      );

      for (final reason in [
        'expiry',
        'rotate',
        'disconnect',
        'replace',
        'relock',
        'account',
        'reset',
      ]) {
        test(
          '$reason revokes persisted access even with an interrupted flush',
          () async {
            archive.interrupted = true;
            switch (reason) {
              case 'expiry':
                now = expiry;
              case 'rotate':
                await vault.replace(OpenSubtitlesSession('changed', expiry));
              case 'disconnect':
                await vault.delete(VaultKey.openSubtitles);
              case 'replace':
                directory.accountChanging(true);
                directory.accountChanging(false);
              case 'relock':
                allowed = false;
              case 'account':
                break;
              case 'reset':
                db.reset();
                refresh();
            }
            await reopen(
              owner: reason == 'account' ? VaultAccount.generate() : null,
            );
            expect(db.subtitleChoices.archiveSample(), isNull);
            expect(archive.files, hasLength(1));
            now = DateTime.utc(2030);
            allowed = true;
            await vault.replace(grant);
            await reopen();
            expect(archive.reads, 0);
            expect(selected(), 'Subtitle 1');
            expect(transfers, 1);
          },
        );
      }
    });

    test(
      'only confirmed exact bytes replay, including replacement and Off',
      () async {
        await download();
        expect(db.subtitleChoices.read(key)?.digest, first);
        payload.fillRange(0, payload.length, 0);
        inspected.clear();
        await play();
        expect(inspected, isNotEmpty);
        expect(inspected, everyElement(orderedEquals(bytes('First'))));
        expect(selected(), 'Subtitle 2');
        expect(transfers, 1);
        payload = bytes('Second');
        await download();
        expect(db.subtitleChoices.read(key)?.digest, second);
        inspected.clear();
        await play();
        expect(selected(), 'Subtitle 2');
        expect(inspected, everyElement(orderedEquals(bytes('Second'))));
        await select('Subtitles off');
        await play();
        expect(selected(), 'Subtitles off');
        expect(transfers, 2);
      },
    );

    test('rejected and revoked native requests cannot prime replay', () async {
      session.stop();
      final driver = delayed(enabled: false);
      connect();
      await play();
      driver.tracks();
      await settle();
      await download();
      driver.tracks(id: 2, issue: SubtitleSwitchFailure.rejected);
      await settle();
      await download();
      directory.accountChanging(true);
      directory.accountChanging(false);
      driver.tracks(id: 2);
      await settle();
      expect(db.subtitleChoices.read(key)?.selected, isFalse);
      db.subtitleChoices.save(key, SubtitleChoice.file(first));
      await play();
      driver.tracks();
      await settle();
      expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileMissing);
      expect(driver.requests, 2);
    });

    test(
      'reuse is opt-in and limited to four confirmed files per library',
      () async {
        db.beginSection(LibraryKind.movies)
          ..stage([for (var id = 1; id <= 5; id++) ListingRow('$id', 'Movie')])
          ..commit();
        for (var id = 1; id <= 5; id++) {
          await play(OnDemandTarget('$id', 'Movie', format: 'mp4'));
          await download();
        }
        await play();
        expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileMissing);
        const last = OnDemandTarget('5', 'Movie', format: 'mp4');
        await play(last);
        expect(selected(), 'Subtitle 2');
        directory.close();
        connect();
        await play(last);
        expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileMissing);
        directory.close();
        connect(reuse: false);
        await play(last);
        await download();
        await play(last);
        expect(selected(), 'Subtitle 1');
        expect(info().savedSubtitleProblem, isNull);
        expect(transfers, 6);
      },
    );

    for (final (stage, error) in [
      ('search', SubtitleSearchProblem.expired),
      ('delivery', SubtitleSearchProblem.downloadExpired),
    ]) {
      test('early expiry reported by $stage retires confirmed bytes', () async {
        await download();
        expiredBy = stage;
        await expectLater(download(), throwsA(error));
        await play();
        expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileMissing);
        expect(selected(), 'Subtitle 1');
      });
    }

    for (final (action, expected) in [
      ('expiry', SubtitleSearchProblem.expired),
      ('rotation', SubtitleSearchProblem.sessionChanged),
      ('removal', SubtitleSearchProblem.notConnected),
      ('settings', SubtitleSearchProblem.fileMissing),
    ]) {
      test('$action retires bytes even if the same grant returns', () async {
        await download();
        switch (action) {
          case 'expiry':
            now = expiry;
          case 'rotation':
            await vault.replace(OpenSubtitlesSession('changed', expiry));
          case 'removal':
            await vault.delete(VaultKey.openSubtitles);
          case 'settings':
            directory.accountChanging(true);
            directory.accountChanging(false);
        }
        await play();
        expect(info().savedSubtitleProblem, expected);
        expect(selected(), 'Subtitle 1');
        now = DateTime.utc(2030);
        await vault.replace(grant);
        await play();
        expect(info().savedSubtitleProblem, SubtitleSearchProblem.fileMissing);
        expect(selected(), 'Subtitle 1');
        expect(transfers, 1);
      });
    }

    for (final action in ['off', 'replace', 'relock', 'settings', 'stop']) {
      test('$action wins while replay awaits secure storage', () async {
        await download();
        final gate = reader.next = Completer<void>();
        await play();
        expect(reader.next, isNull);
        expect(events.last.phase, OnDemandPhase.playing);
        expect(selected(), 'Subtitle 1');
        switch (action) {
          case 'off':
            await select('Subtitles off');
          case 'replace':
            payload = bytes('Second');
            await download();
          case 'relock':
            allowed = false;
          case 'settings':
            directory.accountChanging(true);
            directory.accountChanging(false);
          case 'stop':
            session.stop();
        }
        inspected.clear();
        gate.complete();
        await settle();
        expect(inspected, isEmpty);
        switch (action) {
          case 'off':
            expect(selected(), 'Subtitles off');
            expect(info().savedSubtitleProblem, isNull);
          case 'replace':
            expect(db.subtitleChoices.read(key)?.digest, second);
            expect(info().savedSubtitleProblem, isNull);
            await play();
            expect(selected(), 'Subtitle 2');
          case 'relock':
            expect(events.last.phase, OnDemandPhase.denied);
          case 'settings':
            expect(
              info().savedSubtitleProblem,
              SubtitleSearchProblem.lookupRevoked,
            );
          case 'stop':
            expect(events.last.phase, OnDemandPhase.cancelled);
        }
      });
    }
  });

  group('selected file download', () {
    final file = SubtitleFile(
      const SubtitleMetadata(SubtitleMedia.movie, 'Movie', language: 'en'),
    );
    late Completer<void> cancel;
    late bool current;
    var requests = 0;
    setUp(() async {
      cancel = Completer();
      current = true;
      requests = 0;
      await start();
      choose(first);
      await settle();
    });

    Future<void Function()> download(Stream<List<int>> Function() stream) =>
        session.downloadedSubtitles((result, {required cancelled}) {
          expect(result, same(file));
          expect(cancelled, same(cancel.future));
          requests++;
          return stream();
        })(
          file,
          selection: target.selectionToken,
          generation: info().generation,
          current: () => current,
          cancelled: cancel.future,
        );

    void unchanged() {
      expect(selected(), 'Subtitle 2');
      expect(db.subtitleChoices.read(key)?.digest, first);
      expect(events.last.phase, OnDemandPhase.playing);
      expect(player.commands, ['open']);
      expect(player.seeks, isEmpty);
    }

    test('bounds chunks, preserves typed failures and only commits a validated retry', () async {
      for (final (error, issue) in [
        (SubtitleFetchFailure.expired, SubtitleSearchProblem.downloadExpired),
        (SubtitleFetchFailure.quota, SubtitleSearchProblem.downloadQuota),
        (SubtitleFetchFailure.offline, SubtitleSearchProblem.downloadOffline),
        (SubtitleFetchFailure.missing, SubtitleSearchProblem.downloadMissing),
        (SubtitleFetchFailure.timeout, SubtitleSearchProblem.downloadTimeout),
        (
          TimeoutException('private detail'),
          SubtitleSearchProblem.downloadTimeout,
        ),
        (
          SubtitleFetchFailure.interrupted,
          SubtitleSearchProblem.downloadInterrupted,
        ),
        (StateError('private detail'), SubtitleSearchProblem.downloadUnknown),
      ]) {
        await expectLater(download(() => throw error), throwsA(issue));
        await expectLater(download(() => Stream.error(error)), throwsA(issue));
      }
      Stream<List<int>> interrupted() async* {
        yield files[second]!;
        throw StateError('private detail');
      }

      await expectLater(
        download(interrupted),
        throwsA(SubtitleSearchProblem.downloadInterrupted),
      );
      await expectLater(
        download(() => const Stream.empty()),
        throwsA(SubtitleSearchProblem.downloadEmpty),
      );
      await expectLater(
        download(() => Stream.value([1, 256])),
        throwsA(SubtitleSearchProblem.downloadInvalid),
      );
      final oversized = StreamController<List<int>>();
      final attempt = download(() => oversized.stream);
      oversized.add(List.filled(SubtitleDocument.maxBytes, 0));
      await settle();
      expect(oversized.hasListener, isTrue);
      oversized.add([1]);
      await expectLater(attempt, throwsA(SubtitleSearchProblem.downloadSize));
      expect(oversized.hasListener, isFalse);
      await oversized.close();

      final malformed = await download(() => Stream.value([255]));
      expect(malformed, throwsA(SubtitleSearchProblem.fileEncoding));
      final source = files[second]!;
      final attach = await download(
        () => Stream.fromIterable([source.sublist(0, 4), source.sublist(4)]),
      );
      unchanged();
      attach();
      await settle();
      expect(selected(), 'Subtitle 3');
      expect(db.subtitleChoices.read(key)?.digest, second);
      expect(player.commands, ['open']);
      expect(player.seeks, isEmpty);
    });

    test('an already cancelled download never opens the source', () async {
      cancel.complete();
      await settle();
      await expectLater(
        download(() => Stream.value(files[second]!)),
        throwsA(SubtitleSearchProblem.stale),
      );
      expect(requests, 0);
      unchanged();
    });

    test('cancellation during access validation blocks dispatch', () async {
      final stop = Completer<void>.sync();
      final attempt =
          session.downloadedSubtitles((_, {required cancelled}) {
            requests++;
            return Stream.value(files[second]!);
          })(
            file,
            selection: target.selectionToken,
            generation: info().generation,
            current: () {
              if (!stop.isCompleted) stop.complete();
              return true;
            },
            cancelled: stop.future,
          );
      await expectLater(attempt, throwsA(SubtitleSearchProblem.stale));
      expect(requests, 0);
      unchanged();
    });

    test('a failed stop signal cannot leak or commit a download', () async {
      cancel = Completer<void>.sync();
      final attach = await download(() => Stream.value(files[second]!));
      cancel.completeError(StateError('private fixture'));
      expect(attach, throwsA(SubtitleSearchProblem.stale));
      expect(attach, throwsA(SubtitleSearchProblem.stale));
      await settle();
      unchanged();
    });

    test('current guards the turn before async cancellation arrives', () async {
      final attach = await download(() => Stream.value(files[second]!));
      current = false;
      cancel.complete();
      expect(attach, throwsA(SubtitleSearchProblem.selectionDenied));
      await settle();
      current = true;
      expect(attach, throwsA(SubtitleSearchProblem.stale));
      unchanged();
    });

    test('a cancelled download cannot commit prepared bytes', () async {
      final attach = await download(() => Stream.value(files[second]!));
      cancel.complete();
      await settle();
      expect(attach, throwsA(SubtitleSearchProblem.stale));
      expect(SubtitleSearchProblem.stale.code, 'OS701');
      await settle();
      unchanged();
    });

    test(
      'cancellation releases a stalled transfer without waiting for cleanup',
      () async {
        final cleanup = Completer<void>();
        final data = StreamController<List<int>>(
          onCancel: () => cleanup.future,
        );
        final pending = download(() => data.stream);
        data.add(files[second]!);
        cancel.complete();
        await expectLater(pending, throwsA(SubtitleSearchProblem.stale));
        expect(data.hasListener, isFalse);
        cleanup.completeError(StateError('private detail'));
        data.add(files[first]!);
        await data.close();
        await settle();
        unchanged();
      },
    );

    test(
      'a new binding revokes pending and completed downloads before attachment',
      () async {
        final data = StreamController<List<int>>();
        final pending = download(() => data.stream);
        player.tracks(subtitle: 2);
        await settle();
        data.add(files[second]!);
        await expectLater(pending, throwsA(SubtitleSearchProblem.fileStale));
        expect(data.hasListener, isFalse);
        await data.close();
        final attach = await download(() => Stream.value(files[second]!));
        player.tracks(subtitle: 2);
        await settle();
        expect(attach, throwsA(SubtitleSearchProblem.fileStale));
        unchanged();
      },
    );

    test(
      'refuses revoked access before fetching and immediately before loading',
      () async {
        current = false;
        await expectLater(
          download(() => Stream.value(files[second]!)),
          throwsA(SubtitleSearchProblem.selectionDenied),
        );
        expect(requests, 0);
        current = true;
        final attach = await download(() => Stream.value(files[second]!));
        allowed = false;
        expect(attach, throwsA(SubtitleSearchProblem.selectionDenied));
        await settle();
        expect(db.subtitleChoices.read(key)?.digest, first);
        expect(player.commands, ['open', 'stop']);
        expect(events.last.phase, OnDemandPhase.denied);
      },
    );
  });
}
